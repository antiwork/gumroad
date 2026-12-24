# frozen_string_literal: true

require "spec_helper"

# The unique lock is off in other specs, which hides dropped bookings.
describe RecurringChargeWorker, "booking the next renewal" do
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
  end

  after { Sidekiq.redis { |redis| redis.scan("MATCH", "uniquejobs*") { redis.del(_1) } } }

  def stub_processor(answer)
    allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do
      raise answer unless answer == :paid

      ChargeIntent.new.tap { _1.charge = processor_charge }
    end
  end

  def processor_charge
    BaseProcessorCharge.new.tap do |charge|
      charge.charge_processor_id = StripeChargeProcessor.charge_processor_id
      charge.id = "ch_renewal"
      charge.status = "succeeded"
      charge.refunded = false
      charge.fee = 59
      charge.fee_currency = Currency::USD
      charge.card_fingerprint = credit_card.stripe_fingerprint
      charge.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, 10_00)
    end
  end

  def run_renewal
    travel_to(due_at - 1.minute) { subscription.reload.schedule_charge(due_at) }
    run_next
  end

  # As FindSubscriptionsWithMissingChargeWorker does.
  def run_missed_renewal
    travel_to(due_at) do
      described_class.perform_async(subscription.id, true)
      described_class.perform_one
    end
  end

  def run_next
    job = described_class.jobs.min_by { _1["at"] }
    Sidekiq::Queues.delete_for(job["jid"], job["queue"], described_class.to_s)
    Time.zone.at(job["at"]).tap { |at| travel_to(at) { described_class.process_job(job) } }
  end

  def booked_at = described_class.jobs.map { Time.zone.at(_1["at"]) }.sort
  def tries = subscription.purchases.not_is_original_subscription_purchase

  it "books the next renewal after a scheduled one is paid" do
    stub_processor(:paid)

    run_renewal
    expect(booked_at).to eq([due_at + 1.month])

    run_next
    expect(booked_at).to eq([due_at + 2.months])
    expect(tries.successful.count).to eq(2)
  end

  it "books it once when the missed-charge check makes the charge" do
    stub_processor(:paid)

    run_missed_renewal

    expect(booked_at).to eq([due_at + 1.month])
  end

  it "books the paid period's renewal when a run finds nothing due" do
    paid_at = due_at - 3.days
    create(:membership_purchase, subscription:, link: product, credit_card:, is_original_subscription_purchase: false,
                                 price_cents: 10_00, succeeded_at: paid_at, created_at: paid_at)
    described_class.clear

    run_renewal

    expect(booked_at).to eq([paid_at + 1.month])
    expect(tries.count).to eq(1)
  end

  it "books nothing after a declined renewal" do
    stub_processor(ChargeProcessorCardError.new("card_declined_expired_card", "Your card has expired."))

    run_renewal

    expect(tries.failed.count).to eq(1)
    expect(booked_at).to be_empty
  end

  it "keeps the one-hour retry off after a processor error" do
    stub_processor(processor_unavailable)

    run_renewal

    expect(tries.failed.count).to eq(1)
    expect(booked_at).to be_empty
  end

  it "books nothing once the membership has all its charges" do
    stub_processor(:paid)
    subscription.update!(charge_occurrence_count: 2)

    run_renewal

    expect(tries.successful.count).to eq(1)
    expect(booked_at).to be_empty
  end

  it "books nothing for a membership the buyer has cancelled" do
    stub_processor(:paid)
    allow_any_instance_of(Subscription).to receive(:charge!).and_wrap_original do |charge, **args|
      charge.call(**args).tap { charge.receiver.update!(cancelled_at: 1.month.from_now) }
    end

    run_renewal

    expect(booked_at).to be_empty
  end
end
