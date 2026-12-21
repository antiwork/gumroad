# frozen_string_literal: true

require "spec_helper"

describe "OAuth client credentials grant", type: :request do
  let(:owner) { create(:user) }

  def request_token(application, scope: "mobile_api")
    post "https://#{API_DOMAIN}/oauth/token", params: { grant_type: "client_credentials", scope:, client_id: application.uid, client_secret: application.secret }
  end

  it "refuses a public application, whose secret can ship inside its app or scripts" do
    application = create(:oauth_application, owner:, confidential: false, scopes: "mobile_api")

    expect { request_token(application) }.not_to change { Doorkeeper::AccessToken.count }
    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body["error"]).to eq("unauthorized_client")
  end

  it "issues a token to a confidential application" do
    application = create(:oauth_application, owner:, confidential: true, scopes: "mobile_api")

    expect { request_token(application) }.to change { Doorkeeper::AccessToken.count }.by(1)
    expect(response).to have_http_status(:ok)
    expect(Doorkeeper::AccessToken.last).to have_attributes(application_id: application.id, resource_owner_id: nil)
  end

  it "still issues authorization code tokens to a public application" do
    application = create(:oauth_application, owner:, confidential: false, scopes: "mobile_api")
    grant = Doorkeeper::AccessGrant.create!(application:, resource_owner_id: owner.id, scopes: "mobile_api", redirect_uri: application.redirect_uri, expires_in: 600)

    post "https://#{API_DOMAIN}/oauth/token", params: { grant_type: "authorization_code", code: grant.token, redirect_uri: application.redirect_uri, client_id: application.uid, client_secret: application.secret }

    expect(response).to have_http_status(:ok)
  end
end
