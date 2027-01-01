# frozen_string_literal: true

# Gives a member the lower price of their seller's cancellation discount. Nothing is charged now: the next payment is
# the first one at that price.
class Subscription::AcceptCancellationOfferService
  attr_reader :subscription, :price_cents

  # `price_cents` is the price the member was shown.
  def initialize(subscription:, price_cents:)
    @subscription = subscription
    @price_cents = price_cents
  end

  def perform
    lock = SuoSemaphore.subscription_update(subscription.id)
    token = lock.lock
    return { success: false, error_message: "Your membership is still updating. Please try again shortly." } unless token

    old_plan, new_plan = subscription.with_lock do
      offer = Subscription::CancellationOffer.new(subscription)
      raise Subscription::UpdateFailed, "This offer is no longer available." unless offer.available?
      raise Subscription::UpdateFailed, "This offer just changed. Check the new price and try again." unless offer.price_cents == price_cents

      [subscription.original_purchase, apply!(offer)]
    end
    notify_seller_apps(old_plan, new_plan)
    { success: true }
  rescue ActiveRecord::RecordInvalid, Subscription::UpdateFailed => e
    Rails.logger.info("AcceptCancellationOffer: subscription #{subscription.external_id}: #{e.message}")
    { success: false, error_message: e.message }
  ensure
    lock.unlock(token) if token
  end

  private
    def apply!(offer)
      subscription.update_current_plan!(
        new_variants: subscription.original_purchase.variant_attributes,
        new_price: subscription.price,
        perceived_price_cents: offer.price_cents,
        offer_code: offer.offer_code,
        is_applying_plan_change: true,
        skip_preparing_for_charge: true,
      )
    end

    # Apps that follow a member's price hear about it the way they hear about a plan change.
    def notify_seller_apps(old_plan, new_plan)
      subscription.send_updated_notifification_webhook(
        plan_change_type: "downgrade",
        effective_as_of: subscription.end_time_of_last_paid_period,
        old_recurrence: subscription.recurrence,
        new_recurrence: subscription.recurrence,
        old_tier: old_plan.tier || subscription.link.default_tier,
        new_tier: new_plan.tier || subscription.link.default_tier,
        old_price: old_plan.displayed_price_cents,
        new_price: new_plan.displayed_price_cents,
        old_quantity: old_plan.quantity,
        new_quantity: new_plan.quantity,
      )
    end
end
