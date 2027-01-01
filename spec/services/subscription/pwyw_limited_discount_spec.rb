# frozen_string_literal: true

describe "Pay-what-you-want membership bought with a limited-duration code" do
  let(:seller) { create(:user) }
  let(:product) { create(:membership_product, user: seller, price_cents: minimum) }
  let(:tier) { product.tiers.first }
  let(:minimum) { 5_00 }
  let(:code_attributes) { { amount_cents: nil, amount_percentage: 50 } }
  let(:offer_code) { create(:offer_code, user: seller, products: [product], duration_in_billing_cycles: 1, **code_attributes) }

  before do
    tier.update!(customizable_price: true)
    tier.save_recurring_prices!("monthly" => { enabled: true, price_cents: minimum, suggested_price_cents: nil })
  end

  # Checkout sends `price_cents` before the code and `perceived_price_cents` after it.
  def subscribe(picked:, paid:, quantity: 1)
    order, errors = Order::CreateService.new(params: {
                                               email: "buyer@example.com",
                                               purchase: { full_name: "Buyer", country: "US", state: "CA", city: "San Francisco", zip_code: "94117", street_address: "1 Example St" },
                                               browser_guid: SecureRandom.uuid,
                                               ip_address: "0.0.0.0",
                                               line_items: [{ uid: "membership", permalink: product.unique_permalink, price_cents: picked, perceived_price_cents: paid,
                                                              quantity:, variants: [tier.external_id], price_id: product.prices.alive.first.external_id, discount_code: offer_code.code }],
                                             }).perform
    expect(errors).to be_empty

    subscription = create(:subscription, link: product, user: nil, credit_card: create(:indian_stripe_credit_card, card_country: "US"))
    order.purchases.first.update_columns(subscription_id: subscription.id, purchase_state: "successful", succeeded_at: Time.current,
                                         stripe_transaction_id: "ch_test", stripe_fingerprint: "fingerprint", charge_processor_id: "stripe",
                                         merchant_account_id: MerchantAccount.gumroad("stripe").id)
    subscription.reload
  end

  def page_for(subscription)
    CheckoutPresenter.new(logged_in_user: nil, ip: nil).subscription_manager_props(subscription:)[:subscription]
  end

  def update(subscription, price:, due: 0, **params)
    Subscription::UpdaterService.new(
      subscription:,
      params: { variants: [tier.external_id], price_id: subscription.price.external_id, quantity: 1, use_existing_card: true,
                price_range: price, perceived_price_cents: price, perceived_upgrade_price_cents: due, **params },
      logged_in_user: nil, gumroad_guid: SecureRandom.uuid, remote_ip: "127.0.0.1"
    ).perform
  end

  def replace_card(subscription, price:)
    new_card = create(:indian_stripe_credit_card, card_country: "US")
    allow(CardParamsHelper).to receive_messages(get_card_data_handling_mode: "stripejs.0", check_for_errors: nil, build_chargeable: double("card", present?: true))
    allow(CreditCard).to receive(:create).and_return(new_card)
    expect(update(subscription, price:, use_existing_card: false)).to include(success: true)
    expect(subscription.reload.credit_card).to eq(new_card)
  end

  it "renews at the price the buyer picked once the code ends" do
    subscription = subscribe(picked: 50_00, paid: 25_00)

    expect(subscription.original_purchase).to have_attributes(displayed_price_cents: 25_00, mandate_maximum_displayed_price_cents: 50_00)
    expect(subscription.build_purchase.perceived_price_cents).to eq(50_00)
  end

  it "keeps the picked price for every seat" do
    expect(subscribe(picked: 100_00, paid: 50_00, quantity: 2).build_purchase.perceived_price_cents).to eq(100_00)
  end

  it "does not store a picked price that disagrees with what the buyer paid" do
    expect(subscribe(picked: 500_00, paid: 25_00).build_purchase.perceived_price_cents).to eq(5_00)
  end

  it "keeps the discounted price while the code still applies" do
    offer_code.update!(duration_in_billing_cycles: 2)

    expect(subscribe(picked: 50_00, paid: 25_00).build_purchase.perceived_price_cents).to eq(25_00)
  end

  it "keeps members who joined before the picked price was stored at the minimum" do
    subscription = subscribe(picked: 50_00, paid: 25_00)
    subscription.original_purchase.purchase_offer_code_discount.update!(pre_discount_displayed_price_cents: nil)

    expect(subscription.build_purchase.perceived_price_cents).to eq(5_00)
  end

  it "renews at the picked price after a lapsed member restarts at checkout with the code" do
    subscription = subscribe(picked: 50_00, paid: 25_00)
    travel_to(subscription.end_time_of_subscription + 10.days)
    subscription.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true, deactivated_at: 1.day.ago)
    allow_any_instance_of(Subscription).to receive(:charge!) { |restarted| restarted.build_purchase.tap { _1.purchase_state = "successful" } }

    replacement = create(:indian_stripe_credit_card, card_country: "US", processor_payment_method_id: "pm_restart")
    allow(CreditCard).to receive(:create).and_return(replacement)

    result = Subscription::RestartAtCheckoutService.new(
      subscription:, product:, buyer: nil,
      params: { stripe_payment_method_id: replacement.processor_payment_method_id, variants: [tier.external_id],
                purchase: { price_cents: 60_00, perceived_price_cents: 30_00, quantity: 1, discount_code: offer_code.code } }
    ).perform

    expect(result).to include(success: true)
    expect(subscription.reload.original_purchase).to have_attributes(displayed_price_cents: 30_00, mandate_maximum_displayed_price_cents: 60_00)
    expect(subscription.credit_card).to eq(replacement)
  end

  context "with a code that makes the first payment free" do
    let(:minimum) { 0 }
    let(:code_attributes) { { amount_cents: nil, amount_percentage: 100 } }

    it "does not store the picked price, since no card was saved to charge it to" do
      expect(subscribe(picked: 50_00, paid: 0).original_purchase.purchase_offer_code_discount.pre_discount_displayed_price_cents).to be_nil
    end
  end

  context "with a fixed amount off" do
    let(:code_attributes) { { amount_cents: 2_00 } }

    it "renews at the price the buyer picked" do
      expect(subscribe(picked: 50_00, paid: 48_00).build_purchase.perceived_price_cents).to eq(50_00)
    end
  end

  [[50_00, 25_00], [5_00, 2_50]].each do |picked, paid|
    it "lets a member who picked #{picked} cents replace the card without a price change" do
      subscription = subscribe(picked:, paid:)
      expect(page_for(subscription)).to include(price: picked, original_price: picked)

      expect { replace_card(subscription, price: picked) }.not_to change { subscription.subscription_plan_changes.count }
      expect(subscription.build_purchase.perceived_price_cents).to eq(picked)
    end
  end

  it "defers a lower price to the next renewal instead of charging today" do
    subscription = subscribe(picked: 50_00, paid: 25_00)
    expect(subscription).not_to receive(:charge!)

    expect(update(subscription, price: 40_00)).to include(success: true)
    expect(subscription.reload.subscription_plan_changes.alive.map(&:perceived_price_cents)).to eq([40_00])
  end

  it "restarts a cancelled membership inside its paid period without charging" do
    subscription = subscribe(picked: 50_00, paid: 25_00)
    subscription.update!(cancelled_at: subscription.end_time_of_subscription, cancelled_by_buyer: true)
    expect(subscription).not_to receive(:charge!)

    expect(update(subscription, price: 50_00)).to include(success: true)
    expect(subscription.reload).to be_alive(include_pending_cancellation: false)
    expect(subscription.build_purchase.perceived_price_cents).to eq(50_00)
  end
end
