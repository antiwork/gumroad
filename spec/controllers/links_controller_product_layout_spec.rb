# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller, name: "Before") }

  before { sign_in seller }

  def save_layout(layout)
    post :update, as: :json, params: {
      id: product.unique_permalink,
      name: "After",
      description: "A description",
      price_currency_type: "usd",
      price_cents: product.price_cents,
      expected_price_currency_type: "usd",
      customizable_price: false,
      covers: [],
      files: [],
      has_same_rich_content_for_all_variants: false,
      rich_content: [],
      variants: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      rich_content_provenance_version: 1,
      product_layout: layout,
    }
  end

  context "when the seller has product layouts" do
    before { Feature.activate_user(:product_layouts, seller) }

    it "saves the layout for that product alone" do
      other_product = create(:product, user: seller)

      save_layout("side")

      expect(response).to be_successful
      expect(product.reload.product_layout).to eq("side")
      expect(other_product.reload.product_layout).to eq("classic")
    end

    it "refuses a layout that does not exist" do
      save_layout("masonry")

      expect(response).not_to be_successful
      expect(product.reload).to have_attributes(name: "Before", product_layout: "classic")
    end
  end

  context "when the seller does not have product layouts" do
    it "ignores the layout and saves the rest" do
      save_layout("side")

      expect(response).to be_successful
      expect(product.reload).to have_attributes(name: "After", product_layout: "classic")
    end
  end
end
