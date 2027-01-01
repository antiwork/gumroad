# frozen_string_literal: true

require "spec_helper"

describe Api::Mobile::PreordersController do
  let(:buyer) { create(:user) }
  let(:product) { create(:product, is_in_preorder_state: true) }
  let(:preorder) { create(:preorder, preorder_link: create(:preorder_link, link: product), purchaser: buyer, state: "authorization_successful") }
  let(:params) { { id: preorder.external_id, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN, access_token: access_token_for(buyer) } }

  before { create(:preorder_authorization_purchase, link: product, purchaser: buyer, email: buyer.email, is_preorder_authorization: true).update!(preorder:) }

  def access_token_for(user)
    create("doorkeeper/access_token", application: create(:oauth_application), resource_owner_id: user.id, scopes: "mobile_api").token
  end

  it "returns the preorder to its buyer" do
    get :preorder_attributes, params: params

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({ success: true, product: preorder.mobile_json_data }.as_json)
  end

  it "returns a released preorder only to the new owner after a library transfer" do
    product.update!(is_in_preorder_state: false)
    charge = create(:purchase, link: product, preorder:, purchaser: buyer, email: buyer.email)
    preorder.reload.mark_charge_successful!
    recipient = create(:user)
    purchases = Purchase::TransferOwnershipService.transferable_purchases(buyer, purchase_id: charge.id)
    transfer = Purchase::TransferOwnershipService.new(from: buyer, to: recipient).perform(purchases)
    expect(transfer.moved.size).to eq(1)

    get :preorder_attributes, params: params.merge(access_token: access_token_for(recipient))
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch("product")).to include("purchase_id" => charge.external_id, "user_id" => recipient.external_id)

    get :preorder_attributes, params: params
    expect(response).to have_http_status(:not_found)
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
