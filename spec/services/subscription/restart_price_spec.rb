# frozen_string_literal: true

describe Subscription::UpdaterService do
  let(:buyer) { create(:user) }
  let(:product) { create(:subscription_product_with_versions, price_cents: 1000) }
  let(:original) { product.variants.first }
  let(:selected) { original.variant_category.variants.last }
  let(:card) { create(:indian_stripe_credit_card, card_country: "US") }
  let(:subscription) { create(:subscription, link: product, user: buyer, credit_card: card) }
  let(:price) { 800 }
  let(:due) { price }
  let(:purchased_at) { 2.months.ago }
  let(:params) do
    { variants: [selected.external_id], price_id: subscription.price.external_id, quantity: 1, use_existing_card: true,
      perceived_price_cents: price, perceived_upgrade_price_cents: due }
  end
  let(:service) { described_class.new(subscription:, params:, logged_in_user: buyer, gumroad_guid: SecureRandom.uuid, remote_ip: "127.0.0.1") }

  before do
    travel_to(purchased_at) do
      code = create(:percentage_offer_code, user: product.user, products: [product], amount_percentage: 20)
      purchase = create(:purchase, link: product, purchaser: buyer, email: buyer.email, subscription:, is_original_subscription_purchase: true,
                                   price_cents: 800, variant_attributes: [original], credit_card: card, offer_code: code)
      purchase.create_purchase_offer_code_discount!(offer_code: code, offer_code_amount: 20,
                                                    offer_code_is_percent: true, pre_discount_minimum_price_cents: 1000)
    end
    product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
    subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, cancelled_by_buyer: true)
  end

  let(:expected_versions) { [selected] }

  def expect_reviewed_charge(cents = due, versions: expected_versions)
    expect(subscription).to receive(:process_purchase!) do |purchase|
      purchase.skip_preparing_for_charge = true
      purchase.prepare_for_charge!
      expect(purchase.errors).to be_empty
      expect(purchase.price_cents).to eq(cents)
      expect(purchase.variant_attributes).to match_array(versions)
      allow(purchase).to receive(:successful?).and_return(true)
      purchase
    end
  end

  it "charges the reviewed price and restarts the selected version with the member's discount" do
    expect(subscription).to be_overdue_for_charge
    expect_reviewed_charge

    expect(service.perform).to include(success: true)
    expect(subscription.reload.original_purchase.displayed_price_cents).to eq(800)
    expect(subscription.original_purchase.variant_attributes).to contain_exactly(selected)
  end

  it "refuses a restart if another buyer took the last seat on the original version" do
    original.update!(max_purchase_count: 1)
    original.update_column(:sales_count_for_inventory_cache, 1)
    params[:variants] = [original.external_id]
    expect(subscription).not_to receive(:process_purchase!)

    expect(service.perform).to include(success: false, error_message: /Sold out/)
    expect(subscription.reload).not_to be_alive
  end

  it "checks the product limit even when the replacement has seats left" do
    product.update!(max_purchase_count: 1)
    product.update_column(:sales_count_for_inventory_cache, 1)
    expect(subscription).not_to receive(:process_purchase!)

    expect(service.perform).to include(success: false, error_message: /Sold out/)
    expect(subscription.reload).not_to be_alive
    expect(subscription.original_purchase.variant_attributes).to contain_exactly(original)
  end

  it "locks the last seat even when the member's version has been retired" do
    original.update!(max_purchase_count: 1)
    original.mark_deleted!
    params[:variants] = [original.external_id]
    expect(product.reload.allow_parallel_purchases?).to be(false)
    expect(SuoSemaphore).to receive(:product_inventory).with(product.id, anything).and_call_original
    expect_reviewed_charge(versions: [original])

    expect(service.perform).to include(success: true)
  end

  it "checks the last seat after acquiring the same lock as checkout" do
    selected.update!(max_purchase_count: 1)
    lock = instance_double(Suo::Client::Redis)
    expect(SuoSemaphore).to receive(:product_inventory).with(product.id, anything).and_return(lock)
    expect(lock).to receive(:lock) do
      selected.update_column(:sales_count_for_inventory_cache, 1)
      "token"
    end
    expect(lock).to receive(:unlock).with("token")
    expect(subscription).not_to receive(:process_purchase!)

    expect(service.perform).to include(success: false, error_message: "This version isn't available. Choose another version.")
    expect(subscription.reload.original_purchase.variant_attributes).to contain_exactly(original)
  end

  it "leaves the membership alone if another purchase holds the inventory lock" do
    selected.update!(max_purchase_count: 1)
    lock = instance_double(Suo::Client::Redis, lock: nil)
    allow(SuoSemaphore).to receive(:product_inventory).and_return(lock)
    expect(subscription).not_to receive(:process_purchase!)

    expect(service.perform).to include(success: false)
    expect(subscription.reload).not_to be_alive
  end

  it "rejects a switch to a deleted version" do
    selected.mark_deleted!
    expect(subscription).not_to receive(:process_purchase!)

    expect(service.perform).to include(success: false, error_message: "This version isn't available. Choose another version.")
    expect(subscription.reload.original_purchase.variant_attributes).to contain_exactly(original)
  end

  it "rejects a switch within a retired category" do
    selected.variant_category.mark_deleted!
    expect(subscription).not_to receive(:process_purchase!)

    expect(service.perform).to include(success: false, error_message: "This version isn't available. Choose another version.")
  end

  it "rejects a switch when the new version has too few seats" do
    selected.update!(max_purchase_count: 1)
    params[:quantity] = 2
    expect(subscription).not_to receive(:process_purchase!)

    expect(service.perform).to include(success: false, error_message: "This version doesn't have enough seats. Choose fewer seats or another version.")
  end

  it "keeps a retired version without offering an unrelated category" do
    original.variant_category.mark_deleted!
    create(:variant, variant_category: create(:variant_category, link: product, title: "Language"))

    props = CheckoutPresenter.new(logged_in_user: buyer, ip: "127.0.0.1").subscription_manager_props(subscription: subscription.reload)
    expect(props[:product][:options].pluck(:id)).to eq([original.external_id])
    expect(props[:subscription][:option_id]).to eq(original.external_id)

    params[:variants] = [original.external_id]
    expect_reviewed_charge(versions: [original])
    expect(service.perform).to include(success: true)
    expect(subscription.reload.original_purchase.variant_attributes).to contain_exactly(original)
  end

  context "when checkout offers a replacement category for an overdue membership" do
    let(:replacement) { product.option_records.first }
    let(:checkout) do
      Subscription::RestartAtCheckoutService.new(
        subscription:, product:, buyer:,
        params: { variants: [replacement.external_id], purchase: { email: buyer.email, perceived_price_cents: 1000 },
                  payment_details_source: PurchasePaymentFlow::SAVED_PAYMENT_METHOD, saved_card_id: ObfuscateIds.encrypt(card.id) }
      )
    end

    before do
      buyer.update!(credit_card: card)
      original.variant_category.mark_deleted!
      product.update!(free_trial_enabled: false)
      create(:variant, variant_category: create(:variant_category, link: product, title: "Language"))
      product.reload
    end

    it "charges for the version the buyer selected at checkout" do
      expect_reviewed_charge(1000, versions: [replacement])
      expect(checkout.perform).to include(success: true)
      expect(subscription.reload.original_purchase.variant_attributes).to contain_exactly(replacement)
    end

    it "uses the inventory lock checkout already holds for a limited version" do
      replacement.update!(max_purchase_count: 1)
      expect(product.reload.allow_parallel_purchases?).to be(false)
      expect(SuoSemaphore).not_to receive(:product_inventory)
      expect_reviewed_charge(1000, versions: [replacement])

      expect(checkout.perform(inventory_locked: true)).to include(success: true)
    end

    it "rejects an unrelated version that checkout does not offer" do
      hidden = create(:variant, variant_category: create(:variant_category, link: product, title: "Format"))
      params[:variants] = [hidden.external_id]
      expect(subscription).not_to receive(:charge!)
      expect(service.perform).to include(success: false, error_message: "This version isn't available. Choose another version.")
    end

    it "rejects a changed price before charging" do
      replacement.update!(price_difference_cents: 300)
      expect(subscription).not_to receive(:charge!)
      expect(checkout.perform).to include(success: false, error_message: "Please enter an amount greater than or equal to the minimum.")
      expect(subscription.reload.original_purchase.variant_attributes).to contain_exactly(original)
    end
  end

  context "with another category on the same membership" do
    let(:language) { create(:variant, variant_category: create(:variant_category, link: product, title: "Language")) }
    let(:expected_versions) { [selected, language] }

    before do
      subscription.original_purchase.variant_attributes << language
      subscription.reload
    end

    it "selects the current version in the category Manage shows" do
      newer = create(:variant, variant_category: original.variant_category)
      subscription.original_purchase.update!(variant_attributes: [language, newer])

      props = CheckoutPresenter.new(logged_in_user: buyer, ip: "127.0.0.1").subscription_manager_props(subscription: subscription.reload)

      expect(props[:subscription][:option_id]).to eq(newer.external_id)
      expect(props[:product][:options].pluck(:id)).not_to include(language.external_id)
    end

    it "accepts a complete selection with one version per category" do
      params[:variants] = [language.external_id, selected.external_id]
      expect_reviewed_charge

      expect(service.perform).to include(success: true)
      expect(subscription.reload.original_purchase.variant_attributes).to match_array(expected_versions)
    end

    it "rejects a sold-out replacement in a complete selection" do
      selected.update!(max_purchase_count: 0)
      params[:variants] = [language.external_id, selected.external_id]
      expect(subscription).not_to receive(:process_purchase!)

      expect(service.perform).to include(success: false, error_message: "This version isn't available. Choose another version.")
      expect(subscription.reload.original_purchase.variant_attributes).to contain_exactly(original, language)
    end

    it "keeps a deleted version when the member changes another category" do
      language.mark_deleted!
      params[:variants] = [language.external_id, selected.external_id]
      expect_reviewed_charge

      expect(service.perform).to include(success: true)
      expect(subscription.reload.original_purchase.variant_attributes).to match_array(expected_versions)
    end

    it "rejects a complete selection with a category the member cannot switch to" do
      other = create(:variant, variant_category: create(:variant_category, link: product, title: "Format"))
      params[:variants] = [selected.external_id, other.external_id]

      expect(service.perform).to include(success: false, error_message: "This version isn't available. Choose another version.")
    end

    it "rejects two versions from one category" do
      params[:variants] = [original.external_id, selected.external_id]
      expect(subscription).not_to receive(:charge!)
      expect(service.perform).to include(success: false, error_message: "Choose one version per category.")
    end

    it "includes the retained version in the price before applying the discount" do
      language.update!(price_difference_cents: 200)
      selected.update!(price_difference_cents: 100)
      props = CheckoutPresenter.new(logged_in_user: buyer, ip: "127.0.0.1").subscription_manager_props(subscription: subscription.reload)
      base = props[:product][:recurrences].find { |row| row[:recurrence] == "monthly" }[:price_cents]
      option = props[:product][:options].find { |row| row[:id] == selected.external_id }
      expect(base + option[:price_difference_cents]).to eq(1300)

      params.merge!(perceived_price_cents: 1040, perceived_upgrade_price_cents: 1040)
      expect_reviewed_charge(1040)
      expect(service.perform).to include(success: true)
    end

    it "keeps a discount that applies to the retained version" do
      subscription.original_purchase.offer_code.update!(variants: [language])
      props = CheckoutPresenter.new(logged_in_user: buyer, ip: "127.0.0.1").subscription_manager_props(subscription: subscription.reload)

      expect_reviewed_charge
      expect(service.perform).to include(success: true)
      discount = props[:subscription][:option_discounts][selected.external_id]
      expect(discount).to include(percents: 20)
      expect(discount).not_to have_key(:option_ids_by_product)
    end

    it "checks every category the code limits" do
      subscription.original_purchase.offer_code.update!(variants: [language, original])
      props = CheckoutPresenter.new(logged_in_user: buyer, ip: "127.0.0.1").subscription_manager_props(subscription: subscription.reload)

      expect(props[:subscription][:option_discounts][original.external_id]).to include(percents: 20)
      expect(props[:subscription][:option_discounts][selected.external_id]).to be_nil
    end

    it "keeps the other category on a restart" do
      expect_reviewed_charge

      expect(service.perform).to include(success: true)
      expect(subscription.reload.original_purchase.variant_attributes).to match_array(expected_versions)
    end

    it "keeps the other category when the new version takes effect at renewal" do
      purchase = subscription.update_current_plan!(new_variants: [selected], new_price: subscription.price, is_applying_plan_change: true,
                                                   skip_preparing_for_charge: true)
      expect(purchase.variant_attributes).to match_array(expected_versions)
    end
  end

  it "keeps the original version on a scheduled change with no version" do
    purchase = subscription.update_current_plan!(new_variants: [nil], new_price: subscription.price, is_applying_plan_change: true,
                                                 skip_preparing_for_charge: true)
    expect(purchase.variant_attributes).to contain_exactly(original)
  end

  it "refuses an unknown version instead of charging for the old version" do
    params[:variants] = ["missing"]
    expect(subscription).not_to receive(:charge!)
    expect(service.perform).to include(success: false, error_message: "This version isn't available. Choose another version.")
    expect(subscription.reload).not_to be_alive
  end

  context "with credit for the rest of this month" do
    let(:purchased_at) { 10.days.ago }
    let(:due) { price - subscription.prorated_discount_price_cents }

    it "charges only the remaining amount after the discount and credit" do
      expect(due).to be_between(100, 799)
      expect_reviewed_charge

      expect(service.perform).to include(success: true)
      expect(subscription.reload.original_purchase.variant_attributes).to contain_exactly(selected)
      expect(subscription.current_subscription_price_cents).to eq(800)
    end

    it "rejects a stale total before making the change" do
      params[:perceived_upgrade_price_cents] = due - 1
      expect(subscription).not_to receive(:charge!)

      expect(service.perform).to include(success: false, error_message: /price just changed/)
      expect(subscription.reload).not_to be_alive
      expect(subscription.original_purchase.variant_attributes).to contain_exactly(original)
    end
  end

  context "when checkout shows a purchasing power parity price" do
    let(:card) { create(:indian_stripe_credit_card, card_country: "ID") }
    let(:price) { 400 }
    let(:local_card_message) { /you must use a card issued in the country you are in/ }

    before do
      product.user.update!(purchasing_power_parity_enabled: true)
      PurchasingPowerParityService.new.set_factor("ID", 0.4)
      subscription.original_purchase.purchase_offer_code_discount.destroy!
      subscription.original_purchase.update_columns(offer_code_id: nil, displayed_price_cents: 1000, price_cents: 1000, ip_country: "United States")
      subscription.reload
      params.merge!(variants: [original.external_id], purchasing_power_parity_country: "Indonesia")
    end

    def expect_refusal(message)
      expect(subscription).not_to receive(:charge!)

      expect(service.perform).to include(success: false, error_message: message)
      expect(subscription.reload).not_to be_alive
      expect(subscription.original_purchase.displayed_price_cents).to eq(1000)
      expect(subscription.original_purchase).not_to be_is_purchasing_power_parity_discounted
    end

    it "charges the discounted price and keeps it for renewals" do
      expect_reviewed_charge(versions: [original])

      expect(service.perform).to include(success: true)
      expect(subscription.reload).to be_alive
      expect(subscription.current_subscription_price_cents).to eq(400)
      expect(subscription.original_purchase).to be_is_purchasing_power_parity_discounted
      expect(subscription.original_purchase.purchasing_power_parity_info.factor).to eq(0.4)
      expect(subscription.original_purchase.ip_country).to eq("United States")
    end

    it "replaces the member's old discount code with the regional price" do
      code = product.offer_codes.sole
      subscription.original_purchase.update_columns(offer_code_id: code.id, displayed_price_cents: 800, price_cents: 800)
      subscription.original_purchase.create_purchase_offer_code_discount!(offer_code: code, offer_code_amount: 20, offer_code_is_percent: true, pre_discount_minimum_price_cents: 1000)
      params[:clear_discount] = true
      expect_reviewed_charge(versions: [original])

      expect(service.perform).to include(success: true)
      expect(subscription.reload.original_purchase.offer_code).to be_nil
      expect(subscription.current_subscription_price_cents).to eq(400)
    end

    context "with a card from another country" do
      let(:card) { create(:indian_stripe_credit_card, card_country: "US") }

      it "refuses the restart before charging" do
        expect_refusal(local_card_message)
      end

      it "restarts when the seller turned off the card country check" do
        product.user.update!(purchasing_power_parity_payment_verification_disabled: true)
        expect_reviewed_charge(versions: [original])

        expect(service.perform).to include(success: true)
      end
    end

    it "uses the buyer's current country, not the one on the first purchase" do
      subscription.original_purchase.update_columns(ip_country: "Indonesia")
      params[:purchasing_power_parity_country] = "United States"

      expect_refusal(/price just changed/)
    end

    it "refuses a price lower than the regional price" do
      params.merge!(perceived_price_cents: 100, perceived_upgrade_price_cents: 100)

      expect_refusal(/price just changed/)
    end

    it "refuses the regional price when the seller doesn't offer it" do
      product.user.update!(purchasing_power_parity_enabled: false)

      expect_refusal(/price just changed/)
    end

    it "refuses the regional price when checkout did not ask for it" do
      params.delete(:purchasing_power_parity_country)

      expect_refusal(/price just changed/)
    end
  end
end
