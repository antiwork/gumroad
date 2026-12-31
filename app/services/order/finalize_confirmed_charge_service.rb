# frozen_string_literal: true

# Idempotently finalizes a client-confirm order without re-confirming the PaymentIntent.
class Order::FinalizeConfirmedChargeService
  include Order::ResponseHelpers

  attr_reader :charge_intent, :offer_codes

  # `charge` scopes finalize to one seller group's intent (multi-seller orders hold several).
  # Without it (AJAX/return-page), use the order's single intent-bearing charge for all.
  def initialize(order:, charge: nil, charge_intent: nil, retry_offer_codes: nil)
    @order = order
    @charge = charge
    @charge_intent = charge_intent
    @responses = {}
    @offer_codes = []
    @retry_offer_code_candidates = Order::OfferCodeRecoveryService.sanitize_retry_candidates(retry_offer_codes)
  end

  def perform
    charge = @charge || order.charges.find { _1.stripe_payment_intent_id.present? }
    if charge.nil? || charge.stripe_payment_intent_id.blank?
      # Never return empty success after the browser confirmed a payment: the client maps empty line
      # items to resubmittable failures, risking a second charge. Report processing instead.
      Rails.logger.error("Finalize found no client-confirm charge for order #{order.id}")
      return mark_all_processing
    end

    @charge_intent ||= ChargeProcessor.get_charge_intent(charge.merchant_account, charge.stripe_payment_intent_id)

    failed_purchases = []
    # Id order keeps concurrent finalizers from deadlocking: each holds one purchase while fee
    # allocation updates its siblings.
    purchases_to_finalize = (@charge.present? ? charge.purchases : order.purchases).sort_by(&:id)
    add_ons, purchases = purchases_to_finalize.partition(&:dependent_free_add_on?)
    purchases.each do |purchase|
      result = Purchase::FinalizeConfirmedChargeService.new(purchase:, charge_intent:).perform
      failed_purchases << purchase if result.present? && result != :pending
      responses[cart_item_uid(purchase)] = response_for(purchase, result)
    end
    add_ons.each { |purchase| responses[cart_item_uid(purchase)] = free_add_on_response(purchase) }
    @offer_codes = Order::OfferCodeRecoveryService.merge_responses(
      Order::OfferCodeRecoveryService.new(order:, failed_purchases:).perform,
      Order::OfferCodeRecoveryService.revalidate_retry_candidates(
        order:,
        candidates: retry_offer_code_candidates
      )
    )
    order.send_charge_receipts
    responses
  end

  private
    attr_reader :order, :responses, :retry_offer_code_candidates

    # Key by cart-item uid rather than purchase id so the browser can map results back
    # even when two variants share the same permalink.
    def cart_item_uid(purchase)
      "#{purchase.link.unique_permalink} #{purchase.variant_attributes.first&.external_id}"
    end

    def mark_all_processing
      order.purchases.each do |purchase|
        responses[cart_item_uid(purchase)] = { success: true, processing: true, permalink: purchase.link.unique_permalink }
      end
      responses
    end

    def response_for(purchase, result)
      case result
      when :pending
        { success: true, processing: true, permalink: purchase.link.unique_permalink }
      when nil
        purchase.purchase_response
      else
        error_response(result, purchase:)
      end
    end
end
