# frozen_string_literal: true

# Determines whether Gumroad's Stripe platform balance is large enough to
# fund the upcoming seller payouts. Stripe pays out Gumroad's balance to
# Gumroad's bank automatically, and seller payouts (platform -> connected
# account transfers) draw from the same balance, so the balance can be
# starved before a payout cycle runs. This service powers a proactive alert
# so the balance can be topped up before any seller payout fails.
class StripeBalanceCheckService
  # Scheduled payout jobs fire at UTC 10:00 Tuesday-Friday (config/sidekiq_schedule.yml).
  PAYOUT_RUN_HOUR_UTC = 10
  PAYOUT_RUN_WDAYS = [2, 3, 4, 5].freeze
  # Sweeps Stripe has debited the balance for but not settled at the bank yet.
  UNSETTLED_PAYOUT_STATUSES = %w[pending in_transit].freeze

  def initialize(now: Time.current)
    @now = now.utc
    # The cutoff of the cycle this check announces, not `next_scheduled_payout_end_date`: that one
    # still points at the cycle that just paid for the rest of Friday, so after Friday's run the
    # amount and the run dates would describe different cycles.
    @payout_end_date = cycle_last_run_at.to_date - User::PayoutSchedule::PAYOUT_DELAY_DAYS
    estimated_per_user_cents = PayoutEstimates.estimate_gumroad_held_stripe_cents_per_user(@payout_end_date)
    @per_user_payouts_cents = PayoutEstimates.drop_sellers_not_due_by_cadence(estimated_per_user_cents, cycle_last_run_at.to_date)
    @not_due_by_cadence_cents = estimated_per_user_cents.values.sum - @per_user_payouts_cents.values.sum
    # A cohort whose run already passed this cycle is not drawn again until the next cycle (only a
    # re-issue or a manual payout draws part of it), so it is not part of what the balance must cover.
    # If the weekday split fails, keep those cohorts in the total (the estimate errs high) and still
    # send a verdict; `already_run_cents` is nil then, and the message says so.
    @already_run_cents = begin
      past_run_weekdays.sum { |weekday| per_run_estimate_cents[weekday].to_i }
    rescue ActiveRecord::ActiveRecordError => e
      ErrorNotifier.notify(e)
      nil
    end
    @upcoming_payouts_cents = @per_user_payouts_cents.values.sum - @already_run_cents.to_i

    balance = Stripe::Balance.retrieve
    # Stamped once the read returns, not from `now`: the aggregate above and the provider call can
    # each take minutes, and two readings of a moving balance must not look like a contradiction.
    @balance_read_at = Time.current.utc
    @available_cents = usd_cents(balance.available)
    # Pending sales settle within a couple of business days -- inside the weekly payout window --
    # so they fund the upcoming payouts. Available-only over-reports the top-up and fires false alarms.
    @pending_cents = [usd_cents(balance.pending), 0].max
  end

  attr_reader :balance_read_at, :upcoming_payouts_cents, :available_cents, :pending_cents, :payout_end_date,
              :already_run_cents, :not_due_by_cadence_cents

  # Weekdays whose run this cycle is already behind us.
  def past_run_weekdays
    PAYOUT_RUN_WDAYS.filter_map do |wday|
      PayoutRailSchedule::WEEKDAYS[wday] if run_at_for_wday(wday) < next_payout_run_at
    end
  end

  def run_at_for_wday(wday)
    cycle_last_run_at - (PAYOUT_RUN_WDAYS.last - wday).days
  end

  def current_balance_cents
    available_cents + pending_cents
  end

  def topup_amount_cents
    @topup_amount_cents ||= upcoming_payouts_cents - current_balance_cents
  end

  def topup_needed?
    topup_amount_cents > 0
  end

  # The cycle split by weekday cohort, from the same per-user estimate. For a cohort whose run already
  # passed it is what that run left unpaid, which is left out of `upcoming_payouts_cents`.
  def per_run_estimate_cents
    @per_run_estimate_cents ||= PayoutEstimates.split_gumroad_held_stripe_cents_by_weekday(@per_user_payouts_cents)
  end

  # The daily check that lands the day before the cycle's first run re-sends the verdict even with no
  # transition.
  def day_before_first_run?
    next_payout_run_at.wday == PAYOUT_RUN_WDAYS.first && next_payout_run_at.to_date == @now.to_date + 1
  end

  # The next scheduled payout run: the first draw on the balance.
  def next_payout_run_at
    @next_payout_run_at ||= begin
      run_at = @now.beginning_of_day + PAYOUT_RUN_HOUR_UTC.hours
      run_at += 1.day if run_at <= @now
      run_at += 1.day until PAYOUT_RUN_WDAYS.include?(run_at.wday)
      run_at
    end
  end

  # The cycle's last run (Friday). The estimate covers every weekday cohort, so this is the point
  # by which the whole amount has been drawn.
  def cycle_last_run_at
    @cycle_last_run_at ||= begin
      run_at = next_payout_run_at
      run_at += 1.day until run_at.wday == PAYOUT_RUN_WDAYS.last
      run_at
    end
  end

  # Stripe's automatic sweeps to Gumroad's bank are what drain the balance. A payout debits it when
  # it is created, not when it settles, so the settled total alone does not explain a drop.
  def swept_to_bank_last_day_cents
    @swept_to_bank_last_day_cents ||= last_day_usd_payouts.sum { |payout| payout.status == "paid" ? payout.amount : 0 }
  end

  def sweeps_in_flight_last_day_cents
    @sweeps_in_flight_last_day_cents ||= last_day_usd_payouts.sum do |payout|
      UNSETTLED_PAYOUT_STATUSES.include?(payout.status) ? payout.amount : 0
    end
  end

  private
    def last_day_usd_payouts
      @last_day_usd_payouts ||= Stripe::Payout.list(
        created: { gte: (@now - 1.day).to_i },
        limit: 100
      ).auto_paging_each.select { |payout| payout.currency == Currency::USD }
    end

    def usd_cents(balances)
      balances.sum { |entry| entry["currency"] == Currency::USD ? entry["amount"] : 0 }
    end
end
