# frozen_string_literal: true

require "spec_helper"

# Regression coverage for gumroad-private#5223.
#
# The editor re-sends the product's current default_offer_code_id on every save, so a default that
# lapsed while the tab was open was re-validated on the way in and failed the whole save, including
# the save that would have dropped it.
describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller, price_cents: 1000) }

  before { sign_in seller }

  def editor_save_params(overrides = {})
    {
      id: product.unique_permalink,
      name: product.name,
      description: "A description",
      price_currency_type: "usd",
      price_cents: product.price_cents,
      covers: [],
      files: [],
      has_same_rich_content_for_all_variants: false,
      rich_content: [],
      variants: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      rich_content_provenance_version: 1,
    }.merge(overrides)
  end

  context "when the saved default discount has lapsed" do
    let!(:lapsed_offer_code) do
      create(:offer_code, user: seller, products: [product], valid_at: 2.days.ago, expires_at: 1.day.ago)
    end

    before do
      # Link#default_offer_code_must_be_valid refuses assigning a lapsed code; the shape under
      # test is one the seller already had when the code's expiry passed.
      product.update_column(:default_offer_code_id, lapsed_offer_code.id)
    end

    it "saves the product when the form re-sends the unchanged lapsed default" do
      post :update, params: editor_save_params(name: "Renamed", default_offer_code_id: lapsed_offer_code.external_id), as: :json

      expect(response).to be_successful
      expect(product.reload.name).to eq("Renamed")
    end

    it "still refuses the lapsed code when the seller selects it" do
      product.update_column(:default_offer_code_id, nil)

      post :update, params: editor_save_params(default_offer_code_id: lapsed_offer_code.external_id), as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_message"]).to eq("Offer code cannot be expired")
      expect(product.reload.default_offer_code_id).to be_nil
    end
  end

  context "when the saved default discount was soft-deleted" do
    it "saves the product without re-validating it" do
      offer_code = create(:offer_code, user: seller, products: [product])
      product.update!(default_offer_code_id: offer_code.id)
      # A shape only legacy rows reach: the delete guard refuses while a visible product
      # still defaults to the code.
      offer_code.update_column(:deleted_at, Time.current)

      post :update, params: editor_save_params(name: "Renamed", default_offer_code_id: offer_code.external_id), as: :json

      expect(response).to be_successful
      expect(product.reload.name).to eq("Renamed")
    end
  end
end
