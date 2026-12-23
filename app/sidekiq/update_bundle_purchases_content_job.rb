# frozen_string_literal: true

class UpdateBundlePurchasesContentJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  def perform(bundle_id, include_pre_bundle_purchases = false)
    bundle = Link.is_bundle.find(bundle_id)

    content_updated_at = bundle.bundle_products.alive.maximum(:updated_at)
    return unless content_updated_at

    convert_pre_bundle_purchases(bundle) if include_pre_bundle_purchases

    first_error = nil
    bundle.updatable_bundle_purchases
      .where(created_at: ..content_updated_at)
      .find_each do |purchase|
      Purchase::UpdateBundlePurchaseContentService.new(purchase).perform
    rescue ActiveRecord::RecordInvalid => e
      first_error ||= e
    end
    # The bundle no longer counts as outdated, so only a retry can reach a buyer who failed.
    raise first_error if first_error
  end

  private
    # A bundled product can need details an old purchase doesn't have, such as a shipping address. Skip
    # that buyer so the others still get access. They stay eligible, so the seller can try again.
    def convert_pre_bundle_purchases(bundle)
      bundle.pre_bundle_purchases.find_each do |purchase|
        Purchase::ConvertToBundlePurchaseService.new(purchase).perform
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.warn("Skipped pre-bundle purchase #{purchase.id} of bundle #{bundle.id}: #{e.message}")
      end
    end
end
