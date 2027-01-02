# frozen_string_literal: true

# Gives a member the lower price of their seller's cancellation discount. Nothing is charged now: the next payment is
# the first one at that price.
class Subscription::AcceptCancellationOfferService
  attr_reader :subscription, :price_cents, :payments, :plan_revision

  # `price_cents` and `payments` are what the member was shown: the lower price, and how many payments get it.
  def initialize(subscription:, price_cents:, payments:, plan_revision:)
    @subscription = subscription
    @price_cents = price_cents
    @payments = payments
    @plan_revision = plan_revision
  end

  def perform
    lock = SuoSemaphore.subscription_update(subscription.id)
    token = lock.lock
    busy = "Your membership is still updating. Please try again shortly."
    return { success: false, error_message: busy } unless token

    old_plan, old_price, new_plan = subscription.with_lock do
      # The worker takes its renewal lock before it reads this row. Check it while we hold the row.
      raise Subscription::UpdateFailed, busy if SuoSemaphore.recurring_charge(subscription.id).locked?

      offer = Subscription::CancellationOffer.new(subscription)
      raise Subscription::UpdateFailed, "This offer is no longer available." unless offer.available?
      unless offer.price_cents == price_cents && offer.payments == payments && offer.plan_revision == plan_revision
        raise Subscription::UpdateFailed, "This offer just changed. Check it and try again."
      end

      [subscription.original_purchase, offer.regular_price_cents, apply!(offer)]
    end
    notify_seller_apps(old_plan, new_plan, old_price:)
    { success: true }
  rescue ActiveRecord::RecordInvalid, Subscription::UpdateFailed => e
    Rails.logger.info("AcceptCancellationOffer: subscription #{subscription.external_id}: #{e.message}")
    # Rails writes the message of a failed validation for us, not for the member.
    { success: false, error_message: e.is_a?(Subscription::UpdateFailed) ? e.message : "We couldn't save this. Please try again." }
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

    # Apps that follow a member's price hear about it the way they hear about a plan change. The old price is what the
    # next payment was going to be: the old plan still has the price of a discount that has ended.
    def notify_seller_apps(old_plan, new_plan, old_price:)
      subscription.send_updated_notifification_webhook(
        plan_change_type: "downgrade",
        effective_as_of: subscription.end_time_of_last_paid_period,
        old_recurrence: subscription.recurrence,
        new_recurrence: subscription.recurrence,
        old_tier: old_plan.tier || subscription.link.default_tier,
        new_tier: new_plan.tier || subscription.link.default_tier,
        old_price:,
        new_price: new_plan.displayed_price_cents,
        old_quantity: old_plan.quantity,
        new_quantity: new_plan.quantity,
      )
    end
end
