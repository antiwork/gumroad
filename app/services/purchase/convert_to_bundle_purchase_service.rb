# frozen_string_literal: true

# Turns a purchase made before its product became a bundle into a bundle purchase, so the bundled
# products can be added to it and follow its refunds and chargebacks. There is no way back.
class Purchase::ConvertToBundlePurchaseService
  def initialize(purchase)
    @purchase = purchase
  end

  def perform
    @purchase.with_lock do
      next if @purchase.is_bundle_purchase? || @purchase.is_access_revoked? || @purchase.stripe_refunded? || @purchase.chargedback_not_reversed?

      @purchase.is_bundle_purchase = true
      # An old purchase may not pass validations that were added after it was made.
      @purchase.save!(validate: false)
    end
  end
end
