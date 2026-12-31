# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorized_oauth_v1_api_method"

describe Api::V2::CheckoutLinksController do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  def token(scopes) = create("doorkeeper/access_token", application: create(:oauth_application, owner: create(:user)), resource_owner_id: seller.id, scopes:).token

  describe "POST 'create'" do
    before do
      @action = :create
      @params = { products: [product.external_id] }
    end

    it_behaves_like "authorized oauth v1 api method"

    it "returns a checkout link to a token that can only read" do
      create(:offer_code, code: "SPRING", products: [product])

      post @action, as: :json, params: {
        access_token: token("view_public"),
        products: [{ product_id: product.external_id, quantity: 2 }],
        codes: ["spring"],
        clear_cart: true,
        url_params: { email: "buyer@example.com" },
      }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(
        "success" => true,
        "url" => "#{UrlService.domain_with_protocol}/checkout?product=#{product.unique_permalink}&quantity=2&code=SPRING&clear_cart=true&email=buyer%40example.com"
      )
    end

    it "reads form parameters" do
      post @action, params: { access_token: token("view_public"), products: { "0" => { product_id: product.external_id, quantity: "2" } }, clear_cart: "false" }

      expect(response.parsed_body["url"]).to end_with("/checkout?product=#{product.unique_permalink}&quantity=2")
    end

    it "says why it cannot build a link" do
      post @action, as: :json, params: { access_token: token("view_public") }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("success" => false, "message" => "products is required.")
    end

    it "refuses a token that cannot read products" do
      post @action, as: :json, params: @params.merge(access_token: token("edit_emails"))

      expect(response).to have_http_status(:forbidden)
      expect(response.body.strip).to be_empty
    end
  end
end
