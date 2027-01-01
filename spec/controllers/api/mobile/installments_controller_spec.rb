# frozen_string_literal: true

require "spec_helper"

describe Api::Mobile::InstallmentsController do
  let(:seller) { create(:user) }
  let(:reader) { create(:user) }
  let(:product) { create(:subscription_product, user: seller) }
  let(:post) { create(:installment, link: product, published_at: Time.current) }
  let(:audience_post) { create(:audience_post, seller:, published_at: Time.current) }
  let(:params) { { id: post.external_id, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN, access_token: access_token_for(reader) } }

  def access_token_for(user)
    create("doorkeeper/access_token", application: create(:oauth_application), resource_owner_id: user.id, scopes: "mobile_api").token
  end

  def expect_no_related_object
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq({
      success: false,
      message: "Could not find related object to the installment."
    }.as_json)
  end

  it "requires a signed-in account" do
    purchase = create(:purchase, link: post.link, purchaser: reader)

    expect do
      get :show, params: params.except(:access_token).merge(purchase_id: purchase.external_id)
    end.not_to change(UrlRedirect, :count)

    expect(response).to have_http_status(:unauthorized)
  end

  it "returns an error response for a unknown installment" do
    get :show, params: params.merge(id: "xxx")

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq({
      success: false,
      message: "Could not find installment"
    }.as_json)
  end

  it "returns error if none of purchase, subscription, or followers is provided" do
    get :show, params: params

    expect_no_related_object
  end

  it "returns error if the given purchase does not exist" do
    get :show, params: params.merge(purchase_id: "xxx")

    expect_no_related_object
  end

  describe "with a purchase" do
    let(:product) { create(:product, user: seller) }
    let(:purchase) { create(:purchase, link: product, purchaser: reader) }

    it "returns the post to the buyer" do
      get :show, params: params.merge(purchase_id: purchase.external_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, installment: post.installment_mobile_json_data(purchase:) }.as_json)
    end

    it "creates no content link for another account's purchase" do
      purchase.update!(purchaser: create(:user))
      get_params = params.merge(purchase_id: purchase.external_id)

      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)

      expect_no_related_object
    end

    it "creates no content link when the post is from another seller" do
      get_params = params.merge(id: create(:audience_post, published_at: Time.current).external_id, purchase_id: purchase.external_id)

      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)

      expect_no_related_object
    end

    it "refuses a post for a product the buyer does not have, unless it was emailed to them" do
      other_post = create(:installment, link: create(:product, user: seller), published_at: Time.current)

      get :show, params: params.merge(id: other_post.external_id, purchase_id: purchase.external_id)
      expect_no_related_object

      create(:creator_contacting_customers_email_info_delivered, installment: other_post, purchase:)
      get :show, params: params.merge(id: other_post.external_id, purchase_id: purchase.external_id)
      expect(response).to have_http_status(:ok)
    end

    it "returns a post of the product that was published before its audience filter admits the buyer" do
      post.update!(created_after: 1.day.from_now)

      get :show, params: params.merge(purchase_id: purchase.external_id)

      expect(response).to have_http_status(:ok)
    end
  end

  describe "with a subscription" do
    let(:subscription) { create(:subscription, link: product, user: reader) }

    before { create(:purchase, is_original_subscription_purchase: true, link: product, subscription:, purchaser: reader) }

    it "returns the post to the member" do
      get :show, params: params.merge(subscription_id: subscription.external_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, installment: post.installment_mobile_json_data(subscription:) }.as_json)
    end

    it "refuses another account" do
      get :show, params: params.merge(subscription_id: subscription.external_id, access_token: access_token_for(create(:user)))

      expect_no_related_object
    end
  end

  describe "with an imported customer" do
    let(:imported_customer) { create(:imported_customer, importing_user: seller, email: reader.email, link: product) }

    it "returns the post to the customer and refuses another account" do
      get :show, params: params.merge(imported_customer_id: imported_customer.external_id)
      expect(response).to have_http_status(:ok)

      get :show, params: params.merge(imported_customer_id: imported_customer.external_id, access_token: access_token_for(create(:user)))
      expect_no_related_object
    end
  end

  describe "with a follower" do
    let(:follower) { create(:active_follower, user: seller, email: reader.email) }

    it "returns an audience post to the follower" do
      get :show, params: params.merge(id: audience_post.external_id, follower_id: follower.external_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, installment: audience_post.installment_mobile_json_data(follower:) }.as_json)
    end

    it "refuses a post that needs a purchase" do
      get :show, params: params.merge(follower_id: follower.external_id)

      expect_no_related_object
    end

    it "refuses another account" do
      get :show, params: params.merge(id: audience_post.external_id, follower_id: follower.external_id, access_token: access_token_for(create(:user)))

      expect_no_related_object
    end

    it "refuses another seller's post" do
      get :show, params: params.merge(id: create(:audience_post, published_at: Time.current).external_id, follower_id: follower.external_id)

      expect_no_related_object
    end
  end
end
