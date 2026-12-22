# frozen_string_literal: true

require "spec_helper"

describe "GET /api/v2/sales filters", type: :request do
  let(:seller) { create(:user) }
  let(:application) { create(:oauth_application, owner: seller) }
  let(:token) { create("doorkeeper/access_token", application:, resource_owner_id: seller.id, scopes: "view_sales") }

  before { host! "test.gumroad.com" }

  %i[email name license_key before after product_id order_id page_key].each do |key|
    it "rejects empty collections for #{key} instead of returning all sales" do
      [[], {}].each do |value|
        get "/api/v2/sales", params: { access_token: token.token, key => value }, as: :json

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body.fetch("error")).to include("Invalid")
      end
    end
  end
end
