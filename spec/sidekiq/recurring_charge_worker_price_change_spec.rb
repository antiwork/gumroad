# frozen_string_literal: true

require "spec_helper"

describe RecurringChargeWorker, "when the card step of a plan change fails" do
  let(:product) { create(:membership_product_with_preset_tiered_pricing) }
  let(:tier) { product.tiers.first }
  let(:purchase) { create(:membership_purchase, link: product, price_cents: 10_00, variant_attributes: [tier], card_visual: "**** 4242") }
  let(:subscription) { purchase.subscription }

  before { subscription.update!(credit_card: nil, user: create(:user)) }

  def renew_with_price(price_cents, from_seller: true)
    create(:subscription_plan_change, subscription:, tier:, recurrence: "monthly", perceived_price_cents: price_cents,
                                      for_product_price_change: from_seller, effective_on: Date.current, notified_subscriber_at: Time.current)
    travel_to(subscription.end_time_of_subscription + 1.minute)
    described_class.new.perform(subscription.id)
    subscription.reload
  end

  { "a raise" => [12_00, true], "a price cut" => [8_00, true], "the member's own change" => [8_00, false] }.each do |name, (price_cents, from_seller)|
    it "bills #{name}, and later ends the membership, of a member without a card" do
      renew_with_price(price_cents, from_seller:)

      expect(subscription.purchases.last).to be_failed
      expect(subscription.purchases.last.displayed_price_cents).to eq price_cents

      travel_to(Subscription::ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE.from_now + 1.day)
      described_class.new.perform(subscription.id, true)
      expect(subscription.reload).not_to be_alive
    end
  end

  it "does not move a member without a card whose country fails the location check" do
    purchase.update_columns(country: "Germany", ip_country: "France", card_country: "US")

    expect { renew_with_price(12_00) }.not_to change { subscription.reload.purchases.count }

    expect(subscription.current_subscription_price_cents).to eq 10_00
    expect(subscription.subscription_plan_changes.alive.sole).not_to be_applied
  end

  it "does not give a member without a card a longer period" do
    create(:price, link: product, recurrence: "yearly", price_cents: 90_00)
    create(:subscription_plan_change, subscription:, tier:, recurrence: "yearly", perceived_price_cents: 90_00)
    travel_to(subscription.end_time_of_subscription + 1.minute)

    expect { described_class.new.perform(subscription.id) }.not_to change { subscription.reload.recurrence }.from("monthly")
    expect(subscription).to be_overdue_for_charge
    expect(subscription.subscription_plan_changes.alive.sole).not_to be_applied
  end

  it "does not bill a fixed-length member whose code made the membership free" do
    offer_code = create(:percentage_offer_code, products: [product], amount_percentage: 100)
    purchase.update!(offer_code:, displayed_price_cents: 0)
    offer_code.mark_deleted!
    subscription.update!(charge_occurrence_count: 12)

    expect { renew_with_price(12_00) }.not_to change { subscription.purchases.count }

    expect(subscription).to be_alive
    expect(subscription.current_subscription_price_cents).to eq 0
  end

  it "keeps the full new price when the member's code ran out before the change" do
    tier.prices.alive.is_buy.find_by!(recurrence: "monthly").update!(price_cents: 12_00)
    offer_code = create(:percentage_offer_code, products: [product], amount_percentage: 80, duration_in_billing_cycles: 1)
    purchase.update!(offer_code:, displayed_price_cents: 2_00)
    purchase.create_purchase_offer_code_discount!(
      offer_code:, offer_code_amount: 80, offer_code_is_percent: true,
      pre_discount_minimum_price_cents: 10_00, duration_in_billing_cycles: 1
    )

    renew_with_price(12_00)
    expect(subscription.purchases.last.displayed_price_cents).to eq 12_00

    create(:purchase, link: product, subscription:, price_cents: 12_00)
    expect(Subscription.find(subscription.id).current_subscription_price_cents).to eq 12_00
  end

  context "because the processor is down" do
    before do
      card = CreditCard.new(charge_processor_id: "stripe", visual: "**** 4242", card_type: "visa")
      card.save!(validate: false)
      subscription.update!(credit_card: card)
      chargeable = instance_double(Chargeable, charge_processor_ids: ["stripe"], charge_processor_id: "stripe", visual: "**** 4242", expiry_month: nil, expiry_year: nil)
      allow(chargeable).to receive(:prepare!).and_raise(ChargeProcessorUnavailableError)
      allow_any_instance_of(CreditCard).to receive(:to_chargeable).and_return(chargeable)
    end

    it "tries the new price, not the old one" do
      renew_with_price(12_00)

      expect(subscription.purchases.last).to be_failed
      expect(subscription.purchases.last.displayed_price_cents).to eq 12_00
      expect(subscription.current_subscription_price_cents).to eq 12_00
      expect(subscription.original_purchase.card_visual).to eq "**** 4242"
    end

    it "waits for the next run when the member is switching to a longer period" do
      create(:price, link: product, recurrence: "yearly", price_cents: 90_00)
      create(:subscription_plan_change, subscription:, tier:, recurrence: "yearly", perceived_price_cents: 90_00)
      travel_to(subscription.end_time_of_subscription + 1.minute)

      expect { described_class.new.perform(subscription.id) }.not_to change { subscription.reload.recurrence }.from("monthly")
      expect(subscription.subscription_plan_changes.alive.sole).not_to be_applied
    end

    it "waits for the next run when the card needs an Indian mandate" do
      allow_any_instance_of(CreditCard).to receive(:requires_mandate?).and_return(true)

      renew_with_price(12_00)

      expect(subscription.current_subscription_price_cents).to eq 10_00
      expect(subscription.subscription_plan_changes.alive.sole).not_to be_applied
    end

    it "goes to the full new price once the member's code has run out" do
      tier.prices.alive.is_buy.find_by!(recurrence: "monthly").update!(price_cents: 12_00)
      offer_code = create(:percentage_offer_code, products: [product], amount_percentage: 50, duration_in_billing_cycles: 2)
      purchase.update!(offer_code:, displayed_price_cents: 5_00)
      purchase.create_purchase_offer_code_discount!(
        offer_code:, offer_code_amount: 50, offer_code_is_percent: true,
        pre_discount_minimum_price_cents: 10_00, duration_in_billing_cycles: 2
      )

      renew_with_price(6_00)
      expect(subscription.current_subscription_price_cents).to eq 6_00

      create(:purchase, link: product, subscription:, price_cents: 6_00)
      expect(Subscription.find(subscription.id).current_subscription_price_cents).to eq 12_00
    end
  end
end
