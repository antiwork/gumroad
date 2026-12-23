# frozen_string_literal: true

# Turns a purchase made before its product became a bundle into a bundle purchase and adds the bundled
# products, which then follow its refunds and chargebacks. There is no way back.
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
      # In the same transaction, so a buyer who can't get the products isn't left converted without them.
      Purchase::UpdateBundlePurchaseContentService.new(@purchase).perform
    end
  end
end
