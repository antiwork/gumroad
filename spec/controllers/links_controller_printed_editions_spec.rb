# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:bundle) { create(:product, user: seller, is_bundle: true, native_type: "bundle") }
  let(:other) { create(:product, user: seller) }
  let(:paperback) { create(:variant, variant_category: create(:variant_category, link: product), name: "Paperback", is_printed_edition: true) }
  let(:hardcover) { create(:variant, variant_category: create(:variant_category, link: other), name: "Hardcover", is_printed_edition: true) }

  before do
    sign_in seller
    Feature.activate_user(:printed_editions, seller)
    [product, other].each { _1.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 500, multiple_items_rate_cents: 200) }
    create(:bundle_product, bundle:, product:, variant: paperback)
    create(:bundle_product, bundle:, product: other, variant: hardcover)
    expect(bundle.reload.shippable_country_codes).to eq(["US"])
  end

  [true, false].each do |published|
    it "keeps a live bundle shippable when the book is #{published ? "published" : "unpublished"}" do
      product.unpublish! unless published
      post :update, as: :json, params: {
        id: product.unique_permalink, name: product.name, description: "A description",
        price_currency_type: "usd", price_cents: product.price_cents, expected_price_currency_type: "usd",
        customizable_price: false, covers: [], files: [], has_same_rich_content_for_all_variants: false,
        rich_content: [], variants: [{ id: paperback.external_id, name: "Paperback", is_printed_edition: true }],
        shipping_destinations: [{ country_code: "CA", one_item_rate_cents: 500, multiple_items_rate_cents: 200 }],
        confirmed_removed_variant_ids: [], confirmed_removed_rich_content_ids: [], preserved_rich_content_ids: [],
        rich_content_provenance_version: 1,
      }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_message"]).to include("every printed edition")
      expect(bundle.shippable_country_codes).to eq(["US"])
    end
  end
end
