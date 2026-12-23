# frozen_string_literal: true

class UpdateBundlePurchasesContentJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  SHIPPING_FIELDS = %i[full_name street_address city state zip_code country].freeze
  private_constant :SHIPPING_FIELDS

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
      reasons = {}
      recipient_ids_by_sender_id = {}
      bundle.pre_bundle_purchases.find_each do |purchase|
        Purchase::ConvertToBundlePurchaseService.new(purchase).perform
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.warn("Skipped pre-bundle purchase #{purchase.id} of bundle #{bundle.id}: #{e.message}")
        reasons[purchase.id] = skip_reason(purchase, e.record)
        recipient_ids_by_sender_id[purchase.id] = purchase.gift&.giftee_purchase_id if purchase.is_gift_sender_purchase?
      end
      # A gift is two purchases. When both are skipped, report it once, for its recipient.
      recipient_ids_by_sender_id.each { |sender_id, recipient_id| reasons.delete(sender_id) if reasons.key?(recipient_id) }
      Bundle::SkippedPurchases.new(bundle).replace(reasons.keys.group_by { reasons[_1] })
    end

    def skip_reason(purchase, record)
      return "shipping" if record.errors.attribute_names.intersect?(SHIPPING_FIELDS)
      return "other" if EmailFormatValidator.valid?(purchase.email)

      # The sale page lets a seller edit a guest's or gift recipient's email, but not an account holder's.
      purchase.purchaser_id.nil? || (purchase.is_gift_receiver_purchase? && purchase.giftee_email.present?) ? "email" : "account_email"
    end
end
