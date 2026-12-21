# frozen_string_literal: true

# Checkout must quote a restart at its immediate charge, even when the product offers a trial
# to new members. The purchase path uses the same lapsed-subscription lookup.
class Checkout::FreeTrialEligibility
  def self.available?(product:, buyer:, email:, force_new_subscription: false)
    return false unless product.free_trial_enabled?
    return true if buyer.present? && force_new_subscription

    Subscription.latest_lapsed_for_product_and_identity(product:, buyer:, email:).nil?
  end
end
