# frozen_string_literal: true

class RecommendedWishlistsService
  def self.fetch(limit:, current_seller:, curated_product_ids: [], taxonomy_id: nil)
    # `recommendable` is only a hint: rows deleted before the flag learned to read `deleted_at` still
    # carry `recommendable: true`, and a recommended card's page 404s on a deleted wishlist. Scope the
    # candidates to alive rows here rather than trusting the flag alone.
    scope = Wishlist.alive.where(recommendable: true).order(recent_follower_count: :desc)
    scope = scope.where.not(user_id: current_seller.id) if current_seller.present?

    return scope.limit(limit) if curated_product_ids.blank? && taxonomy_id.blank?

    matching_wishlists = Wishlist.from(scope.limit(10_000), :wishlists)
    # Join the alive products only: a soft-deleted `wishlist_products` row must not buy a wishlist a slot.
    matching_wishlists = matching_wishlists.joins(:alive_wishlist_products).where(wishlist_products: { product_id: curated_product_ids }) if curated_product_ids.present?
    matching_wishlists = matching_wishlists.joins(alive_wishlist_products: :product).where(links: { taxonomy_id: }) if taxonomy_id.present?
    # The order of the subquery does not survive the join plus `DISTINCT` (MySQL is free to reorder), so
    # order the matches here instead of trusting the inner ORDER BY.
    matching_wishlists = matching_wishlists.distinct.order(recent_follower_count: :desc).limit(limit).to_a

    missing_count = limit - matching_wishlists.count
    if taxonomy_id.blank? && missing_count > 0 && missing_count < limit
      matching_wishlists += scope.where.not(id: matching_wishlists.pluck(:id)).limit(missing_count)
    end

    ids = matching_wishlists.pluck(:id)
    Wishlist.where(id: ids).order(Arel.sql("FIELD(id, #{ids.map { ActiveRecord::Base.connection.quote(_1) }.join(',')})"))
  end
end
