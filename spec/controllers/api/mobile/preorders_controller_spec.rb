# frozen_string_literal: true

require "spec_helper"

describe Api::Mobile::PreordersController do
  let(:buyer) { create(:user) }
  let(:product) { create(:product, is_in_preorder_state: true) }
  let(:preorder) { create(:preorder, preorder_link: create(:preorder_link, link: product), state: "authorization_successful") }
  let(:params) { { id: preorder.external_id, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN, access_token: access_token_for(buyer) } }

  before { create(:purchase, link: product, purchaser: buyer, purchase_state: "preorder_authorization_successful").update!(preorder:) }

  def access_token_for(user)
    create("doorkeeper/access_token", application: create(:oauth_application), resource_owner_id: user.id, scopes: "mobile_api").token
  end

  it "returns the preorder to its buyer" do
    get :preorder_attributes, params: params

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({ success: true, product: preorder.mobile_json_data }.as_json)
  end

  it "requires a signed-in account" do
    get :preorder_attributes, params: params.except(:access_token)

    expect(response).to have_http_status(:unauthorized)
  end

  it "answers as if the preorder did not exist for another account" do
    get :preorder_attributes, params: params.merge(access_token: access_token_for(create(:user)))

    expect(response).to have_http_status(:not_found)
  end
end
