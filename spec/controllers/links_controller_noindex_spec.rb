# frozen_string_literal: true

require "spec_helper"

# A product the seller keeps out of search answers with the noindex header, the same way an
# unpublished one does, and drops out of its month's product sitemap (gp#5407).
describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  before { @request.host = URI.parse(seller.subdomain_with_protocol).host }

  describe "GET show" do
    it "does not send the noindex header for an indexable product" do
      get :show, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(response.headers["X-Robots-Tag"]).to be_nil
    end

    it "sends the noindex header, and still serves the page, when the seller keeps the product out of search" do
      product.update!(exclude_from_search: true)

      get :show, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(response.headers["X-Robots-Tag"]).to eq("noindex")
    end
  end

  describe "the editor save" do
    it "stores the switch" do
      sign_in seller

      post :update, params: {
        id: product.unique_permalink,
        name: product.name,
        exclude_from_search: true,
        price_cents: product.price_cents,
        price_currency_type: product.price_currency_type,
        confirmed_removed_variant_ids: [],
        confirmed_removed_rich_content_ids: [],
        preserved_rich_content_ids: [],
        rich_content: [],
        variants: [],
        covers: [],
        files: [],
      }, as: :json

      expect(response).to be_successful
      expect(product.reload.exclude_from_search?).to be(true)
    end
  end
end
