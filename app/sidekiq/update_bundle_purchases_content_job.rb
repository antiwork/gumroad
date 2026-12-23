# frozen_string_literal: true

class UpdateBundlePurchasesContentJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  def perform(bundle_id, include_pre_bundle_purchases = false)
    bundle = Link.is_bundle.find(bundle_id)

    content_updated_at = bundle.bundle_products.alive.maximum(:updated_at)
    return unless content_updated_at

    if include_pre_bundle_purchases
      bundle.pre_bundle_purchases.find_each { Purchase::ConvertToBundlePurchaseService.new(_1).perform }
    end

    bundle.updatable_bundle_purchases
      .where(created_at: ..content_updated_at)
      .find_in_batches do |batch|
      batch.each { Purchase::UpdateBundlePurchaseContentService.new(_1).perform }
    end
  end
end
