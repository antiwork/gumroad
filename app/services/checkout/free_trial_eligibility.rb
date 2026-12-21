# frozen_string_literal: true

# Checkout must quote a restart at its immediate charge, even when the product offers a trial
# to new members. Only a membership the purchase path would restart takes the trial away: it
# uses the same restartable-subscription lookup, so a buyer whose earlier membership ended or
# was cancelled by an admin keeps the trial exactly as before.
class Checkout::FreeTrialEligibility
  def self.available?(product:, buyer:, email:, force_new_subscription: false)
    return false unless product.free_trial_enabled?
    return true if buyer.present? && force_new_subscription
    return true if buyer.blank? && email.blank?

    restartable = buyer.present? ?
      Subscription.restartable_for_product_and_buyer(product:, buyer:) :
      Subscription.restartable_for_product_and_email(product:, email:)
    restartable.nil?
  end
end
