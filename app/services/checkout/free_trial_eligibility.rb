# frozen_string_literal: true

# A restart uses the current membership period. A new subscription must pass the
# same check for earlier trials that Purchase uses before it saves a trial.
class Checkout::FreeTrialEligibility
  # The purchase decision. A guest's email counts here: the purchase path restarts by it.
  def self.available?(product:, buyer:, email:, force_new_subscription: false)
    return false unless product.free_trial_enabled?
    unless buyer.present? && force_new_subscription
      return false if restartable_subscription(product:, buyer:, email:)
    end

    new_trial_available?(product:, buyer:, email:)
  end

  def self.paid_previous_subscriptions?(previous_purchases)
    ids = previous_purchases.distinct.pluck(:subscription_id).compact
    return true if ids.empty?

    paid = Purchase.successful.not_fully_refunded.not_chargedback_or_chargedback_reversed.where(subscription_id: ids)
    Subscription.where(id: ids).where.not(id: paid.select(:subscription_id)).none?
  end

  Upgrade = Data.define(:credit_cents, :previous_price_cents)

  # A typed email alone must not reveal a previous membership.
  def self.quote(product:, buyer:, email:, force_new_subscription: false, manage_cookie_verifier: nil, selection: nil)
    return :paid unless product.free_trial_enabled?
    return :trial if buyer.blank? && manage_cookie_verifier.nil?

    subscription = restartable_subscription(product:, buyer:, email:) unless buyer.present? && force_new_subscription
    return new_trial_available?(product:, buyer:, email:) ? :trial : :paid unless subscription

    return :trial if buyer.blank? && !manage_cookie_verifier.call(subscription)

    overdue = subscription.overdue_for_charge?
    return overdue ? :paid : :covered unless selection

    # Match UpdaterService's plan comparison. Downgrades take effect at renewal.
    purchase = subscription.original_purchase
    quantity = selection[:quantity] || 1
    price = selection[:price] * quantity

    tier = purchase.variant_attributes.first || product.default_tier
    same_terms = tier&.external_id == selection[:option_id] && subscription.recurrence == selection[:recurrence] && purchase.quantity == quantity
    # A discount can bring a new custom price back to the member's current price.
    custom_price = subscription.restart_custom_price_cents if same_terms && tier&.customizable_price? && !overdue && !subscription.in_free_trial?
    previous_price = custom_price || purchase.displayed_price_cents
    same_plan = same_terms && (!tier&.customizable_price? || price == previous_price)
    yield subscription, overdue, same_plan, custom_price if block_given?
    return :fixed_plan_change if subscription.has_fixed_length? && !same_plan
    return :paid if overdue
    return :covered if subscription.in_free_trial? || same_plan
    return :downgrade if price < previous_price

    Upgrade.new(credit_cents: subscription.prorated_discount_price_cents, previous_price_cents: previous_price)
  end

  def self.quote_available?(**args)
    quote(**args) == :trial
  end

  # A guest whose email matches a restartable membership but who has not proved it is theirs.
  # Checkout showed them the trial, so the purchase must stop rather than restart and charge.
  def self.unverified_guest_restart?(product:, buyer:, email:, manage_cookie_verifier: nil)
    return false if buyer.present? || !product.free_trial_enabled?

    restartable_subscription(product:, buyer: nil, email:).present? &&
      !verified_guest_subscription?(product:, email:, manage_cookie_verifier:)
  end

  def self.verified_guest_subscription?(product:, email:, manage_cookie_verifier:)
    return false if manage_cookie_verifier.nil?

    subscription = restartable_subscription(product:, buyer: nil, email:)
    subscription.present? && manage_cookie_verifier.call(subscription)
  end
  private_class_method :verified_guest_subscription?

  def self.new_trial_available?(product:, buyer:, email:)
    # A different email can belong to someone else. Only validate its history at purchase.
    return true if buyer&.email.blank? || (email.present? && !buyer.email.casecmp?(email.strip))

    paid_previous_subscriptions?(product.sales.all_success_states.where(email: buyer.email))
  end
  private_class_method :new_trial_available?

  def self.restartable_subscription(product:, buyer:, email:)
    return Subscription.restartable_for_product_and_buyer(product:, buyer:) if buyer.present?
    return nil if email.blank?

    Subscription.restartable_for_product_and_email(product:, email:)
  end
  private_class_method :restartable_subscription
end
