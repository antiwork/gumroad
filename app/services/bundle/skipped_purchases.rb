# frozen_string_literal: true

# The earlier buyers a bundle update couldn't reach, so the bundle's Content tab can say who and why.
class Bundle::SkippedPurchases
  EXPIRY = 30.days
  MAX_LISTED = 5
  # The page checks every tracked buyer on each load. Any beyond this only add to the count.
  MAX_TRACKED = 1_000

  def initialize(bundle)
    @bundle = bundle
  end

  def replace(reasons_by_purchase_id)
    return $redis.del(key) if reasons_by_purchase_id.empty?

    $redis.set(key, { count: reasons_by_purchase_id.size, reasons: reasons_by_purchase_id.first(MAX_TRACKED) }.to_json, ex: EXPIRY.to_i)
  end

  # A buyer who has since been updated, refunded or revoked no longer counts.
  def props(pundit_user:)
    stored = $redis.get(key)
    return if stored.nil?

    count, reasons = JSON.parse(stored).values_at("count", "reasons")
    eligible_ids = @bundle.pre_bundle_purchases.where(id: reasons.map(&:first)).ids.to_set
    count -= reasons.size - eligible_ids.size
    return unless count.positive?

    # Collaborators can edit the bundle but not see its customers.
    return { count:, buyers: [] } unless pundit_user&.seller == @bundle.user && Pundit.policy!(pundit_user, :audience).index?

    listed = reasons.select { |id, _| eligible_ids.include?(id) }.first(MAX_LISTED)
    purchases = Purchase.where(id: listed.map(&:first)).includes(:gift_received, :purchaser).index_by(&:id)
    {
      count:,
      buyers: listed.map do |id, reason|
        purchase = purchases.fetch(id)
        { id: purchase.external_id, label: purchase.is_gift_receiver_purchase? ? purchase.giftee_name_or_email : purchase.email, reason: }
      end,
    }
  end

  private
    def key
      RedisKey.bundle_skipped_purchases(@bundle.id)
    end
end
