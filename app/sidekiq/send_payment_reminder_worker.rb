# frozen_string_literal: true

class SendPaymentReminderWorker
  include Sidekiq::Job
  include RecurringLockTtl

  KIND = LifecycleEmailDelivery::PAYMENT_REMINDER

  # The long workers are not restarted by deploys. On the regular workers each deploy killed the run
  # partway, and Sidekiq started it again from the first seller.
  sidekiq_options retry: 1, queue: :long, lock: :until_executed
  recurring_lock_ttl max_attempt: 2.hours

  def perform
    User.payment_reminder_risk_state.announcement_notification_enabled
        .where(payment_address: [nil, ""]).holding_balance_more_than(1000)
        .find_each do |user|
      next if user.active_bank_account.present? || user.stripe_connect_account.present? || user.has_paypal_account_connected?
      next if user.form_email.blank?
      # Below their own minimum, adding a payment account would not get them paid yet.
      next if user.unpaid_balance_cents < user.minimum_payout_amount_cents

      # Sidekiq runs a killed job again under the same id, which the lock lets through. This record is
      # what keeps the rerun from mailing the same seller twice.
      next if LifecycleEmailDelivery.sent_this_month?(user_id: user.id, kind: KIND)
      next unless LifecycleEmailDelivery.record!(user_id: user.id, kind: KIND)

      ContactingCreatorMailer.remind(user.id).deliver_later(queue: "low")
    end
  end
end
