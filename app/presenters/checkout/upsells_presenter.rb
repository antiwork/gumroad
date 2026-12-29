# frozen_string_literal: true

class Checkout::UpsellsPresenter
  include CheckoutDashboardHelper

  attr_reader :pundit_user, :upsells, :pagination

  def initialize(pundit_user:, upsells:, pagination:)
    @pundit_user = pundit_user
    @upsells = upsells
    @pagination = pagination
  end

  def upsells_props
    {
      pages:,
      upsells: upsells.map(&:as_json),
      pagination:,
      products: product_props
    }
  end

  private
    def product_props
      seller = pundit_user.seller
      products = seller.products.visible_and_not_archived.to_a +
        seller.products_to_cross_sell_as_affiliate.includes(:user).to_a
      commission_percentages = commission_percentages_for(products, seller:)
      product_ids_with_multiple_versions = Variant.alive
        .joins(:variant_category)
        .merge(VariantCategory.alive)
        .where(variant_categories: { link_id: products.map(&:id) })
        .group("variant_categories.link_id")
        .having("COUNT(base_variants.id) > 1")
        .pluck("variant_categories.link_id")
        .to_set

      products.map do |product|
        {
          id: product.external_id,
          name: product.name,
          has_multiple_versions: product_ids_with_multiple_versions.include?(product.id),
          native_type: product.native_type,
          **(product.user_id == seller.id ? {} : { affiliate_offer: { seller_name: product.user.display_name, commission_percentage: commission_percentages[product.id] } }),
        }
      end
    end

    # The rule of `DirectAffiliate#basis_points`, read for every product at once.
    def commission_percentages_for(products, seller:)
      affiliated_products = products.reject { _1.user_id == seller.id }
      return {} if affiliated_products.empty?

      ProductAffiliate.eager_load(:affiliate).merge(seller.direct_affiliate_accounts.alive).where(product: affiliated_products).to_h do |assignment|
        product_rate = assignment.affiliate_percentage unless assignment.affiliate.apply_to_all_products?
        [assignment.link_id, product_rate || assignment.affiliate.affiliate_percentage]
      end
    end
end
