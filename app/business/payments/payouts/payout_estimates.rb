# frozen_string_literal: true

module PayoutEstimates
  # Fast set-based estimate of the unpaid balance that will be transferred out
  # of Gumroad's Stripe platform balance for payouts up to a date. Gumroad-held
  # Stripe balances live on the platform merchant accounts (user_id IS NULL).
  #
  # Mirrors the payout cycle's per-user gates in SQL instead of the per-user
  # loop in estimate_held_amount_cents: only compliant users whose payouts are
  # not paused, who are paid out via Stripe (an alive bank account, rather
  # than PayPal which is funded from Gumroad's PayPal account), and whose
  # summed balance meets the global minimum payout amount. Per-user payout
  # thresholds above the global minimum and payments already made for the
  # same period are not modelled, so the estimate errs slightly on the high
  # side -- the safe direction for "is the balance high enough?".
  def self.estimate_gumroad_held_stripe_cents(date)
    estimate_gumroad_held_stripe_cents_per_user(date).values.sum
  end

  # The same per-user amounts split by the weekday each seller's own rail is paid on
  # (PayoutRailSchedule). The weekly jobs draw the balance one cohort at a time, so this is what
  # each run needs on its own rather than the whole cycle at once. Takes the per-user result so a
  # caller that already has it does not pay for the aggregate twice.
  def self.split_gumroad_held_stripe_cents_by_weekday(per_user_cents)
    return {} if per_user_cents.empty?

    # A seller's weekday comes from their active bank account, the lowest-id alive one. Sliced like
    # Payouts' own lookup: one IN list over the whole cohort can outgrow the range optimizer.
    bank_account_type_by_user = {}
    per_user_cents.keys.each_slice(Payouts::BANK_ACCOUNT_LOOKUP_BATCH_SIZE) do |user_ids|
      BankAccount.alive.where(user_id: user_ids).order(:id).pluck(:user_id, :type).each do |user_id, type|
        bank_account_type_by_user[user_id] ||= type
      end
    end

    per_user_cents.each_with_object(Hash.new(0)) do |(user_id, amount_cents), by_weekday|
      by_weekday[PayoutRailSchedule.weekday_for_bank_account_type(bank_account_type_by_user[user_id])] += amount_cents
    end
  end

  # Drops monthly and quarterly sellers whose cadence does not pay them in the cycle that ends on
  # `cycle_friday`. The weekly batch skips them the same way (User::PayoutSchedule#next_payout_cycle_date
  # only lands on the last Friday of the month or quarter), so counting them every week makes the
  # cycle look far larger than what the runs draw.
  def self.drop_sellers_not_due_by_cadence(per_user_cents, cycle_friday)
    return per_user_cents if per_user_cents.empty?

    not_due_user_ids = []
    per_user_cents.keys.each_slice(Payouts::BANK_ACCOUNT_LOOKUP_BATCH_SIZE) do |user_ids|
      User.where(id: user_ids)
          .where("json_data->>'$.payout_frequency' IN (?)", [User::PayoutSchedule::MONTHLY, User::PayoutSchedule::QUARTERLY])
          .pluck(:id, Arel.sql("json_data->>'$.payout_frequency'"))
          .each { |user_id, frequency| not_due_user_ids << user_id unless cadence_due_on?(frequency, cycle_friday) }
    end
    per_user_cents.except(*not_due_user_ids)
  end

  def self.cadence_due_on?(frequency, cycle_friday)
    period_end = case frequency
                 when User::PayoutSchedule::MONTHLY then cycle_friday.end_of_month
                 when User::PayoutSchedule::QUARTERLY then cycle_friday.end_of_quarter
                 else return true
    end
    cycle_friday == (period_end.friday? ? period_end : period_end.prev_occurring(:friday))
  end

  def self.estimate_gumroad_held_stripe_cents_per_user(date)
    merchant_account_ids = MerchantAccount.where(
      user_id: nil,
      charge_processor_id: StripeChargeProcessor.charge_processor_id
    ).ids

    Balance.unpaid
           .where(merchant_account_id: merchant_account_ids)
           .where("balances.date <= ?", date)
           .joins(:user)
           .merge(User.compliant)
           .where(User.not_payouts_paused_internally_condition)
           .where(User.not_payouts_paused_by_user_condition)
           .where(BankAccount.alive.where("bank_accounts.user_id = balances.user_id").arel.exists)
           .group(:user_id)
           .having("SUM(balances.amount_cents) >= ?", Payouts::MIN_AMOUNT_CENTS)
           .sum(:amount_cents)
  end

  def self.estimate_held_amount_cents(date, processor_type)
    payment_estimates = estimate_payments_for_balances_up_to_date_for_users(date, processor_type, User.holding_balance)
    holder_of_funds_amount_cents = Hash.new(0)
    payment_estimates.each do |payment_estimate|
      payment_estimate[:holder_of_funds_amount_cents].each do |holder_of_funds, amount_cents|
        holder_of_funds_amount_cents[holder_of_funds] += amount_cents
      end
    end

    holder_of_funds_amount_cents
  end

  def self.estimate_payments_for_balances_up_to_date_for_users(date, processor_type, users)
    payment_estimates = []
    users.each do |user|
      next unless Payouts.is_user_payable(user, date, processor_type:)

      balances = get_balances(date, processor_type, user)
      balance_cents = balances.sum(&:amount_cents)
      payment_estimates << {
        user:,
        amount_cents: balance_cents,
        holder_of_funds_amount_cents: balances.each_with_object(Hash.new(0)) do |balance, hash|
          hash[balance.merchant_account.holder_of_funds] += balance.amount_cents
        end
      }
    end
    payment_estimates
  end

  private_class_method
  def self.get_balances(date, processor_type, user)
    user.unpaid_balances_up_to_date(date).select do |balance|
      ::PayoutProcessorType.get(processor_type).is_balance_payable(balance)
    end
  end
end
