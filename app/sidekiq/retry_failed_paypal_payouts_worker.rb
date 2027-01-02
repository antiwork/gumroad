# frozen_string_literal: true

class RetryFailedPaypalPayoutsWorker
  include Sidekiq::Job
  sidekiq_options retry: 0, queue: :critical, lock: :until_executed
  include RecurringLockTtl
  recurring_lock_ttl max_attempt: 2.hours

  def perform
    # `retrying` was dead until this branch made it live, so this worker has been largely inert:
    # the payout-cycle gate rejected the very sellers it selects. Reviving a money path needs the
    # same lever the Stripe requeue has — a flag, not a deploy.
    return if Feature.active?(:disable_transient_payout_failure_requeue)

    payout_period_end_date = User::PayoutSchedule.manual_payout_end_date
    failed_payments_users = User.joins(:payments)
                                .where({
                                         payments: {
                                           state: "failed",
                                           processor: PayoutProcessorType::PAYPAL,
                                           payout_period_end_date:
                                         }
                                       })
                                .where("payments.failure_reason IS NULL OR payments.failure_reason IN (?)",
                                       [Payment::FailureReason::PROCESSOR_UNAVAILABLE, Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT,
                                        Payment::FailureReason::PAYPAL_BATCH_DENIED])
                                .uniq
    return if failed_payments_users.empty?

    Rails.logger.info("RETRY FAILED PAYOUTS PAYPAL: #{payout_period_end_date} (Started)")

    Payouts.create_payments_for_balances_up_to_date_for_users(payout_period_end_date, PayoutProcessorType::PAYPAL, failed_payments_users, perform_async: true, retrying: true)

    Rails.logger.info("RETRY FAILED PAYOUTS PAYPAL: #{payout_period_end_date} (Finished)")
  end
end
