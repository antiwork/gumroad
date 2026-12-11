# frozen_string_literal: true

require "spec_helper"

describe SecureCookiesOnHttps do
  let(:set_cookie) { "_gumroad_guid=abc; domain=gumroad.com; path=/; httponly\nXSRF-TOKEN=t; path=/; secure; HttpOnly" }
  let(:app) { ->(_env) { [200, { "Set-Cookie" => set_cookie }, ["ok"]] } }
  let(:middleware) { described_class.new(app) }

  it "adds Secure to cookies that lack it on an HTTPS request" do
    _status, headers, _body = middleware.call(Rack::MockRequest.env_for("https://store.example.com/"))

    expect(headers["Set-Cookie"].split("\n")).to eq(
      ["_gumroad_guid=abc; domain=gumroad.com; path=/; httponly; secure", "XSRF-TOKEN=t; path=/; secure; HttpOnly"]
    )
  end

  it "honours X-Forwarded-Proto" do
    env = Rack::MockRequest.env_for("http://store.example.com/", "HTTP_X_FORWARDED_PROTO" => "https")

    expect(middleware.call(env)[1]["Set-Cookie"]).to include("httponly; secure")
  end

  context "when the custom-domain proxy connects to the origin over HTTP" do
    let(:set_cookie) { ["_gumroad_guid=abc; path=/; httponly", "XSRF-TOKEN=t; path=/"] }
    let(:app) { ->(_env) { [200, Rack::Headers["set-cookie", set_cookie], ["ok"]] } }

    before { stub_const("CUSTOM_DOMAIN_CNAME", "domains.example.com") }

    def origin_request(host)
      Rack::MockRequest.env_for("http://#{host}/", "HTTP_HOST" => host, "HTTP_X_FORWARDED_PROTO" => "http")
    end

    it "secures both cookies on the production CNAME" do
      allow(Rails.env).to receive(:production?).and_return(true)

      headers = middleware.call(origin_request(CUSTOM_DOMAIN_CNAME))[1]

      expect(headers.fetch("set-cookie")).to eq(["_gumroad_guid=abc; path=/; httponly; secure", "XSRF-TOKEN=t; path=/; secure"])
    end

    it "preserves cookies on an HTTP seller storefront in production" do
      allow(Rails.env).to receive(:production?).and_return(true)

      expect(middleware.call(origin_request("store.example.com"))[1].fetch("set-cookie")).to eq(set_cookie)
    end

    it "preserves cookies on the configured CNAME outside production" do
      expect(middleware.call(origin_request(CUSTOM_DOMAIN_CNAME))[1].fetch("set-cookie")).to eq(set_cookie)
    end
  end

  it "passes a response without cookies through" do
    middleware = described_class.new(->(_env) { [200, {}, ["ok"]] })

    expect(middleware.call(Rack::MockRequest.env_for("https://store.example.com/"))[1]).to eq({})
  end
end
