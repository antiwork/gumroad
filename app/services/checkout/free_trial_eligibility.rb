# frozen_string_literal: true

# Checkout must quote a restart at its immediate charge, even when the product offers a trial
# to new members. Only a membership the purchase path would restart takes the trial away: it
# uses the same restartable-subscription lookup, so a buyer whose earlier membership ended or
# was cancelled by an admin keeps the trial exactly as before.
class Checkout::FreeTrialEligibility
  # The purchase decision. A guest's email counts here: the purchase path restarts by it.
  def self.available?(product:, buyer:, email:, force_new_subscription: false)
    return false unless product.free_trial_enabled?
    return true if buyer.present? && force_new_subscription

    restartable_subscription(product:, buyer:, email:).nil?
  end

  Upgrade = Data.define(:credit_cents, :previous_price_cents)

  # A typed email alone must not reveal a previous membership.
  def self.quote(product:, buyer:, email:, force_new_subscription: false, manage_cookie_verifier: nil, selection: nil)
    return :paid unless product.free_trial_enabled?
    return :trial if buyer.present? && force_new_subscription
    return :trial if buyer.blank? && manage_cookie_verifier.nil?

    subscription = restartable_subscription(product:, buyer:, email:)
    return :trial unless subscription
    if buyer.blank?
      proof = manage_cookie_verifier.call(subscription)
      return :trial unless proof
      return :paid if proof == :trial_refused
    end

    return :paid if subscription.overdue_for_charge?
    return :covered if subscription.in_free_trial? || selection.nil?

    # Match UpdaterService's plan comparison. Downgrades take effect at renewal.
    purchase = subscription.original_purchase
    quantity = selection[:quantity] || 1
    price = selection[:price] * quantity
    return :covered if price < purchase.displayed_price_cents

    tier = purchase.variant_attributes.first || product.default_tier
    same_plan = tier&.external_id == selection[:option_id] && subscription.recurrence == selection[:recurrence] &&
                purchase.quantity == quantity && (!tier&.customizable_price? || price == purchase.displayed_price_cents)
    return :covered if same_plan

    Upgrade.new(credit_cents: subscription.prorated_discount_price_cents, previous_price_cents: purchase.displayed_price_cents)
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

  def self.restartable_subscription(product:, buyer:, email:)
    return Subscription.restartable_for_product_and_buyer(product:, buyer:) if buyer.present?
    return nil if email.blank?

    Subscription.restartable_for_product_and_email(product:, email:)
  end
  private_class_method :restartable_subscription
end
