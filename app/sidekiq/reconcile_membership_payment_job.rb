# frozen_string_literal: true

class ReconcileMembershipPaymentJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(purchase_id)
    purchase = Purchase.find(purchase_id)
    return unless purchase.in_progress? && purchase.membership_card_action
    return if purchase.pending_processor_settlement?

    intent = ChargeProcessor.get_charge_intent(purchase.merchant_account, purchase.processor_payment_intent_id)
    # The lost response means the browser never got a way to approve this payment.
    if intent&.requires_action?
      purchase.with_lock { purchase.cancel_charge_intent! if purchase.in_progress? && !purchase.pending_processor_settlement? }
      return
    end
    return unless intent&.succeeded?

    result = Purchase::ConfirmService.new(purchase:, params: {}).perform
    raise ChargeProcessorUnavailableError, result if result == Purchase::ConfirmService::PAYMENT_PENDING_MESSAGE
  end
end
