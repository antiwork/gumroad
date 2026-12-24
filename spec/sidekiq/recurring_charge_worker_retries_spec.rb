# frozen_string_literal: true

require "spec_helper"

# The unique lock is off in other specs, which hides dropped retries.
describe RecurringChargeWorker, "retrying a declined renewal" do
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
  let(:card_country) { Compliance::Countries::USA.alpha2 }
  let(:credit_card) { create(:indian_stripe_credit_card, card_country:) }
  let(:subscription) { create(:subscription, link: product, credit_card:, created_at: started_at) }
  let(:soft_decline) { ChargeProcessorCardError.new("card_declined_insufficient_funds", "Your card has insufficient funds.") }
  let(:processor_unavailable) { ChargeProcessorUnavailableError.new("Connection reset") }

  before do
    travel_to(started_at)
    create(:membership_purchase, subscription:, link: product, credit_card:, price_cents: 10_00, succeeded_at: started_at, created_at: started_at)
    described_class.clear
    ChargeDeclinedReminderWorker.clear
    allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare!).and_return(true)
  end

  after { Sidekiq.redis { |redis| redis.scan("MATCH", "uniquejobs*") { redis.del(_1) } } }

  def stub_processor(*answers)
    allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do
      answer = answers.size > 1 ? answers.shift : answers.first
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

  it "retries a soft decline daily through the grace period" do
    stub_processor(soft_decline)

    run_renewal
    retried_at = Array.new(4) { run_next }

    expect(retried_at).to eq([1.day, 2.days, 3.days, 4.days].map { due_at + _1 })
    expect(booked_at).to be_empty
    expect(tries.failed.count).to eq(5)
  end

  it "retries as often when the missed-charge check tries first" do
    stub_processor(soft_decline)

    run_missed_renewal
    4.times { run_next }

    expect(booked_at).to be_empty
    expect(tries.failed.count).to eq(5)
  end

  it "keeps the member when a retry is paid" do
    stub_processor(soft_decline, soft_decline, :paid)

    run_renewal
    2.times { run_next }

    expect(tries.pluck(:purchase_state)).to eq(%w[failed failed successful])
    expect(booked_at).to eq([due_at + 2.days + 1.month])
    travel_to(due_at + 5.days) { UnsubscribeAndFailWorker.new.perform(subscription.id) }
    expect(subscription.reload).to be_alive
  end

  it "skips a booked retry once the buyer has paid" do
    stub_processor(soft_decline, :paid)
    run_renewal
    paid_at = due_at + 3.hours
    travel_to(paid_at) { subscription.reload.charge!(from_failed_charge_email: true) }

    run_next

    expect(ChargeProcessor).to have_received(:create_payment_intent_or_charge!).twice
    expect(booked_at).to eq([paid_at + 1.month])
  end

  it "sends one decline email and one reminder per missed renewal" do
    stub_processor(soft_decline, soft_decline, :paid, soft_decline)

    expect { 2.times { |n| n.zero? ? run_renewal : run_next } }
      .to have_enqueued_mail(CustomerLowPriorityMailer, :subscription_card_declined).with(subscription.id).once
    expect(ChargeDeclinedReminderWorker.jobs.size).to eq(1)

    run_next
    expect { 2.times { run_next } }
      .to have_enqueued_mail(CustomerLowPriorityMailer, :subscription_card_declined).with(subscription.id).once
  end

  it "still emails after a failure in the paid period" do
    create(:failed_purchase, subscription:, link: product, is_original_subscription_purchase: false,
                             stripe_error_code: "card_declined_insufficient_funds", created_at: due_at - 2.days)
    stub_processor(soft_decline)

    expect { run_renewal }
      .to have_enqueued_mail(CustomerLowPriorityMailer, :subscription_card_declined).with(subscription.id)
  end

  describe "when the processor may have taken the money" do
    it "stops when a retry hits a processor error" do
      stub_processor(soft_decline, processor_unavailable)

      run_renewal
      run_next

      expect(booked_at).to be_empty
    end

    it "does not charge twice when Sidekiq reruns a crashed retry" do
      stub_processor(soft_decline, :paid)
      run_renewal
      retry_job = described_class.jobs.sole
      allow_any_instance_of(Purchase).to receive(:update_balance_and_mark_successful!).and_raise("crash")

      expect { run_next }.to raise_error("crash")
      travel_to(due_at + 1.day + 1.minute) { described_class.process_job(retry_job) }

      expect(ChargeProcessor).to have_received(:create_payment_intent_or_charge!).twice
    end

    it "books no daily retry after a processor error" do
      stub_processor(processor_unavailable, soft_decline)
      # The one-hour retry asks for the lost charge first.
      allow(ChargeProcessor).to receive(:get_or_search_charge).and_return(nil)

      run_missed_renewal
      expect(run_next).to eq(due_at + 1.hour)

      expect(booked_at).to be_empty
    end
  end

  context "with an Indian card" do
    let(:card_country) { Compliance::Countries::IND.alpha2 }

    it "books no daily retry" do
      stub_processor(soft_decline)

      run_renewal

      expect(booked_at).to be_empty
    end
  end
end
