# frozen_string_literal: true

class Purchase::UpdateBundlePurchaseContentService
  def initialize(purchase)
    @purchase = purchase
  end

  def perform
    added_products = @purchase.with_lock do
      next if @purchase.is_access_revoked? || @purchase.stripe_refunded? || @purchase.chargedback_not_reversed?

      add_missing_products
    end

    return if added_products.blank?

    ActiveRecord.after_all_transactions_commit { CustomerLowPriorityMailer.bundle_content_updated(@purchase.id).deliver_later }
  end

  private
    def add_missing_products
      existing_product_ids = @purchase.product_purchases.pluck(:link_id)

      @purchase.link
        .bundle_products_for_earlier_buyers
        .where.not(product_id: existing_product_ids)
        .map do |bundle_product|
        Purchase::CreateBundleProductPurchaseService.new(@purchase, bundle_product).perform
      end
    end
end
