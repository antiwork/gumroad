# frozen_string_literal: true

require "spec_helper"

describe "Access token last use", type: :request do
  let(:user) { create(:user) }
  let(:scopes) { "view_profile" }
  let(:access_token) { create("doorkeeper/access_token", application: create(:oauth_application), resource_owner_id: user.id, scopes:) }
  let(:now) { Time.utc(2026, 12, 24, 12) }

  before { host! URI.parse(UrlService.api_domain_with_protocol).host }

  around { |example| travel_to(Time.utc(2026, 12, 24, 12)) { example.run } }

  def call_api(path = "/v2/user")
    get path, params: { access_token: access_token.token }
  end

  it "stores the time of the first accepted request" do
    call_api

    expect(response).to have_http_status(:ok)
    expect(access_token.reload.last_used_at).to eq(now)
  end

  it "does not write again within a day" do
    access_token.update_column(:last_used_at, now - 23.hours)

    expect { call_api }.not_to change { access_token.reload.last_used_at }
    expect(response).to have_http_status(:ok)
  end

  it "moves the time forward after a day" do
    access_token.update_column(:last_used_at, now - 25.hours)

    call_api

    expect(access_token.reload.last_used_at).to eq(now)
  end

  it "does not count a request with a revoked token" do
    access_token.update_column(:revoked_at, now - 1.hour)

    call_api

    expect(response).to have_http_status(:unauthorized)
    expect(access_token.reload.last_used_at).to be_nil
  end

  it "does not count a request the token has no scope for" do
    call_api("/v2/sales")

    expect(response).to have_http_status(:forbidden)
    expect(access_token.reload.last_used_at).to be_nil
  end

  it "counts a mobile API request" do
    access_token.update_column(:scopes, "mobile_api")

    get "/mobile/purchases/index", params: { access_token: access_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

    expect(response).to have_http_status(:ok)
    expect(access_token.reload.last_used_at).to eq(now)
  end

  it "answers the request when the write fails" do
    allow(Doorkeeper::AccessToken).to receive(:where).and_call_original
    allow(Doorkeeper::AccessToken).to receive(:where).with(id: access_token.id).and_raise(ActiveRecord::LockWaitTimeout)

    call_api

    expect(response).to have_http_status(:ok)
  end
end
