# frozen_string_literal: true

class ReconcilePaypalOrderJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default, lock: :until_executed

  RETRY_DELAYS = [30.seconds, 2.minutes, 15.minutes, 1.hour].freeze
  ORDER_GONE_STATUS = "order_not_found"

  def perform(charge_id, attempt = 0)
    charge = Charge.find(charge_id)
    return unless charge.buyer_approved_paypal_order?

    # Not `payment_settling`: a row whose "pending" write never landed has a nil stripe_status and
    # would be invisible to this job for ever.
    purchases = charge.purchases.in_progress
    return unless purchases.exists?

    order = read_order(charge, purchases)
    return if order == :gone

    capture_again(charge, order) if order
    purchases.each(&:sync_status_with_charge_processor)
    return unless purchases.exists?

    delay = RETRY_DELAYS[attempt]
    if delay
      self.class.perform_in(delay, charge_id, attempt + 1)
    elsif purchases.where(stripe_transaction_id: nil).exists?
      ErrorNotifier.notify("PayPal order still has no visible capture", charge_id:, paypal_order_id: charge.paypal_order_id)
    end
  end

  private
    # Returns the order, nil when PayPal could not be read (the purchases stay in_progress), or
    # :gone. The purchases fail only when PayPal says the order does not exist (RESOURCE_NOT_FOUND)
    # and no capture was ever recorded for them; any other fetch error is not a verdict.
    def read_order(charge, purchases)
      PaypalChargeProcessor.fetch_order(order_id: charge.paypal_order_id)
    rescue ChargeProcessorOrderNotFoundError => e
      if charge.processor_transaction_id.blank?
        purchases.each { |purchase| fail_uncaptured(purchase) }
      else
        ErrorNotifier.notify(e) { |report| report.add_metadata(:charge, { id: charge.id }) }
      end
      :gone
    rescue ChargeProcessorError, *INTERNET_EXCEPTIONS
      nil
    end

    # PayPal rejects a second capture of an order (ORDER_ALREADY_CAPTURED), so this cannot charge twice.
    def capture_again(charge, order)
      return unless order["status"] == "APPROVED"
      return if order.dig("purchase_units", 0, "payments", "captures", 0).present?

      expected = PaypalChargeProcessor.paypal_order_info_from_charge(charge)
      PaypalChargeProcessor.new.capture_order(order_id: charge.paypal_order_id, expected_purchase_unit_info: expected)
    rescue ChargeProcessorOrderAlreadyCapturedError, ChargeProcessorUnavailableError, *INTERNET_EXCEPTIONS
      # Already captured: the sync reads the existing capture. Unavailable: the next attempt retries.
      nil
    rescue ChargeProcessorError => e
      ErrorNotifier.notify(e) { |report| report.add_metadata(:charge, { id: charge.id }) }
    end

    def fail_uncaptured(purchase)
      purchase.with_lock do
        next unless purchase.in_progress? && purchase.stripe_transaction_id.blank?

        purchase.stripe_status = ORDER_GONE_STATUS
        purchase.mark_failed!
      end
    end
end
