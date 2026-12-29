# frozen_string_literal: true

# Decides whether a one-time purchase in the client-confirm checkout can save its card to the
# buyer's account. The presenter (which shows the checkbox) and prepare (which honors it) both
# ask here, so the box is never shown for a card that will not be saved.
module Checkout::ClientConfirmSaveCard
  FEATURE_NAME = :client_confirm_save_card
  PAYMENT_METHOD_TYPE = "card"
  # Scoped to card. A top-level setup_future_usage would make Stripe drop the local payment
  # methods that cannot be reused (iDEAL, Pix, UPI...) from the intent.
  PAYMENT_METHOD_OPTIONS = { card: { setup_future_usage: "off_session" } }.freeze

  module_function

  def available_for?(seller)
    return false if seller.blank? || !Feature.active?(FEATURE_NAME, seller)

    # A direct charge keeps the card on the seller's own Stripe account, where no other
    # seller's checkout can charge it.
    merchant_account = seller.merchant_account(StripeChargeProcessor.charge_processor_id)
    merchant_account.blank? || !StripeIntentChargeRouting.direct_charge_account?(merchant_account)
  end

  # The intent itself records that the buyer asked to save the card, so every finalizer (the
  # browser, the return page, the webhook and the sync job) reads the same answer.
  def requested_on?(payment_intent)
    payment_intent[:payment_method_options]&.[](:card)&.[](:setup_future_usage) == "off_session"
  end
end
