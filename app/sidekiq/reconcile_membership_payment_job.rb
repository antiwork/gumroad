# frozen_string_literal: true

class ReconcileMembershipPaymentJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(purchase_id)
    purchase = Purchase.find(purchase_id)
    return unless purchase.in_progress? && purchase.membership_card_action
    return if purchase.pending_processor_settlement?

    intent = ChargeProcessor.get_charge_intent(purchase.merchant_account, purchase.processor_payment_intent_id)
    unless intent&.succeeded?
      # The browser never got a way to approve this intent. Cancel it before allowing another payment.
      purchase.with_lock do
        next unless purchase.in_progress? && !purchase.pending_processor_settlement?
        if intent&.canceled?
          Purchase::MarkFailedService.new(purchase).perform
        elsif intent&.requires_action? || intent&.requires_payment_method?
          purchase.cancel_charge_intent!
        end
      end
      return
    end

    result = Purchase::ConfirmService.new(purchase:, params: {}).perform
    raise ChargeProcessorUnavailableError, result if result == Purchase::ConfirmService::PAYMENT_PENDING_MESSAGE
  end
end
