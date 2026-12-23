# frozen_string_literal: true

# The earlier buyers a bundle update couldn't reach, so the bundle's Content tab can say who, why and what to do.
class Bundle::SkippedPurchases
  # The page has advice for each of these, in this order.
  REASONS = %w[shipping email account_email other].freeze
  EXPIRY = 30.days
  MAX_LISTED_PER_REASON = 5
  # The page checks every tracked buyer on each load. Any beyond this only add to the count.
  MAX_TRACKED_PER_REASON = 1_000

  def initialize(bundle)
    @bundle = bundle
  end

  def replace(purchase_ids_by_reason)
    return $redis.del(key) if purchase_ids_by_reason.empty?

    tracked = purchase_ids_by_reason.transform_values { |ids| { count: ids.size, ids: ids.first(MAX_TRACKED_PER_REASON) } }
    $redis.set(key, tracked.to_json, ex: EXPIRY.to_i)
  end

  # A buyer who has since been updated, refunded or revoked no longer counts.
  def props(pundit_user:)
    stored = $redis.get(key)
    return if stored.nil?

    tracked = JSON.parse(stored)
    eligible_ids = @bundle.pre_bundle_purchases.where(id: tracked.values.flat_map { _1["ids"] }).ids.to_set
    groups = REASONS.filter_map do |reason|
      count, ids = tracked[reason]&.values_at("count", "ids")
      next if count.nil?

      eligible = ids.select { eligible_ids.include?(_1) }
      count -= ids.size - eligible.size
      { reason:, count:, ids: eligible.first(MAX_LISTED_PER_REASON) } if count.positive?
    end
    return if groups.empty?

    count = groups.sum { _1[:count] }
    # Collaborators can edit the bundle but not see its customers.
    return { count:, groups: [] } unless pundit_user&.seller == @bundle.user && Pundit.policy!(pundit_user, :audience).index?

    purchases = Purchase.where(id: groups.flat_map { _1[:ids] }).includes(:gift_received, :purchaser).index_by(&:id)
    { count:, groups: groups.map { |group| group.except(:ids).merge(buyers: purchases.values_at(*group[:ids]).map { buyer_props(_1) }) } }
  end

  private
    def buyer_props(purchase)
      # Keep a hidden gift recipient's email private, as giftee_name_or_email does.
      label = purchase.is_gift_receiver_purchase? && purchase.gift&.is_recipient_hidden? ? purchase.giftee_name_or_email : purchase.email
      label = label.presence || "No email address"
      label += " (gift sender)" if purchase.is_gift_sender_purchase?
      { id: purchase.external_id, label: }
    end

    def key
      RedisKey.bundle_skipped_purchases(@bundle.id)
    end
end
