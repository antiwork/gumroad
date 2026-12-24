# frozen_string_literal: true

require "spec_helper"

# The unique lock is off in other specs, which hides whether the one-hour retry stays booked.
describe RecurringChargeWorker, "after a processor error on a renewal" do
  around do |example|
    SidekiqUniqueJobs.use_config(enabled: true) do
      Sidekiq::Testing.server_middleware { |chain| chain.add SidekiqUniqueJobs::Middleware::Server }
      example.run
    ensure
      Sidekiq::Testing.server_middleware { |chain| chain.remove SidekiqUniqueJobs::Middleware::Server }
    end
  end

  let(:started_at) { Time.utc(2027, 1, 1, 12) }
  let(:due_at) { started_at + 1.month }
  let(:product) { create(:membership_product_with_preset_tiered_pricing) }
  let(:credit_card) { create(:indian_stripe_credit_card, card_country: Compliance::Countries::USA.alpha2) }
  let(:subscription) { create(:subscription, link: product, credit_card:, created_at: started_at) }
  let(:processor_unavailable) { ChargeProcessorUnavailableError.new("Connection reset") }

  before do
    travel_to(started_at)
    create(:membership_purchase, subscription:, link: product, credit_card:, price_cents: 10_00, succeeded_at: started_at, created_at: started_at)
    described_class.clear
    allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare!).and_return(true)
    allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do
      answer = answers.shift
      raise answer unless answer == :paid

      ChargeIntent.new.tap { _1.charge = processor_charge(id: "ch_second") }
    end
  end

  after { Sidekiq.redis { |redis| redis.scan("MATCH", "uniquejobs*") { redis.del(_1) } } }

  let(:answers) { [processor_unavailable, :paid] }

  def processor_charge(id: "ch_lost", status: "succeeded", refunded: false, disputed: false)
    BaseProcessorCharge.new.tap do |charge|
      charge.charge_processor_id = StripeChargeProcessor.charge_processor_id
      charge.id = id
      charge.status = status
      charge.refunded = refunded
      charge.disputed = disputed
      charge.fee = 59
      charge.fee_currency = Currency::USD
      charge.card_fingerprint = credit_card.stripe_fingerprint
      charge.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, 10_00)
    end
  end

  def processor_has(charge)
    allow(ChargeProcessor).to receive(:get_or_search_charge).and_return(charge)
  end

  # As FindSubscriptionsWithMissingChargeWorker does.
  def run_missed_renewal
    travel_to(due_at) do
      described_class.perform_async(subscription.id, true)
      described_class.perform_one
    end
  end

  def run_retry
    job = described_class.jobs.sole
    expect(Time.zone.at(job["at"])).to eq(due_at + 1.hour)
    Sidekiq::Queues.delete_for(job["jid"], job["queue"], described_class.to_s)
    travel_to(due_at + 1.hour) { described_class.process_job(job) }
  end

  def tries = subscription.purchases.not_is_original_subscription_purchase.order(:id)

  def expect_charge_calls(count)
    expect(ChargeProcessor).to have_received(:create_payment_intent_or_charge!).exactly(count).times
  end

  it "records the first charge and does not charge again" do
    processor_has(processor_charge)

    run_missed_renewal
    expect(tries.sole).to be_failed
    run_retry

    expect_charge_calls(1)
    expect(tries.sole).to be_successful
    expect(tries.sole.stripe_transaction_id).to eq("ch_lost")
    travel_to(due_at + 5.days) { UnsubscribeAndFailWorker.new.perform(subscription.id) }
    expect(subscription.reload).to be_alive
  end

  it "records the first charge from the daily check when no retry is booked" do
    processor_has(processor_charge)
    run_missed_renewal
    described_class.clear

    travel_to(due_at + 1.day) { described_class.new.perform(subscription.id, true) }

    expect_charge_calls(1)
    expect(tries.sole).to be_successful
  end

  it "charges again when the processor has no charge" do
    processor_has(nil)

    run_missed_renewal
    run_retry

    expect_charge_calls(2)
    expect(tries.pluck(:purchase_state)).to eq(%w[failed successful])
  end

  it "charges again when the first charge failed" do
    processor_has(processor_charge(status: "failed"))

    run_missed_renewal
    run_retry

    expect_charge_calls(2)
  end

  it "charges again when the processor does not know the order" do
    allow(ChargeProcessor).to receive(:get_or_search_charge).and_raise(ChargeProcessorOrderNotFoundError)

    run_missed_renewal
    run_retry

    expect_charge_calls(2)
  end

  it "waits while the first charge is pending" do
    processor_has(processor_charge(status: "pending"))

    run_missed_renewal
    run_retry

    expect_charge_calls(1)
    expect(tries.sole).to be_in_progress
  end

  it "does not charge again after a refund or a dispute, and records no payment" do
    run_missed_renewal

    [{ refunded: true }, { disputed: true }].each do |returned|
      processor_has(processor_charge(**returned))
      travel_to(due_at + 1.hour) { described_class.new.perform(subscription.id) }
    end

    expect_charge_calls(1)
    expect(tries.sole).to be_failed
  end

  it "charges nothing while the processor cannot be asked" do
    allow(ChargeProcessor).to receive(:get_or_search_charge).and_raise(processor_unavailable)

    run_missed_renewal

    expect { run_retry }.to raise_error(ChargeProcessorUnavailableError)
    expect_charge_calls(1)
    expect(tries.sole).to be_failed
  end

  it "finds the lost charge behind a later decline" do
    run_missed_renewal
    lost = tries.sole
    create(:failed_purchase, subscription:, link: product, is_original_subscription_purchase: false,
                             stripe_error_code: "card_declined_insufficient_funds", created_at: due_at + 30.minutes)
    allow(ChargeProcessor).to receive(:get_or_search_charge) { |purchase| processor_charge if purchase == lost }

    run_retry

    expect_charge_calls(1)
    expect(lost.reload).to be_successful
  end

  context "when the renewal applies a scheduled plan change" do
    before do
      create(:subscription_plan_change, subscription:, tier: product.default_tier, recurrence: "monthly", perceived_price_cents: 10_00)
    end

    it "records the first charge and does not charge again" do
      processor_has(processor_charge)

      run_missed_renewal
      expect(tries.sole).to be_failed
      expect(tries.sole).to be_is_upgrade_purchase
      run_retry

      expect_charge_calls(1)
      expect(tries.sole).to be_successful
    end
  end

  it "does not count an upgrade the buyer tried before the renewal was due" do
    run_missed_renewal
    tries.sole.update!(is_upgrade_purchase: true, created_at: due_at - 1.day)
    expect(ChargeProcessor).not_to receive(:get_or_search_charge)

    run_retry

    expect_charge_calls(2)
  end

  it "does not ask the processor after a plain decline" do
    answers.replace([ChargeProcessorCardError.new("card_declined_insufficient_funds", "Your card has insufficient funds."), :paid])
    expect(ChargeProcessor).not_to receive(:get_or_search_charge)

    run_missed_renewal
    travel_to(due_at + 1.hour) { described_class.new.perform(subscription.id) }

    expect_charge_calls(2)
  end
end
