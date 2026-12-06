# frozen_string_literal: true

require "spec_helper"

describe "Discord integration membership actions", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:buyer) { create(:user) }
  let(:integration) { create(:discord_integration) }
  let(:product) { create(:product, active_integrations: [integration]) }
  let(:purchase) { create(:free_purchase, link: product, purchaser: buyer) }

  before do
    host! DOMAIN
    Rails.application.reload_routes!
    sign_in buyer
  end

  # A GET can be started by any third-party page (a link, an image, a form), and Rails skips
  # CSRF verification on safe methods, so the action must not answer a GET at all.
  it "does not add a membership from a GET" do
    expect do
      get join_server_integrations_discord_index_path(format: :json, code: "test_code", purchase_id: purchase.external_id)
    end.not_to change { PurchaseIntegration.count }
  end

  it "does not remove a membership from a GET" do
    purchase.purchase_integrations.create!(integration:, discord_user_id: "user-0")

    expect do
      get leave_server_integrations_discord_index_path(format: :json, purchase_id: purchase.external_id)
    end.not_to change { purchase.live_purchase_integrations.count }
  end

  # Rails' :null_session strategy drops the session for a token-less POST, so the request reaches
  # the action signed out. It must still be refused there, not fall through to the purchase check.
  it "refuses a POST that carries no CSRF token" do
    expect do
      post join_server_integrations_discord_index_path(format: :json), params: { code: "test_code", purchase_id: purchase.external_id }
    end.not_to change { PurchaseIntegration.count }
    expect(response.parsed_body).to eq({ "success" => false })
  end

  it "refuses a token-less POST that asks to remove a membership" do
    purchase.purchase_integrations.create!(integration:, discord_user_id: "user-0")

    expect do
      post leave_server_integrations_discord_index_path(format: :json), params: { purchase_id: purchase.external_id }
    end.not_to change { purchase.live_purchase_integrations.count }
    expect(response.parsed_body).to eq({ "success" => false })
  end
end
