# frozen_string_literal: true

require "spec_helper"

describe "GET /api/v2 endpoints with non-scalar query params", type: :request do
  let(:seller) { create(:user) }
  let(:oauth_application) { create(:oauth_application, owner: create(:user)) }
  let(:product) { create(:product, user: seller) }

  before { host! "test.gumroad.com" }

  def token(scopes)
    create("doorkeeper/access_token", application: oauth_application, resource_owner_id: seller.id, scopes:).token
  end

  def expect_invalid_page_key
    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to eq({ "status" => 400, "error" => "Invalid page_key." })
  end

  shared_examples "rejects a non-scalar page_key" do
    it "answers 400 for a nested page_key" do
      get path, params: { access_token: token(scopes), page_key: { a: "b" } }

      expect_invalid_page_key
    end

    it "answers 400 for a repeated page_key" do
      get path, params: { access_token: token(scopes), page_key: ["1700000000000000-1"] }

      expect_invalid_page_key
    end
  end

  describe "GET /api/v2/emails" do
    let(:path) { "/api/v2/emails" }
    let(:scopes) { "edit_emails" }

    it_behaves_like "rejects a non-scalar page_key"
  end

  describe "GET /api/v2/payouts" do
    let(:path) { "/api/v2/payouts" }
    let(:scopes) { "view_payouts" }

    it_behaves_like "rejects a non-scalar page_key"

    %w[before after].each do |key|
      it "answers 400 for a repeated #{key}" do
        get path, params: { access_token: token(scopes), key => ["2026-01-01"] }

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body).to eq({
                                             "status" => 400,
                                             "error" => "Invalid date format provided in field '#{key}'. Dates must be in the format YYYY-MM-DD."
                                           })
      end

      it "answers 400 for a nested #{key}" do
        get path, params: { access_token: token(scopes), key => { a: "2026-01-01" } }

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body).to eq({
                                             "status" => 400,
                                             "error" => "Invalid date format provided in field '#{key}'. Dates must be in the format YYYY-MM-DD."
                                           })
      end
    end
  end

  describe "GET /api/v2/products/:id/subscribers" do
    let!(:subscription) { create(:subscription, link: create(:subscription_product, user: seller)) }
    let(:path) { "/api/v2/products/#{subscription.link.external_id}/subscribers" }
    let(:scopes) { "view_sales" }

    it_behaves_like "rejects a non-scalar page_key"

    it "answers 400 for a repeated email" do
      get path, params: { access_token: token(scopes), email: ["buyer@example.com"] }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ "status" => 400, "error" => "Invalid email." })
    end

    it "answers 400 for a nested email" do
      get path, params: { access_token: token(scopes), email: { a: "buyer@example.com" } }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ "status" => 400, "error" => "Invalid email." })
    end

    it "still filters by a string email" do
      get path, params: { access_token: token(scopes), email: "  buyer@example.com  " }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["subscribers"]).to eq([])
    end
  end

  describe "GET /api/v2/products" do
    let(:path) { "/api/v2/products" }
    let(:scopes) { "view_public" }

    it_behaves_like "rejects a non-scalar page_key"
  end

  describe "GET /api/v2/products/:id/reviews" do
    let(:path) { "/api/v2/products/#{product.external_id}/reviews" }
    let(:scopes) { "view_public" }

    it_behaves_like "rejects a non-scalar page_key"
  end

  describe "GET /api/v2/utm_links" do
    let(:path) { "/api/v2/utm_links" }
    let(:scopes) { "view_public" }

    it_behaves_like "rejects a non-scalar page_key"
  end
end

describe "POST /api/v2/licenses/verify with non-scalar body params", type: :request do
  let(:product) { create(:product, is_licensed: true) }
  let!(:license) { create(:license, link: product) }

  before { host! "test.gumroad.com" }

  def post_json(body)
    post "/api/v2/licenses/verify", params: body.to_json, headers: { "CONTENT_TYPE" => "application/json" }
  end

  it "answers 400 when license_key is an empty object" do
    post_json({ product_id: product.external_id, license_key: {} })

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to eq({
                                         "success" => false,
                                         "message" => "The 'license_key' parameter must be a string."
                                       })
  end

  it "answers 400 when product_id is an empty object" do
    post_json({ product_id: {}, license_key: license.serial })

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to eq({
                                         "success" => false,
                                         "message" => "The 'product_id' parameter must be a string."
                                       })
  end

  it "answers 400 when license_key is an empty array" do
    post_json({ product_id: product.external_id, license_key: [] })

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to eq({
                                         "success" => false,
                                         "message" => "The 'license_key' parameter must be a string."
                                       })
  end

  it "still verifies a string license_key and product_id" do
    post_json({ product_id: product.external_id, license_key: license.serial })

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["success"]).to be(true)
  end
end

describe "POST/PUT /api/v2/products with a non-scalar price", type: :request do
  let(:seller) { create(:user) }
  let(:oauth_application) { create(:oauth_application, owner: create(:user)) }
  let(:token) { create("doorkeeper/access_token", application: oauth_application, resource_owner_id: seller.id, scopes: "edit_products").token }
  let(:product) { create(:product, user: seller) }

  before { host! "test.gumroad.com" }

  it "rejects a nested price on create" do
    post "/api/v2/products", params: { access_token: token, name: "Probe", price: { amount: 12, currency: "USD" } }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["success"]).to be(false)
    expect(response.parsed_body["message"]).to eq("price must be a number.")
    expect(seller.links.count).to eq(0)
  end

  it "rejects a repeated price on create" do
    post "/api/v2/products", params: { access_token: token, name: "Probe", price: ["100"] }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["success"]).to be(false)
    expect(response.parsed_body["message"]).to eq("price must be a number.")
    expect(seller.links.count).to eq(0)
  end

  it "rejects a nested price on update" do
    put "/api/v2/products/#{product.external_id}", params: { access_token: token, price: { a: 1 } }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["success"]).to be(false)
    expect(response.parsed_body["message"]).to eq("price must be a number.")
    expect(product.reload.price_cents).to eq(100)
  end

  it "rejects a repeated price on update" do
    put "/api/v2/products/#{product.external_id}", params: { access_token: token, price: ["100"] }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["success"]).to be(false)
    expect(response.parsed_body["message"]).to eq("price must be a number.")
    expect(product.reload.price_cents).to eq(100)
  end

  it "still accepts a scalar price on create and update" do
    post "/api/v2/products", params: { access_token: token, name: "Scalar", price: 1200 }
    expect(response.parsed_body["success"]).to be(true)
    expect(seller.links.last.price_cents).to eq(1200)

    put "/api/v2/products/#{product.external_id}", params: { access_token: token, price: "1500" }
    expect(response.parsed_body["success"]).to be(true)
    expect(product.reload.price_cents).to eq(1500)
  end
end
