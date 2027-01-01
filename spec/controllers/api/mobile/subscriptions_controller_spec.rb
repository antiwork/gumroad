# frozen_string_literal: true

require "spec_helper"
require "net/http"

describe Api::Mobile::SubscriptionsController, :vcr do
  before do
    @product = create(:subscription_product, user: create(:user))
    @user = create(:user, credit_card: create(:credit_card))
    @subscription = create(:subscription, link: @product, user: @user, created_at: 3.days.ago)
    @purchase = create(:purchase, is_original_subscription_purchase: true, link: @product, subscription: @subscription, purchaser: @user)
    @very_old_post = create(:installment, link: @product, created_at: 5.months.ago, published_at: 5.months.ago)
    @old_post = create(:installment, link: @product, created_at: 4.months.ago, published_at: 4.months.ago)
    @new_post = create(:installment, link: @product, published_at: Time.current)
    @unpublished_post = create(:installment, link: @product, published_at: nil)
    @params = { id: @subscription.external_id, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN, access_token: access_token_for(@user) }
  end

  def access_token_for(user)
    create("doorkeeper/access_token", application: create(:oauth_application), resource_owner_id: user.id, scopes: "mobile_api").token
  end

  it "returns an error response for a dead subscription" do
    @subscription.cancel_effective_immediately!
    get :subscription_attributes, params: @params
    assert_response :not_found
    expect(response.parsed_body).to eq({
      success: false,
      message: "Could not find subscription"
    }.as_json)
  end

  it "returns the correct information if the subscription is still alive" do
    get :subscription_attributes, params: @params
    assert_response 200
    expect(response.parsed_body).to eq({ success: true, subscription: @subscription.subscription_mobile_json_data }.as_json)
  end

  it "requires a signed-in account" do
    get :subscription_attributes, params: @params.except(:access_token)

    expect(response).to have_http_status(:unauthorized)
  end

  it "answers as if the subscription did not exist for another account" do
    get :subscription_attributes, params: @params.merge(access_token: access_token_for(create(:user)))

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq({ success: false, message: "Could not find subscription" }.as_json)
  end

  context "when the membership was a gift" do
    it "shows it to the recipient and not to the sender" do
      sender = create(:user)
      recipient = create(:user)
      subscription = create(:subscription, link: @product, user: nil)
      gift = create(:gift, link: @product, gifter_email: sender.email, giftee_email: recipient.email)
      create(:purchase, :gift_sender, is_original_subscription_purchase: true, link: @product, subscription:, purchaser: sender, email: sender.email, gift_given: gift)

      receipt = create(:purchase, :gift_receiver, link: @product, subscription:, purchaser: recipient, email: recipient.email, gift_received: gift)

      get :subscription_attributes, params: @params.merge(id: subscription.external_id, access_token: access_token_for(recipient))
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch("subscription")).to include("purchase_id" => receipt.external_id, "user_id" => recipient.external_id)

      get :subscription_attributes, params: @params.merge(id: subscription.external_id, access_token: access_token_for(sender))
      expect(response).to have_http_status(:not_found)
    end
  end
end
