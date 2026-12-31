# frozen_string_literal: true

module User::AffiliatedProducts
  extend ActiveSupport::Concern

  def directly_affiliated_products(alive: true)
    scope = Link.with_direct_affiliates
    scope = scope.merge(DirectAffiliate.alive).alive if alive

    scope.for_affiliate_user(id)
  end

  # Other sellers' products this seller may offer in a cross-sell.
  def products_to_cross_sell_as_affiliate
    return Link.none unless Feature.active?(:affiliate_cross_sells, self)

    products = Link.visible_and_not_archived.where(id: directly_affiliated_products.select(:id)).where.not(user_id: id)
    restricted = products.add_on_only.preload(:user).select(&:sold_only_as_add_on?)
    products.where.not(id: restricted.map(&:id))
  end
end
