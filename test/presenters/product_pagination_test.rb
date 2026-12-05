# frozen_string_literal: true

require "test_helper"

# #sort_and_paginate_products, against real Elasticsearch.
#
# The method routes the sort key either to SQL or to Elasticsearch depending on
# Product::Sorting::ES_SORT_KEYS, and this test covers one of each ("name" is
# SQL, "display_price_cents" is Elasticsearch) — so the stubbed client, which
# returns an empty result set for every search, can't serve it.
class ProductPaginationTest < ActiveSupport::TestCase
  include ProductPagination
  include RealElasticsearchBridge

  setup do
    # Purchase is in the list even though nothing here queries it directly:
    # indexing a Link computes total_usd_cents (Product::Searchable
    # #build_search_property), which searches the purchases index. Without
    # Purchase namespaced, that read goes to an unnamespaced `purchases` index —
    # absent on CI (404 on index_model_records) and, locally, your actual
    # development index. This is the "pass every model whose index the test can
    # touch" rule in RealElasticsearchBridge.
    install_real_elasticsearch!([Link, Purchase])

    @seller = create_recommendable_user
    # Prices ascend p1 < p3 < p2 < p4 so the price ordering differs from the
    # name ordering; two of the four are memberships, which the dashboard sorts
    # in the same collection here.
    @product1 = create_product(user: @seller, name: "p1", price_cents: 100, display_product_reviews: true, taxonomy: create_taxonomy, purchase_disabled_at: Time.current)
    @product2 = create_product(user: @seller, name: "p2", price_cents: 300, display_product_reviews: false, taxonomy: create_taxonomy)
    @product3 = create_subscription_product(user: @seller, name: "p3", price_cents: 200, display_product_reviews: false, purchase_disabled_at: Time.current)
    @product4 = create_subscription_product(user: @seller, name: "p4", price_cents: 600, display_product_reviews: true)

    index_model_records(Link)
  end

  teardown { restore_fake_elasticsearch! }

  def page_of(key:, page:)
    sort_and_paginate_products(key:, direction: "asc", page:, collection: @seller.products, per_page: 2, user_id: @seller.id)
  end

  test "#sort_and_paginate_products paginates a SQL-sorted key" do
    pagination, products = page_of(key: "name", page: 1)
    assert_equal({ page: 1, pages: 2 }, pagination)
    assert_equal [@product1, @product2], products.to_a

    pagination, products = page_of(key: "name", page: 2)
    assert_equal({ page: 2, pages: 2 }, pagination)
    assert_equal [@product3, @product4], products.to_a
  end

  test "#sort_and_paginate_products paginates an Elasticsearch-sorted key" do
    # Compared by name rather than by record: the Elasticsearch branch returns
    # `response.records`, whose objects are loaded separately from the ones built
    # above.
    pagination, products = page_of(key: "display_price_cents", page: 1)
    assert_equal({ page: 1, pages: 2 }, pagination)
    assert_equal [@product1.name, @product3.name], products.map(&:name)

    pagination, products = page_of(key: "display_price_cents", page: 2)
    assert_equal({ page: 2, pages: 2 }, pagination)
    assert_equal [@product2.name, @product4.name], products.map(&:name)
  end
end
