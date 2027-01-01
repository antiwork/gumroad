# frozen_string_literal: true

require "spec_helper"

# A read-only token is the one a seller gets from "Generate access token" with Read only selected.
# These examples send that token to the API: the scope list alone does not prove a write is refused.
describe "API v2 with a read-only access token", type: :request do
  let(:seller) { create(:user) }
  let(:application) { create(:oauth_application, owner: seller) }
  let(:read_only_token) { application.get_or_generate_access_token(read_only: true).token }
  let(:full_access_token) { application.get_or_generate_access_token.token }
  let!(:product) { create(:product, user: seller, name: "Original name") }
  let!(:offer_code) { create(:offer_code, user: seller, products: [product], code: "original") }

  before { host! "test.gumroad.com" }

  def expect_refused
    expect(response).to have_http_status(:forbidden)
  end

  it "reads products, sales and the profile" do
    create(:purchase, link: product, seller:)

    get "/api/v2/products", params: { access_token: read_only_token }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["products"].map { _1["id"] }).to eq([product.external_id])

    get "/api/v2/sales", params: { access_token: read_only_token }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["sales"].size).to eq(1)

    get "/api/v2/user", params: { access_token: read_only_token }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("user", "email")).to eq(seller.email)
  end

  it "refuses to create, update, disable or delete a product" do
    expect do
      post "/api/v2/products", params: { access_token: read_only_token, name: "New product", price: 100 }
      expect_refused
    end.not_to change { seller.links.count }

    put "/api/v2/products/#{product.external_id}", params: { access_token: read_only_token, name: "Changed name" }
    expect_refused

    put "/api/v2/products/#{product.external_id}/disable", params: { access_token: read_only_token }
    expect_refused

    delete "/api/v2/products/#{product.external_id}", params: { access_token: read_only_token }
    expect_refused

    product.reload
    expect(product.name).to eq("Original name")
    expect(product.purchase_disabled_at).to be_nil
    expect(product.deleted_at).to be_nil
  end

  it "refuses to create, update or delete an offer code" do
    offer_codes_path = "/api/v2/products/#{product.external_id}/offer_codes"

    expect do
      post offer_codes_path, params: { access_token: read_only_token, name: "new", amount_off: 50, offer_type: "percent" }
      expect_refused
    end.not_to change { OfferCode.count }

    put "#{offer_codes_path}/#{offer_code.external_id}", params: { access_token: read_only_token, max_purchase_count: 1 }
    expect_refused

    delete "#{offer_codes_path}/#{offer_code.external_id}", params: { access_token: read_only_token }
    expect_refused

    offer_code.reload
    expect(offer_code.max_purchase_count).to be_nil
    expect(offer_code.deleted_at).to be_nil
  end

  it "refuses to refund a sale, resend its receipt or mark it as shipped" do
    purchase = create(:purchase, link: product, seller:)

    put "/api/v2/sales/#{purchase.external_id}/refund", params: { access_token: read_only_token }
    expect_refused

    post "/api/v2/sales/#{purchase.external_id}/resend_receipt", params: { access_token: read_only_token }
    expect_refused

    put "/api/v2/sales/#{purchase.external_id}/mark_as_shipped", params: { access_token: read_only_token }
    expect_refused

    expect(purchase.reload.stripe_refunded).to be_falsey
    expect(purchase.refunds).to be_empty
  end

  it "refuses to change the profile" do
    put "/api/v2/user", params: { access_token: read_only_token, name: "Changed name" }

    expect_refused
    expect(seller.reload.name).not_to eq("Changed name")
  end

  it "lets a full access token make the same change" do
    delete "/api/v2/products/#{product.external_id}/offer_codes/#{offer_code.external_id}", params: { access_token: full_access_token }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["success"]).to eq(true)
    expect(offer_code.reload.deleted_at).to be_present
  end

  # Every route of the API that is not a GET, so that a new write endpoint guarded by a read scope
  # fails here. Add a route to this list only when a read-only token is meant to reach it.
  describe "every write route" do
    allowed = {
      # No token: a license key is the credential.
      "api/v2/licenses#verify" => "takes a license key, not a token",
      # The Read only text on the token page says so: view_sales manages the token's own webhooks.
      "api/v2/resource_subscriptions#create" => "webhooks for sales the token can already read",
      "api/v2/resource_subscriptions#destroy" => "webhooks for sales the token can already read",
      "api/v2/resource_subscriptions#test_event" => "webhooks for sales the token can already read",
      # A read: it emails the seller a CSV of their own sales and changes nothing.
      "api/v2/sales#export" => "sends the seller their own sales",
      # A read: it returns a URL and saves nothing.
      "api/v2/checkout_links#create" => "builds a link from the seller's products",
    }

    write_routes = Rails.application.routes.routes.filter_map do |route|
      controller = route.defaults[:controller].to_s
      path = route.path.spec.to_s.delete_suffix("(.:format)")
      next unless controller.start_with?("api/v2/") && path.start_with?("/api/v2/")

      verbs = route.verb.to_s.split("|") - ["GET"]
      next if verbs.empty?

      [verbs.first, path, "#{controller}##{route.defaults[:action]}"]
    end.uniq

    it "finds the write routes of the API" do
      expect(write_routes.size).to be > 50
      expect(write_routes.map(&:last)).to include("api/v2/links#create", "api/v2/sales#refund", "api/v2/emails#create")
      expect(write_routes.map(&:last)).to include(*allowed.keys)
    end

    write_routes.each do |verb, path, endpoint|
      next if allowed.key?(endpoint)

      it "refuses #{verb} #{path} (#{endpoint})" do
        public_send(verb.downcase, path.gsub(/:\w+/, "missing"), params: { access_token: read_only_token })

        expect_refused
      end
    end
  end
end
