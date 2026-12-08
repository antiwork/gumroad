# frozen_string_literal: true

require "spec_helper"

describe StripeBalanceCheckService do
  let(:now) { Time.utc(2026, 9, 15, 14, 0) } # Tuesday, after the 10:00 run

  before do
    allow(PayoutEstimates).to receive(:estimate_gumroad_held_stripe_cents_per_user)
      .and_return({ 1 => 300_000_00 })
    allow(PayoutEstimates).to receive(:split_gumroad_held_stripe_cents_by_weekday)
      .and_return({})
    stub_balance(available: 800_000_00, pending: 200_000_00)
    allow(Stripe::Payout).to receive(:list).and_return(double(auto_paging_each: []))
  end

  def stub_balance(available:, pending:)
    allow(Stripe::Balance).to receive(:retrieve).and_return(
      Stripe::Balance.construct_from(
        available: [{ currency: "usd", amount: available }, { currency: "eur", amount: 5_00 }],
        pending: [{ currency: "usd", amount: pending }, { currency: "eur", amount: -3_00 }]
      )
    )
  end

  it "uses the Gumroad-held Stripe estimate as the upcoming payout amount" do
    expect(described_class.new(now:).upcoming_payouts_cents).to eq(300_000_00)
  end

  describe "#payout_end_date" do
    it "is the cutoff of the cycle the announced runs pay" do
      expect(described_class.new(now: Time.utc(2026, 9, 15, 14, 0)).payout_end_date).to eq(Date.new(2026, 9, 11)) # Tue pm
      expect(described_class.new(now: Time.utc(2026, 9, 18, 9, 0)).payout_end_date).to eq(Date.new(2026, 9, 11))  # Fri am, run still ahead
      expect(described_class.new(now: Time.utc(2026, 9, 18, 14, 0)).payout_end_date).to eq(Date.new(2026, 9, 18)) # Fri pm, next cycle
      expect(described_class.new(now: Time.utc(2026, 9, 20, 14, 0)).payout_end_date).to eq(Date.new(2026, 9, 18)) # Sun
    end

    it "switches cycles exactly at Friday's 10:00 UTC run" do
      expect(described_class.new(now: Time.utc(2026, 9, 18, 9, 59, 59)).payout_end_date).to eq(Date.new(2026, 9, 11))
      service = described_class.new(now: Time.utc(2026, 9, 18, 10))
      expect(service.payout_end_date).to eq(Date.new(2026, 9, 18))
      expect(service.next_payout_run_at).to eq(Time.utc(2026, 9, 22, 10))
    end

    it "uses UTC even when the caller and application use another timezone" do
      Time.use_zone("America/Los_Angeles") do
        service = described_class.new(now: Time.zone.local(2026, 12, 18, 2))
        expect(service.payout_end_date).to eq(Date.new(2026, 12, 18))
        expect(service.next_payout_run_at).to eq(Time.utc(2026, 12, 22, 10))
      end
    end

    it "asks the estimate for the announced cycle after Friday's run, when the platform's own next cutoff is a week behind" do
      expect(PayoutEstimates).to receive(:estimate_gumroad_held_stripe_cents_per_user).with(Date.new(2026, 9, 18)).and_return({ 1 => 300_000_00 })

      described_class.new(now: Time.utc(2026, 9, 18, 14, 0))
    end
  end

  it "splits the USD balance into available and pending" do
    service = described_class.new(now:)
    expect(service.available_cents).to eq(800_000_00)
    expect(service.pending_cents).to eq(200_000_00)
    expect(service.current_balance_cents).to eq(1_000_000_00)
  end

  it "ignores a negative pending balance" do
    stub_balance(available: 800_000_00, pending: -50_00)
    expect(described_class.new(now:).current_balance_cents).to eq(800_000_00)
  end

  it "does not need a top-up when the balance covers the payouts" do
    service = described_class.new(now:)
    expect(service.topup_needed?).to eq(false)
    expect(service.topup_amount_cents).to eq(-700_000_00)
  end

  it "needs a top-up of the shortfall when the balance is below the payouts" do
    stub_balance(available: 150_000_00, pending: 50_000_00)
    service = described_class.new(now:)
    expect(service.topup_needed?).to eq(true)
    expect(service.topup_amount_cents).to eq(100_000_00)
  end

  it "treats a missing USD balance as zero" do
    allow(Stripe::Balance).to receive(:retrieve).and_return(Stripe::Balance.construct_from(available: [], pending: []))
    expect(described_class.new(now:).current_balance_cents).to eq(0)
  end

  describe "#next_payout_run_at" do
    it "is the next 10:00 UTC Tuesday-Friday run" do
      expect(described_class.new(now: Time.utc(2026, 9, 15, 14, 0)).next_payout_run_at).to eq(Time.utc(2026, 9, 16, 10, 0)) # Tue pm -> Wed
      expect(described_class.new(now: Time.utc(2026, 9, 15, 9, 0)).next_payout_run_at).to eq(Time.utc(2026, 9, 15, 10, 0))  # Tue am -> Tue
      expect(described_class.new(now: Time.utc(2026, 9, 18, 14, 0)).next_payout_run_at).to eq(Time.utc(2026, 9, 22, 10, 0)) # Fri pm -> Tue
      expect(described_class.new(now: Time.utc(2026, 9, 20, 14, 0)).next_payout_run_at).to eq(Time.utc(2026, 9, 22, 10, 0)) # Sun -> Tue
    end
  end

  describe "#cycle_last_run_at" do
    it "is the Friday 10:00 UTC run that closes the cycle the next run belongs to" do
      expect(described_class.new(now: Time.utc(2026, 9, 15, 14, 0)).cycle_last_run_at).to eq(Time.utc(2026, 9, 18, 10, 0)) # Tue pm -> this Fri
      expect(described_class.new(now: Time.utc(2026, 9, 18, 9, 0)).cycle_last_run_at).to eq(Time.utc(2026, 9, 18, 10, 0))  # Fri am -> today
      expect(described_class.new(now: Time.utc(2026, 9, 18, 14, 0)).cycle_last_run_at).to eq(Time.utc(2026, 9, 25, 10, 0)) # Fri pm -> next Fri
    end
  end

  describe "#balance_read_at" do
    it "is in UTC" do
      Time.use_zone("America/Los_Angeles") do
        travel_to(Time.zone.local(2026, 12, 18, 2)) do
          service = described_class.new
          expect(service.balance_read_at).to eq(Time.utc(2026, 12, 18, 10))
          expect(service.balance_read_at.zone).to eq("UTC")
        end
      end
    end

    it "is when the provider read returned, after a slow estimate and a slow provider call, while the schedule keeps the injected time" do
      allow(PayoutEstimates).to receive(:estimate_gumroad_held_stripe_cents_per_user) do
        travel 150.seconds
        { 1 => 300_000_00 }
      end
      allow(Stripe::Balance).to receive(:retrieve) do
        travel 40.seconds
        Stripe::Balance.construct_from(available: [], pending: [])
      end

      travel_to(Time.utc(2026, 9, 18, 9, 59)) do
        service = described_class.new(now: Time.current)

        expect(service.balance_read_at).to eq(Time.utc(2026, 9, 18, 10, 2, 10))
        expect(service.next_payout_run_at).to eq(Time.utc(2026, 9, 18, 10)) # from the injected 09:59, not the 10:02 read
      end
    end
  end

  describe "#per_run_estimate_cents" do
    it "splits the announced cycle's per-user estimate by the weekday each run draws" do
      allow(PayoutEstimates).to receive(:estimate_gumroad_held_stripe_cents_per_user)
        .with(Date.new(2026, 9, 11)).and_return({ 1 => 120_000_00, 2 => 90_000_00, 3 => 90_000_00 })
      expect(PayoutEstimates).to receive(:split_gumroad_held_stripe_cents_by_weekday)
        .with({ 1 => 120_000_00, 2 => 90_000_00, 3 => 90_000_00 })
        .and_return({ tuesday: 120_000_00, wednesday: 90_000_00, thursday: 90_000_00 })

      expect(described_class.new(now:).per_run_estimate_cents)
        .to eq(tuesday: 120_000_00, wednesday: 90_000_00, thursday: 90_000_00)
    end
  end

  describe "cohorts whose run already passed" do
    before do
      allow(PayoutEstimates).to receive(:estimate_gumroad_held_stripe_cents_per_user)
        .and_return({ 1 => 180_000_00, 2 => 95_000_00, 3 => 75_000_00 })
      allow(PayoutEstimates).to receive(:split_gumroad_held_stripe_cents_by_weekday)
        .and_return({ tuesday: 180_000_00, wednesday: 95_000_00, thursday: 75_000_00 })
      stub_balance(available: 90_000_00, pending: 165_000_00)
    end

    it "leaves the cohort of a run that already passed out of the amount the balance must cover" do
      service = described_class.new(now:) # Tuesday after the run
      expect(service.past_run_weekdays).to eq([:tuesday])
      expect(service.already_run_cents).to eq(180_000_00)
      expect(service.upcoming_payouts_cents).to eq(170_000_00)
      expect(service.topup_needed?).to eq(false)
    end

    it "counts every cohort before the cycle's first run" do
      service = described_class.new(now: Time.utc(2026, 9, 14, 14, 0)) # Monday
      expect(service.past_run_weekdays).to eq([])
      expect(service.upcoming_payouts_cents).to eq(350_000_00)
      expect(service.topup_needed?).to eq(true)
    end

    it "keeps every cohort in the total and reports the error when the weekday split fails" do
      error = ActiveRecord::StatementTimeout.new("Query execution was interrupted")
      allow(PayoutEstimates).to receive(:split_gumroad_held_stripe_cents_by_weekday).and_raise(error)
      expect(ErrorNotifier).to receive(:notify).with(error)

      service = described_class.new(now:) # Tuesday after the run
      expect(service.already_run_cents).to be_nil
      expect(service.upcoming_payouts_cents).to eq(350_000_00)
    end
  end

  describe "sellers not due by their payout cadence" do
    it "leaves out monthly sellers outside the month's last cycle and keeps them in it" do
      monthly = create(:user, payout_frequency: User::PayoutSchedule::MONTHLY)
      weekly = create(:user)
      allow(PayoutEstimates).to receive(:estimate_gumroad_held_stripe_cents_per_user)
        .and_return({ monthly.id => 50_000_00, weekly.id => 10_000_00 })

      mid_month = described_class.new(now:) # cycle Friday 2026-09-18, not the last Friday of September
      expect(mid_month.upcoming_payouts_cents).to eq(10_000_00)
      expect(mid_month.not_due_by_cadence_cents).to eq(50_000_00)

      month_end = described_class.new(now: Time.utc(2026, 9, 22, 14, 0)) # cycle Friday 2026-09-25, the last one
      expect(month_end.upcoming_payouts_cents).to eq(60_000_00)
      expect(month_end.not_due_by_cadence_cents).to eq(0)
    end
  end

  describe "#day_before_first_run?" do
    it "is true only on the day before the cycle's first run" do
      expect(described_class.new(now: Time.utc(2026, 9, 14, 14, 0)).day_before_first_run?).to eq(true)  # Monday, next run Tuesday
      expect(described_class.new(now: Time.utc(2026, 9, 13, 14, 0)).day_before_first_run?).to eq(false) # Sunday, next run Tuesday
      expect(described_class.new(now: Time.utc(2026, 9, 15, 14, 0)).day_before_first_run?).to eq(false) # Tuesday pm, next run Wednesday
      expect(described_class.new(now: Time.utc(2026, 9, 18, 14, 0)).day_before_first_run?).to eq(false) # Friday pm, next run Tuesday
    end
  end

  describe "#swept_to_bank_last_day_cents" do
    it "returns zero for empty payout pages" do
      service = described_class.new(now:)
      expect(service.swept_to_bank_last_day_cents).to eq(0)
      expect(service.sweeps_in_flight_last_day_cents).to eq(0)
    end

    it "sums the last day's USD bank payouts, counting only paid ones" do
      payouts = [
        Stripe::Payout.construct_from(currency: "usd", amount: 301_513_34, status: "paid"),
        Stripe::Payout.construct_from(currency: "usd", amount: 10_00, status: "failed"),
        Stripe::Payout.construct_from(currency: "eur", amount: 10_00, status: "paid"),
      ]
      expect(Stripe::Payout).to receive(:list).with(created: { gte: (now - 1.day).to_i }, limit: 100)
        .once.and_return(double(auto_paging_each: payouts))

      service = described_class.new(now:)
      expect(service.swept_to_bank_last_day_cents).to eq(301_513_34)
      expect(service.sweeps_in_flight_last_day_cents).to eq(0)
    end

    it "sums the last day's USD bank payouts Stripe has debited but not settled, reading the payouts once" do
      payouts = [
        Stripe::Payout.construct_from(currency: "usd", amount: 301_513_34, status: "paid"),
        Stripe::Payout.construct_from(currency: "usd", amount: 500_00, status: "pending"),
        Stripe::Payout.construct_from(currency: "usd", amount: 300_00, status: "in_transit"),
        Stripe::Payout.construct_from(currency: "usd", amount: 10_00, status: "failed"),
        Stripe::Payout.construct_from(currency: "eur", amount: 20_00, status: "pending"),
        Stripe::Payout.construct_from(currency: "usd", amount: 40_00, status: "canceled"),
      ]
      expect(Stripe::Payout).to receive(:list).with(created: { gte: (now - 1.day).to_i }, limit: 100)
        .once.and_return(double(auto_paging_each: payouts))

      service = described_class.new(now:)
      expect(service.sweeps_in_flight_last_day_cents).to eq(800_00)
      expect(service.swept_to_bank_last_day_cents).to eq(301_513_34)
    end
  end
end
