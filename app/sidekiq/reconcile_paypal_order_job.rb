# frozen_string_literal: true

class ReconcilePaypalOrderJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default, lock: :until_executed

  RETRY_DELAYS = [30.seconds, 2.minutes, 15.minutes, 1.hour].freeze

  def perform(charge_id, attempt = 0)
    charge = Charge.find(charge_id)
    return unless charge.buyer_approved_paypal_order?

    purchases = charge.purchases.payment_settling
    purchases.each(&:sync_status_with_charge_processor)
    return unless purchases.exists?

    delay = RETRY_DELAYS[attempt]
    if delay
      self.class.perform_in(delay, charge_id, attempt + 1)
    elsif purchases.where(stripe_transaction_id: nil).exists?
      ErrorNotifier.notify("PayPal order still has no visible capture", charge_id:, paypal_order_id: charge.paypal_order_id)
    end
  end
end
