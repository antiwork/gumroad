# frozen_string_literal: true

# The mobile app list needs eight fields per row and nothing else. Building the full dashboard
# row through DashboardProductsPagePresenter#product_props and then keeping seven of its keys
# made every page of 20 pay 20 discarded Elasticsearch revenue aggregations, four unused policy
# checks and two long_url builds. This builds only what the JSON carries.
class Api::Mobile::ProductsPresenter
  def initialize(products, pundit_user:)
    @products = products
    @pundit_user = pundit_user
  end

  def props
    products.map { product_props(_1) }
  end

  private
    attr_reader :products, :pundit_user

    def product_props(product)
      policy = Pundit.policy!(pundit_user, product)
      {
        id: product.unique_permalink,
        name: product.name,
        permalink: product.unique_permalink,
        price_formatted: product.price_formatted_including_rental_verbose,
        status: product.publication_status,
        # `Thumbnail#as_json` returns symbol keys, so digging with "url" here silently
        # returned nil for every product.
        thumbnail_url: product.thumbnail&.alive&.as_json&.dig(:url),
        can_edit: policy.edit?,
        can_destroy: policy.destroy?,
      }
    end
end
