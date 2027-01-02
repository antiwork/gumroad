# frozen_string_literal: true

# The cancellation discount a seller set on a membership, worked out for one member who is about to cancel.
#
# It's offered only when taking it changes one thing: the member renews at the regular price today, and at a lower
# price from the next payment on. So a member who already gets a discount, whose payment is late, or whose plan is
# about to change doesn't see it. Each member can take it once.
#
# Subscription::AcceptCancellationOfferService applies it.
class Subscription::CancellationOffer
  FEATURE = :cancellation_discount_offers

  attr_reader :subscription

  def initialize(subscription)
    @subscription = subscription
  end

  def available?
    return false unless Feature.active?(FEATURE, subscription.seller)
    return false if offer_code.nil?

    renews_normally? && pays_regular_price? && lowers_price? && !taken_before?
  end

  def offer_code
    return @_offer_code if defined?(@_offer_code)

    @_offer_code = subscription.link.cancellation_discount_offer_code
  end

  # A renewal can move the first discounted payment without changing the plan or either price.
  def plan_revision(renewal_at: subscription.end_time_of_subscription)
    Digest::SHA256.hexdigest([subscription.original_purchase.id, subscription.recurrence, quantity, subscription.link.price_currency_type, regular_price_cents, renewal_at.to_i].to_json)
  end

  # How many payments get the lower price. Nil when it has no end.
  def payments
    offer_code.duration_in_billing_cycles
  end

  # What one payment costs with the offer. Rounded for each seat, like every other discount.
  def price_cents
    @_price_cents ||= [unit_price_cents - offer_code.amount_off(unit_price_cents), 0].max * quantity
  end

  # What one payment costs without it: what the member's own price was, which can be lower than the tier's price today.
  def regular_price_cents
    @_regular_price_cents ||= subscription.renewal_pre_discount_total_cents
  end

  private
    def quantity
      subscription.original_purchase.quantity
    end

    def unit_price_cents
      regular_price_cents / quantity
    end

    def renews_normally?
      subscription.alive?(include_pending_cancellation: false) &&
        !subscription.has_fixed_length? &&
        !subscription.in_free_trial? &&
        !subscription.overdue_for_charge? &&
        !subscription.has_a_charge_in_progress? &&
        (subscription.is_test_subscription? || subscription.credit_card_to_charge.present?) &&
        subscription.subscription_plan_changes.alive.not_applied.none?
    end

    def pays_regular_price?
      subscription.auto_renewal_offer_code.nil? && subscription.next_charge_price_cents == regular_price_cents
    end

    # A free payment isn't charged, so nothing would count it. That's why a free offer has to be one without an end.
    def lowers_price?
      return false unless price_cents < regular_price_cents
      return payments.nil? if price_cents.zero?

      (payments.nil? || payments.positive?) && price_cents >= subscription.link.currency["min_price"]
    end

    def taken_before?
      subscription.purchases.is_original_subscription_purchase.joins(:offer_code).merge(OfferCode.is_cancellation_discount).exists?
    end
end
