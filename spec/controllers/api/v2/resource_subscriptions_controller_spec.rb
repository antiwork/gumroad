# frozen_string_literal: true

require "spec_helper"
require "net/http"
require "shared_examples/authorized_oauth_v1_api_method"

describe Api::V2::ResourceSubscriptionsController do
  before do
    @user = create(:user)
    @app = create(:oauth_application, owner: create(:user))
    @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "view_sales")
    @params = { access_token: @token.token }
  end

  describe "GET 'index'" do
    it "does not allow the request if the app doesn't have view_sales scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products")
      get :index, params: { access_token: token.token, resource_name: "sale" }
      expect(response.status).to eq(403)
    end

    it "requires a resource name" do
      get :index, params: { access_token: @token.token }
      expect(response.parsed_body["success"]).to be(false)
    end

    it "shows an empty list if there are no subscriptions" do
      get :index, params: { access_token: @token.token, resource_name: "sale" }

      expect(response.parsed_body["resource_subscriptions"].length).to eq(0)
    end

    it "shows a JSON representation of the live resource subscriptions" do
      put :create, params: @params.merge(resource_name: "sale", post_url: "https://example.com")
      put :create, params: @params.merge(resource_name: "sale", post_url: "https://postmebabyonemoretime.org")
      put :create, params: @params.merge(resource_name: "sale", post_url: "https://deadpostsociety.net")
      delete :destroy, params: @params.merge(id: response.parsed_body["resource_subscription"]["id"])

      get :index, params: { access_token: @token.token, resource_name: "sale" }

      expect(response.parsed_body["resource_subscriptions"].length).to eq(2)
      expect(response.parsed_body["resource_subscriptions"].first["post_url"]).to eq("https://example.com")
      expect(response.parsed_body["resource_subscriptions"].last["post_url"]).to eq("https://postmebabyonemoretime.org")
    end

    it "can limit results to subscriptions owned by the current OAuth application" do
      current_application_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "sale")
      another_application = create(:oauth_application, owner: create(:user))
      another_application_subscription = create(:resource_subscription, user: @user, oauth_application: another_application, resource_name: "sale")

      get :index, params: { access_token: @token.token, resource_name: "sale" }
      expect(response.parsed_body["resource_subscriptions"].pluck("id")).to contain_exactly(
        current_application_subscription.external_id,
        another_application_subscription.external_id,
      )

      get :index, params: { access_token: @token.token, resource_name: "sale", current_oauth_application_only: true }
      expect(response.parsed_body["resource_subscriptions"].pluck("id")).to eq([current_application_subscription.external_id])
    end

    it "responds with an error JSON message for an invalid resource name" do
      get :index, params: { access_token: @token.token, resource_name: "invalid_resource" }

      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["message"]).to eq("Valid resource_name parameter required")
    end

    it "grants access with the account scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "account")
      get :index, params: { access_token: token.token, resource_name: "sale" }
      expect(response).to be_successful
    end
  end

  describe "PUT 'create'" do
    it "does not allow the subscription if the app doesn't have view_sales scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products")
      put(:create, params: { access_token: token.token, resource_name: "sale" })
      expect(response.response_code).to eq(403)
    end

    it "allows the subscription if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: "sale", post_url: "http://example.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::SALE_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "allows the subscription if the app has a post url which has localhost as part of its legitimate domain name" do
      allow(ResourceSubscription).to receive(:resolve_addresses).with("learnaboutlocalhost.com").and_return([IPAddr.new("93.184.216.34")])
      put :create, params: @params.merge(resource_name: "sale", post_url: "http://learnaboutlocalhost.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::SALE_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://learnaboutlocalhost.com"
    end

    it "does not overwrite existing subscription" do
      put :create, params: @params.merge(resource_name: "sale", post_url: "http://example.com")
      put :create, params: @params.merge(resource_name: "sale", post_url: "http://postatmeb.ro")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 2
      expect(ResourceSubscription.first.post_url).to eq "http://example.com"
      expect(ResourceSubscription.last.post_url).to eq "http://postatmeb.ro"
    end

    it "allows subscription to 'refund' resource if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: ResourceSubscription::REFUNDED_RESOURCE_NAME, post_url: "http://example.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::REFUNDED_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "allows subscription to 'cancellation' resource if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: ResourceSubscription::CANCELLED_RESOURCE_NAME, post_url: "http://example.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::CANCELLED_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "allows subscription to 'subscription_ended' resource if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: ResourceSubscription::SUBSCRIPTION_ENDED_RESOURCE_NAME, post_url: "http://example.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::SUBSCRIPTION_ENDED_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "allows subscription to 'subscription_restarted' resource if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: ResourceSubscription::SUBSCRIPTION_RESTARTED_RESOURCE_NAME, post_url: "http://example.com")

      expect(response.parsed_body["success"]).to eq(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::SUBSCRIPTION_RESTARTED_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "allows subscription to 'subscription_updated' resource if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, post_url: "http://example.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "allows subscription to 'dispute' resource if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: ResourceSubscription::DISPUTE_RESOURCE_NAME, post_url: "http://example.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::DISPUTE_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "allows subscription to 'dispute_won' resource if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: ResourceSubscription::DISPUTE_WON_RESOURCE_NAME, post_url: "http://example.com")

      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.count).to eq 1
      resource_subscription = ResourceSubscription.last
      expect(resource_subscription.user).to eq @user
      expect(resource_subscription.oauth_application).to eq @app
      expect(resource_subscription.resource_name).to eq ResourceSubscription::DISPUTE_WON_RESOURCE_NAME
      expect(resource_subscription.post_url).to eq "http://example.com"
    end

    it "responds with an error JSON message for an invalid resource name if the app has view_sales scope" do
      put :create, params: @params.merge(resource_name: "invalid_resource", post_url: "http://example.com")

      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["message"]).to include("Unable to subscribe")
    end

    it "responds with an error JSON message for a nil post URL" do
      put :create, params: @params.merge(resource_name: "sale")

      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["message"]).to include("Invalid post URL")
    end

    it "responds with an error JSON message for a post URL that can't be URI parsed" do
      put :create, params: @params.merge(resource_name: "sale", post_url: "foo bar")

      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["message"]).to include("Invalid post URL")
    end

    it "responds with an error JSON message for a non-HTTP post URL" do
      put :create, params: @params.merge(resource_name: "sale", post_url: "example.com")

      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["message"]).to include("Invalid post URL")
    end

    it "responds with an error JSON message for a localhost post URL", :skip_resource_subscription_dns_stub do
      ["http://127.0.0.1/path", "http://0.0.0.0/path", "http://localhost/path"].each do |post_url|
        put :create, params: @params.merge(resource_name: "sale", post_url:)

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to include("Invalid post URL")
      end
    end
  end

  describe "DELETE 'destroy'" do
    it "does not allow the deletion if the app doesn't own the subscription" do
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "sale")
      another_user = create(:user)
      another_app = create(:oauth_application, owner: another_user, name: "another application")
      another_token = create("doorkeeper/access_token", application: another_app, resource_owner_id: another_user.id, scopes: "view_sales")
      delete :destroy, params: { access_token: another_token.token, id: resource_subscription.external_id }
      expect(response.parsed_body["success"]).to be(false)
      expect(ResourceSubscription.last.deleted_at).to be(nil)
    end

    it "does not allow deleting another user's subscription through the same app" do
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "sale")
      another_user = create(:user)
      another_token = create("doorkeeper/access_token", application: @app, resource_owner_id: another_user.id, scopes: "view_sales")
      delete :destroy, params: { access_token: another_token.token, id: resource_subscription.external_id }
      expect(response.parsed_body["success"]).to be(false)
      expect(resource_subscription.reload.deleted_at).to be(nil)
    end

    it "marks the subscription as deleted" do
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "sale")
      delete :destroy, params: { access_token: @token.token, id: resource_subscription.external_id }
      expect(response.parsed_body["success"]).to be(true)
      expect(ResourceSubscription.last.deleted_at).to be_present
    end

    it "keeps the first deleted_at when the same subscription is deleted twice" do
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "sale")
      delete :destroy, params: { access_token: @token.token, id: resource_subscription.external_id }
      deleted_at = resource_subscription.reload.deleted_at
      travel_to(1.hour.from_now) do
        delete :destroy, params: { access_token: @token.token, id: resource_subscription.external_id }
      end
      expect(response.parsed_body["success"]).to be(true)
      expect(resource_subscription.reload.deleted_at).to eq(deleted_at)
    end
  end

  describe "POST 'test_event'" do
    let(:product) { create(:product, user: @user) }

    it "requires the view_sales scope" do
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "refund")
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products")

      post :test_event, params: { access_token: token.token, id: resource_subscription.external_id }

      expect(response.status).to eq(403)
      expect(PostToIndividualPingEndpointWorker.jobs).to be_empty
    end

    it "refuses another seller's subscription" do
      other_user = create(:user)
      resource_subscription = create(:resource_subscription, user: other_user, oauth_application: @app, resource_name: "refund")

      post :test_event, params: @params.merge(id: resource_subscription.external_id)

      expect(response.parsed_body["success"]).to be(false)
      expect(response.parsed_body["message"]).to eq("The resource_subscription was not found.")
      expect(PostToIndividualPingEndpointWorker.jobs).to be_empty
    end

    it "refuses a subscription created by another application" do
      another_app = create(:oauth_application, owner: create(:user))
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: another_app, resource_name: "refund")

      post :test_event, params: @params.merge(id: resource_subscription.external_id)

      expect(response.parsed_body["success"]).to be(false)
      expect(PostToIndividualPingEndpointWorker.jobs).to be_empty
    end

    it "refuses a deleted subscription" do
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "refund", deleted_at: Time.current)

      post :test_event, params: @params.merge(id: resource_subscription.external_id)

      expect(response.parsed_body["success"]).to be(false)
      expect(PostToIndividualPingEndpointWorker.jobs).to be_empty
    end

    it "posts a sample refund payload to only this subscription's post_url without touching any purchase" do
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "refund", post_url: "https://example.com/refunds")
      create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "refund", post_url: "https://example.com/other")
      @user.update!(notification_endpoint: "https://example.com/ping")

      expect do
        post :test_event, params: @params.merge(id: resource_subscription.external_id)
      end.to not_change { Purchase.count }.and not_change { Refund.count }.and not_change { Dispute.count }

      body = response.parsed_body
      expect(body["success"]).to be(true)
      expect(body["source"]).to eq("sample")
      expect(body["payload"]).to include("resource_name" => "refund", "test" => true, "refunded" => true, "sale_id" => "sample-sale-id")
      expect(PostToPingEndpointsWorker.jobs).to be_empty
      expect(PostToIndividualPingEndpointWorker.jobs.size).to eq(1)
      url, params, content_type, user_id = PostToIndividualPingEndpointWorker.jobs.first["args"]
      expect(url).to eq("https://example.com/refunds")
      expect(params).to include("resource_name" => "refund", "test" => true)
      expect(content_type).to eq(resource_subscription.content_type)
      expect(user_id).to eq(@user.id)
    end

    it "uses the seller's last refunded sale when there is one and leaves it unchanged" do
      purchase = create(:refunded_purchase, link: product, seller: @user)
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "refund")

      expect do
        post :test_event, params: @params.merge(id: resource_subscription.external_id)
      end.to not_change { purchase.reload.updated_at }.and not_change { Refund.count }

      body = response.parsed_body
      expect(body["source"]).to eq("last_event")
      expect(body["payload"]).to include("sale_id" => ObfuscateIds.encrypt(purchase.id), "resource_name" => "refund", "test" => true, "refunded" => true)
    end

    it "uses the seller's last disputed sale for a dispute subscription" do
      purchase = create(:purchase, link: product, seller: @user, chargeback_date: 1.day.ago)
      resource_subscription = create(:resource_subscription, user: @user, oauth_application: @app, resource_name: "dispute")

      post :test_event, params: @params.merge(id: resource_subscription.external_id)

      expect(response.parsed_body["source"]).to eq("last_event")
      expect(response.parsed_body["payload"]).to include("sale_id" => ObfuscateIds.encrypt(purchase.id), "disputed" => true, "resource_name" => "dispute", "test" => true)
    end
  end
end
