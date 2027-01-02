# frozen_string_literal: true

require "spec_helper"

describe Subscription::AcceptCancellationOfferService do
  let(:started_at) { Time.utc(2027, 1, 1, 12) }
  let(:seller) { create(:user) }
  let(:currency) { Currency::USD }
  let(:product) { create(:membership_product_with_preset_tiered_pricing, user: seller, price_currency_type: currency, recurrence_price_values: [{ "monthly": { enabled: true, price_cents: 10_00 } }, { "monthly": { enabled: true, price_cents: 20_00 } }]) }
  let(:tier) { product.tiers.first }
  let(:card) { create(:indian_stripe_credit_card, card_country: Compliance::Countries::USA.alpha2) }
  let(:subscription) { create(:subscription, link: product, credit_card: card, created_at: started_at) }
  let(:discount) { { amount_percentage: 25, duration_in_billing_cycles: 3 } }
  let!(:offer_code) { create(:cancellation_discount_offer_code, user: seller, products: [product], amount_cents: nil, **discount) }
  let(:purchase_params) { { displayed_price_cents: 10_00 } }

  before do
    travel_to(started_at)
    create(:membership_purchase, subscription:, link: product, tier:, price_cents: 10_00, credit_card: card, succeeded_at: started_at, created_at: started_at, **purchase_params)
    Feature.activate_user(Subscription::CancellationOffer::FEATURE, seller)
    allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare!).and_return(true)
    allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) { ChargeIntent.new.tap { _1.charge = processor_charge } }
  end

  def processor_charge
    BaseProcessorCharge.new.tap do |charge|
      charge.charge_processor_id = StripeChargeProcessor.charge_processor_id
      charge.id = "ch_#{SecureRandom.hex}"
      charge.status = "succeeded"
      charge.refunded = false
      charge.fee = 59
      charge.fee_currency = Currency::USD
      charge.card_fingerprint = card.stripe_fingerprint
      charge.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, 10_00)
    end
  end

  def membership = Subscription.find(subscription.id)

  def accept(price_cents: 7_50, payments: discount[:duration_in_billing_cycles], plan_revision: Subscription::CancellationOffer.new(membership).plan_revision)
    described_class.new(subscription: membership, price_cents:, payments:, plan_revision:).perform
  end

  def payments = subscription.purchases.successful.not_is_original_subscription_purchase.order(:id)

  # Lets the real worker make the payments when they are due, and gives the price of each.
  def renew(times)
    times.times do
      travel_to(membership.end_time_of_subscription + 1.minute)
      expect { RecurringChargeWorker.new.perform(subscription.id) }.to change { payments.count }.by(1)
    end
    payments.last(times).map(&:displayed_price_cents)
  end

  it "lowers the next payments, and then the regular price comes back" do
    expect(accept).to eq(success: true)

    expect(renew(5)).to eq([7_50, 7_50, 7_50, 10_00, 10_00])
    expect(payments.map(&:price_cents)).to eq([7_50, 7_50, 7_50, 10_00, 10_00])
    expect(payments.map(&:offer_code)).to eq([offer_code, offer_code, offer_code, nil, nil])
  end

  it "counts from the day the offer is taken, not from the first payment" do
    renew(4)
    accept

    expect(renew(4)).to eq([7_50, 7_50, 7_50, 10_00])
  end

  it "charges nothing now and keeps the date of the next payment" do
    expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)

    expect { accept }.not_to change { [membership.end_time_of_subscription, payments.count] }
  end

  it "keeps the member's tier and the links they have" do
    link = membership.original_purchase.create_url_redirect!

    accept

    expect(link.reload.purchase.subscription_grants_access?).to eq(true)
    expect(membership.original_purchase).to have_attributes(tier:, email: link.purchase.email, url_redirect: be_present)
  end

  it "tells the seller's apps about the new price" do
    accept

    resource_name, subscription_id, params = PostToPingEndpointsWorker.jobs.sole["args"].last(3)
    expect([resource_name, subscription_id]).to eq([ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, subscription.id])
    expect(params).to include("type" => "downgrade", "old_plan" => hash_including("price_cents" => 10_00), "new_plan" => hash_including("price_cents" => 7_50))
  end

  it "tells them the regular price as the old one when an earlier discount has ended" do
    half_off = create(:percentage_offer_code, user: seller, code: "half", products: [product], amount_percentage: 50)
    signup = membership.original_purchase
    signup.update!(offer_code: half_off, displayed_price_cents: 5_00)
    signup.create_purchase_offer_code_discount!(offer_code: half_off, offer_code_amount: 50, offer_code_is_percent: true, pre_discount_minimum_price_cents: 10_00, duration_in_billing_cycles: 1)

    expect(accept).to eq(success: true)

    expect(PostToPingEndpointsWorker.jobs.sole["args"].last).to include("old_plan" => hash_including("price_cents" => 10_00), "new_plan" => hash_including("price_cents" => 7_50))
    expect(renew(4)).to eq([7_50, 7_50, 7_50, 10_00])
  end

  context "when the discount has no end" do
    let(:discount) { { amount_percentage: 25, duration_in_billing_cycles: nil } }

    it "lowers every payment" do
      accept

      expect(renew(4)).to all(eq(7_50))
    end
  end

  context "when the discount is an amount" do
    let(:discount) { { amount_percentage: nil, amount_cents: 1_50, duration_in_billing_cycles: 1 } }
    let(:purchase_params) { { price_cents: 30_00, displayed_price_cents: 30_00, quantity: 3 } }

    it "takes it off every seat" do
      expect(accept(price_cents: 25_50)).to eq(success: true)

      expect(renew(2)).to eq([25_50, 30_00])
      expect(payments.map(&:quantity)).to eq([3, 3])
    end
  end

  context "when the product has another currency" do
    let(:currency) { Currency::EUR }
    let(:purchase_params) { { price_cents: 11_00, displayed_price_cents: 10_00, displayed_price_currency_type: Currency::EUR, rate_converted_to_usd: "0.91" } }

    it "lowers the price in that currency" do
      expect(accept).to eq(success: true)

      expect(renew(4)).to eq([7_50, 7_50, 7_50, 10_00])
    end
  end

  context "when the member chose what to pay" do
    let(:purchase_params) { { price_cents: 24_00, displayed_price_cents: 24_00 } }

    before { tier.update!(customizable_price: true) }

    it "lowers that price, and then it comes back" do
      expect(accept(price_cents: 18_00)).to eq(success: true)

      expect(renew(4)).to eq([18_00, 18_00, 18_00, 24_00])
    end
  end

  context "when the tier costs more for new members" do
    before { tier.prices.alive.is_buy.sole.update!(price_cents: 16_00) }

    it "lowers the member's own price, and then that price comes back" do
      expect(accept).to eq(success: true)

      expect(renew(4)).to eq([7_50, 7_50, 7_50, 10_00])
    end
  end

  it "keeps the deal when the seller changes or removes the offer later" do
    accept
    offer_code.update!(amount_percentage: 10, duration_in_billing_cycles: 1)
    expect(renew(1)).to eq([7_50])

    offer_code.mark_deleted!
    expect(renew(3)).to eq([7_50, 7_50, 10_00])
  end

  it "doesn't change what the member paid for the current month" do
    upgrade = create(:purchase, link: product, subscription:, price_cents: 5_00, is_upgrade_purchase: true, credit_card: card, created_at: started_at, succeeded_at: started_at)
    expect(membership.current_period_paid_price_cents).to eq(10_00)

    accept

    expect(membership.last_successful_charge).to eq(upgrade)
    expect(membership.current_period_paid_price_cents).to eq(10_00)
  end

  describe "a refusal" do
    def expect_refusal(message, **options)
      result = nil
      expect { result = accept(**options) }.not_to change { [membership.original_purchase.id, membership.next_charge_price_cents] }
      expect(result).to eq(success: false, error_message: message)
      expect(PostToPingEndpointsWorker.jobs).to be_empty
    end

    it "comes when the price isn't the one the member was shown" do
      expect_refusal "This offer just changed. Check it and try again.", price_cents: 5_00
    end

    it "comes when the lower price is for another number of payments than the member was shown" do
      [1, 12, nil].each { |payments| expect_refusal "This offer just changed. Check it and try again.", payments: }
    end

    it "refuses an offer after the worker has priced a renewal but before it records the payment" do
      # The worker checks when the previous payment started. The offer checks when it succeeded.
      membership.original_purchase.update!(succeeded_at: started_at + 20.seconds)
      revision = Subscription::CancellationOffer.new(membership).plan_revision
      travel_to(started_at + 1.month + 5.seconds)

      result = nil
      allow_any_instance_of(Subscription).to receive(:process_purchase!).and_wrap_original do |process, *args, **options|
        result = accept(plan_revision: revision)
        process.call(*args, **options)
      end
      RecurringChargeWorker.new.perform(subscription.id)

      expect(result).to eq(success: false, error_message: "Your membership is still updating. Please try again shortly.")
      expect(membership.original_purchase.offer_code).to be_nil
      expect(payments.map(&:displayed_price_cents)).to eq([10_00])
    end

    it "requires confirmation of the new payment date when the membership renews with the offer open" do
      revision = Subscription::CancellationOffer.new(membership).plan_revision
      expect(renew(1)).to eq([10_00])
      PostToPingEndpointsWorker.clear

      expect_refusal "This offer just changed. Check it and try again.", plan_revision: revision

      expect(accept).to eq(success: true)
      expect(renew(4)).to eq([7_50, 7_50, 7_50, 10_00])
    end

    it "refuses the same lower price when a different plan costs more after the discount" do
      old_offer = Subscription::CancellationOffer.new(membership)
      old_terms = { price_cents: old_offer.price_cents, payments: old_offer.payments, plan_revision: old_offer.plan_revision }
      other = product.tiers.second
      other.prices.alive.is_buy.sole.update!(price_cents: 15_00)
      membership.update_current_plan!(new_variants: [other], new_price: membership.price, perceived_price_cents: 15_00, is_applying_plan_change: true, skip_preparing_for_charge: true)
      offer_code.update!(amount_percentage: 50)
      expect(membership.next_charge_price_cents).to eq(15_00)
      expect(Subscription::CancellationOffer.new(membership).price_cents).to eq(old_terms[:price_cents])

      expect_refusal "This offer just changed. Check it and try again.", **old_terms
    end

    it "comes when the offer is gone" do
      offer_code.mark_deleted!

      expect_refusal "This offer is no longer available."
    end

    it "comes the second time" do
      accept
      PostToPingEndpointsWorker.clear

      expect_refusal "This offer is no longer available."
    end

    it "has words for the member when the new plan can't be saved" do
      allow_any_instance_of(Subscription).to receive(:update_current_plan!).and_raise(ActiveRecord::RecordInvalid)

      expect_refusal "We couldn't save this. Please try again."
    end

    it "comes while something else updates the membership" do
      allow(SuoSemaphore).to receive(:subscription_update).and_return(instance_double(Suo::Client::Redis, lock: nil))

      expect_refusal "Your membership is still updating. Please try again shortly."
    end
  end
end
