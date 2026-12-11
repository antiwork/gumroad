# frozen_string_literal: true

require "spec_helper"

describe SecureCookiesOnHttps do
  let(:set_cookie) { "_gumroad_guid=abc; domain=gumroad.com; path=/; httponly\nXSRF-TOKEN=t; path=/; secure; HttpOnly" }
  let(:app) { ->(_env) { [200, { "Set-Cookie" => set_cookie }, ["ok"]] } }
  let(:middleware) { described_class.new(app) }

  it "adds Secure to cookies that lack it on an HTTPS request" do
    _status, headers, _body = middleware.call(Rack::MockRequest.env_for("https://domains.gumroad.com/"))

    expect(headers["Set-Cookie"].split("\n")).to eq(
      ["_gumroad_guid=abc; domain=gumroad.com; path=/; httponly; secure", "XSRF-TOKEN=t; path=/; secure; HttpOnly"]
    )
  end

  it "honours X-Forwarded-Proto" do
    env = Rack::MockRequest.env_for("http://domains.gumroad.com/", "HTTP_X_FORWARDED_PROTO" => "https")

    expect(middleware.call(env)[1]["Set-Cookie"]).to include("httponly; secure")
  end

  it "leaves an HTTP response alone" do
    _status, headers, _body = middleware.call(Rack::MockRequest.env_for("http://domains.gumroad.com/"))

    expect(headers["Set-Cookie"]).to eq(set_cookie)
  end

  it "passes a response without cookies through" do
    middleware = described_class.new(->(_env) { [200, {}, ["ok"]] })

    expect(middleware.call(Rack::MockRequest.env_for("https://domains.gumroad.com/"))[1]).to eq({})
  end
end
