# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  before { sign_in seller }

  describe "POST publish" do
    it "answers with the Discover gates the publish changed" do
      # A listing that comes off sale first, the state a seller republishes from.
      product.unpublish!
      expect(product.alive?).to be(false)
      expect(product.recommendable_reasons).to include(alive: false)

      post :publish, params: { id: product.unique_permalink }

      # `alive` is one of the gates, and publishing flips it. The editor renders the Share tab's
      # checklist from these, so leaving them out of the response kept a just-published listing
      # saying "This product is deleted" until a reload.
      expect(response.parsed_body["is_listed_on_discover"]).to be(false)
      expect(response.parsed_body["discover_reasons"]).to include("alive" => true, "sale_made" => false)
    end
  end

  describe "POST unpublish" do
    it "answers with the gates the unpublish changed" do
      product.publish!
      expect(product.reload.alive?).to be(true)

      post :unpublish, params: { id: product.unique_permalink }

      expect(response.parsed_body["discover_reasons"]).to include("alive" => false)
    end
  end
end
