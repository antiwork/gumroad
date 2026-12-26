# frozen_string_literal: true

require "spec_helper"

describe "Links to a seller's former username", type: :request do
  let(:seller) { create(:user, username: "oldname") }
  let!(:product) { create(:product, user: seller, custom_permalink: "book") }

  before { seller.update!(username: "newname") }

  def store_url(username, path = "")
    "#{PROTOCOL}://#{Subdomain.from_username(username)}#{path}"
  end

  describe "on the former subdomain" do
    before { host! Subdomain.from_username("oldname") }

    %w[
      /
      /l/book
      /l/book/summer25
      /l/book.json
      /l/book?variant=Large%20size&affiliate_id=123&utm_content=a%7Cb
      /p/launch-day
      /subscribe
      /about
      /affiliates
      /r/abc123
      /a/deep/path.unknown?x[]=1
    ].each do |path|
      it "redirects #{path} to the same place on the new one" do
        get path

        expect(response).to have_http_status(:moved_permanently)
        expect(response.location).to eq(store_url("newname", path))
      end
    end

    it "ends on the product page" do
      get "/l/book"
      host! Subdomain.from_username("newname")
      get URI(response.location).path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(product.name)
    end

    it "redirects in one hop after several changes" do
      seller.update!(username: "newername")

      get "/l/book"

      expect(response.location).to eq(store_url("newername", "/l/book"))
    end

    it "serves the store again once the seller takes the name back" do
      get "/l/book"
      # A stored redirect would loop here.
      expect(response.headers["Cache-Control"]).to eq("no-cache")

      seller.update!(username: "oldname")
      get "/l/book"

      expect(response).to have_http_status(:ok)
    end

    it "redirects a name with an underscore" do
      seller.update_columns(username: "old_style")
      seller.update!(username: "newername")
      host! Subdomain.from_username("old_style")

      get "/l/book"

      expect(response.location).to eq(store_url("newername", "/l/book"))
    end

    it "answers HEAD with the redirect" do
      head "/l/book"

      expect(response).to redirect_to(store_url("newname", "/l/book"))
    end

    it "does not replay a POST" do
      post "/follow"

      expect(response).to have_http_status(:not_found)
    end

    it "404s while the seller is suspended" do
      seller.update_columns(user_risk_state: "suspended_for_fraud")

      get "/l/book"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "on the root domain" do
    before { host! DOMAIN }

    {
      "/oldname?a=1" => "/?a=1",
      "/oldname/p/launch-day" => "/p/launch-day",
      "/oldname/follow" => "",
      "/oldname/affiliates" => "/affiliates",
    }.each do |path, destination|
      it "redirects #{path} to the new subdomain" do
        create(:audience_installment, seller:, slug: "launch-day", published_at: 1.day.ago)

        get path

        expect(response).to redirect_to(store_url("newname", destination))
      end
    end

    it "serves the public profile JSON" do
      get "/oldname.json"

      expect(response.parsed_body["username"]).to eq("newname")
    end
  end

  it "leaves a name nobody used as a 404" do
    host! Subdomain.from_username("nobody")

    get "/l/book"

    expect(response).to have_http_status(:not_found)
  end
end
