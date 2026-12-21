# frozen_string_literal: true

require "spec_helper"

describe Api::V2::UsersController, "PUT 'update_profile_product_order'" do
  let(:seller) { create(:named_seller) }
  let(:app) { create(:oauth_application, owner: create(:user)) }
  let(:token) { create("doorkeeper/access_token", application: app, resource_owner_id: seller.id, scopes: "edit_profile") }
  let(:first_product) { create(:product, user: seller) }
  let(:second_product) { create(:product, user: seller) }
  let(:section) do
    create(:seller_profile_products_section, seller:, shown_products: [first_product.id, second_product.id], default_product_sort: ProductSortKey::NEWEST, add_new_products: false)
  end

  def reorder(section_id: section.external_id, access_token: token.token, **params)
    put :update_profile_product_order, params: {
      id: section_id,
      access_token:,
      product_order_version: SellerProfileProductsSection.products_version([first_product.id, second_product.id]),
      product_ids: [second_product.external_id, first_product.external_id],
    }.merge(params)
  end

  it "requires an exact edit_profile token" do
    account_token = create("doorkeeper/access_token", application: app, resource_owner_id: seller.id, scopes: "account")

    reorder(access_token: account_token.token)

    expect(response).to have_http_status(:forbidden)
    expect(section.reload.shown_products).to eq([first_product.id, second_product.id])
  end

  it "reorders the saved section and switches its display sort to page layout" do
    reorder

    expect(response).to be_successful
    expect(section.reload.shown_products).to eq([second_product.id, first_product.id])
    expect(section.default_product_sort).to eq(ProductSortKey::PAGE_LAYOUT)
    expect(response.parsed_body["product_order_version"]).to eq(SellerProfileProductsSection.products_version([second_product.id, first_product.id]))
  end

  it "refuses a stale editor order after another write" do
    section.update!(shown_products: [first_product.id, second_product.id, create(:product, user: seller).id])

    reorder

    expect(response).to have_http_status(:conflict)
    expect(section.reload.shown_products.length).to eq(3)
  end

  it "refuses missing products, duplicates, and products outside this section" do
    [[], [first_product.external_id, first_product.external_id], [first_product.external_id, create(:product, user: seller).external_id]].each do |ids|
      reorder(product_ids: ids)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    expect(section.reload.shown_products).to eq([first_product.id, second_product.id])
  end

  it "cannot reorder another seller's section or a product page section" do
    other_section = create(:seller_profile_products_section, seller: create(:user))
    product_section = create(:seller_profile_products_section, seller:, product: first_product)

    [other_section.external_id, product_section.external_id].each do |section_id|
      reorder(section_id:)
      expect(response).to have_http_status(:not_found)
    end
  end
end
