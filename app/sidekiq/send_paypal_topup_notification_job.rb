# frozen_string_literal: true

class SendPaypalTopupNotificationJob
  include Sidekiq::Job
  include CurrencyHelper
  sidekiq_options retry: 1, queue: :default, lock: :until_executed, on_conflict: :log

  # Two static-arg daily entries, so each digest is constant. The attempt is one PayPal balance
  # check plus the upcoming-payout total.
  include RecurringLockTtl
  recurring_lock_ttl max_attempt: 30.minutes

  def perform(notify_only_if_topup_needed = false)
    return unless Rails.env.production?

    balance_check = begin
      PaypalBalanceCheckService.new
    rescue StandardError
      $redis.set(RedisKey.paypal_topup_needed, true)
      raise
    end

    $redis.set(RedisKey.paypal_topup_needed, balance_check.topup_needed?)

    return if notify_only_if_topup_needed && !balance_check.topup_needed?

    payout_on = balance_check.payout_date.strftime("%A, %B %-d")
    notification_msg = "PayPal balance needs to be #{formatted_dollar_amount(balance_check.payout_amount_cents)} by #{payout_on} to payout all creators.\n"\
                       "Current PayPal balance is #{formatted_dollar_amount(balance_check.current_balance_cents)}.\n"

    notification_msg += "Top-up amount in transit is #{formatted_dollar_amount(balance_check.topup_in_transit_cents)}.\n" if balance_check.topup_in_transit_cents > 0

    notification_msg += if balance_check.topup_needed? && balance_check.topup_in_transit_cents > 0 && balance_check.topup_amount_cents > 0
      "At least #{formatted_dollar_amount(balance_check.topup_amount_cents)} is still unfunded even if the uncleared top-up clears. Check PayPal Activity before adding money."
    elsif balance_check.topup_needed? && balance_check.topup_in_transit_cents > 0
      "An uncleared top-up may not be available for Friday's payout. Check PayPal Activity before adding money."
    elsif balance_check.topup_needed?
      "A top-up of #{formatted_dollar_amount(balance_check.topup_amount_cents)} is needed."
    else
      "No more top-up required."
    end

    InternalNotificationWorker.perform_async("payments",
                                             "PayPal Top-up",
                                             notification_msg,
                                             balance_check.topup_needed? ? "red" : "green")
  end
end
