# frozen_string_literal: true

require "spec_helper"

# Mirror of discord_csrf_spec, which only proves the refusals. This proves the real flow still
# works: a buyer who opens a download link is usually not signed in, and the download token plus
# the page's own CSRF token is what the browser posts.
describe "Discord join from a download page", type: :request do
  let(:integration) { create(:discord_integration) }
  let(:product) { create(:product, active_integrations: [integration]) }
  let(:purchase) { create(:free_purchase, link: product) }
  let(:url_redirect) { create(:url_redirect, purchase:) }

  before do
    host! DOMAIN
    Rails.application.reload_routes!
  end

  it "adds the membership when the page's token is posted with the download token" do
    get "/d/#{url_redirect.token}"
    token = response.body[/name="csrf-token" content="([^"]+)"/, 1]
    expect(token).to be_present
    expect(token).not_to include(CsrfTokenInjector::TOKEN_PLACEHOLDER)

    WebMock.stub_request(:post, DISCORD_OAUTH_TOKEN_URL).
      to_return(status: 200, body: { access_token: "at" }.to_json, headers: { content_type: "application/json" })
    WebMock.stub_request(:get, "#{Discordrb::API.api_base}/users/@me").
      to_return(status: 200,
                body: { id: "discord-user-1", username: "buyer" }.to_json,
                headers: { content_type: "application/json" })
    WebMock.stub_request(:put, "#{Discordrb::API.api_base}/guilds/#{integration.server_id}/members/discord-user-1").
      to_return(status: 201, body: "", headers: { content_type: "application/json" })

    expect do
      post join_server_integrations_discord_index_path(format: :json),
           params: { code: "c", purchase_id: purchase.external_id, token: url_redirect.token },
           headers: { "X-CSRF-Token" => token }
    end.to change { PurchaseIntegration.count }.by(1)

    expect(response.parsed_body).to include("success" => true)
  end
end
