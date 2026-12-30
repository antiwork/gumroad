# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:named_user) }
  let(:product) { create(:membership_product, user: seller, duration_in_months: 6) }

  before { sign_in seller }

  it "saves the seller's membership length settings" do
    tier = product.default_tier

    post :update, params: {
      id: product.unique_permalink,
      name: product.name,
      description: "A description",
      price_currency_type: "usd",
      duration_in_months: 6,
      membership_length_choice_enabled: true,
      membership_renews_by_default: true,
      covers: [],
      files: [],
      has_same_rich_content_for_all_variants: false,
      rich_content: [],
      variants: [{ id: tier.external_id, name: tier.name, description: "", max_purchase_count: nil, rich_content: [] }],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      rich_content_provenance_version: 2,
    }, as: :json

    expect(response).to be_successful
    expect(product.reload).to have_attributes(
      duration_in_months: 6, membership_length_choice_enabled: true, membership_renews_by_default: true
    )
  end

  it "gives the settings to the editor only while the feature is on" do
    edit_props = -> { ProductPresenter.new(product: product.reload, pundit_user: SellerContext.new(user: seller, seller:)).edit_props }

    expect(edit_props.call).not_to have_key(:membership_length_choice_available)
    expect(edit_props.call[:product]).not_to have_key(:membership_length_choice_enabled)

    Feature.activate_user(:membership_length_choice, seller)

    expect(edit_props.call).to include(membership_length_choice_available: true)
    expect(edit_props.call[:product]).to include(membership_length_choice_enabled: false, membership_renews_by_default: false)
  end
end
