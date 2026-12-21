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
        params: { variants: [replacement.external_id], purchase: { email: buyer.email, perceived_price_cents: 1000 } }
      )
    end

    before do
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

    it "rejects an unrelated version that checkout does not offer" do
      hidden = create(:variant, variant_category: create(:variant_category, link: product, title: "Format"))
      params[:variants] = [hidden.external_id]
      expect(subscription).not_to receive(:charge!)
      expect(service.perform).to include(success: false, error_message: "Please select a valid version.")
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

    it "rejects two versions from one category" do
      params[:variants] = [original.external_id, selected.external_id]
      expect(subscription).not_to receive(:charge!)
      expect(service.perform).to include(success: false, error_message: "Please select a valid version.")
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
    expect(service.perform).to include(success: false, error_message: "Please select a valid version.")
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
end
