# frozen_string_literal: true

class SendPaymentReminderWorker
  include Sidekiq::Job
  sidekiq_options retry: 1, queue: :default

  def perform
    User.payment_reminder_risk_state.announcement_notification_enabled
        .where(payment_address: [nil, ""]).holding_balance_more_than(1000)
        .find_each do |user|
      next if user.active_bank_account.present? || user.stripe_connect_account.present? || user.has_paypal_account_connected?
      next if user.form_email.blank?
      # Below their own minimum, adding a payment account would not get them paid yet.
      next if user.unpaid_balance_cents < user.minimum_payout_amount_cents

      ContactingCreatorMailer.remind(user.id).deliver_later(queue: "low")
    end
  end
end
