# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"

describe TestPingsController do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:user, notification_endpoint: "http://notification.com") }
  let(:product) { create(:product, user: seller) }

  include_context "with user signed in as admin for seller"

  it_behaves_like "authorize called for action", :post, :create do
    let(:record) { seller }
    let(:policy_klass) { Settings::Advanced::UserPolicy }
    let(:policy_method) { :test_ping? }
  end

  describe "POST create" do
    it "rearms a successful test of the current endpoint" do
      allow(controller).to receive(:current_seller).and_return(seller)
      allow(seller).to receive(:send_test_ping).and_return(Net::HTTPOK.new("1.1", "200", "OK"))
      notified = RedisKey.failed_ping_delivery_notified(seller.id, seller.notification_endpoint)
      $redis.set(notified, FailedPingDeliveryNotifier::SENT)

      post :create, params: { url: seller.notification_endpoint }

      expect(response.parsed_body["success"]).to eq(true)
      expect($redis.exists?(notified)).to be false
    end

    it "posts a test ping containing latest sale details to the specified endpoint and reports the endpoint's status" do
      create(:purchase, link: product, created_at: 2.days.ago)
      create(:purchase, link: product)
      last_purchase = create(:purchase, link: product, created_at: 2.hours.from_now)
      ping_url = last_purchase.seller.notification_endpoint
      ping_params = last_purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)
      http_double = Net::HTTPOK.new("1.1", "200", "OK")
      expect(SsrfFilter).to receive(:post) do |url, options|
        expect(url).to eq(ping_url)
        expect(options[:body]).to eq(HTTParty::HashConversions.to_params(ping_params.merge(test: true).deep_stringify_keys))
        expect(options[:headers]).to eq("Content-Type" => last_purchase.seller.notification_content_type)
        http_double
      end
      post :create, params: { url: ping_url }
      parsed = response.parsed_body
      expect(parsed["success"]).to eq(true)
      expect(parsed["message"]).to eq "Your last sale's data has been sent to your Ping URL. Your endpoint responded with HTTP 200."
    end

    it "treats an empty-bodied 200 as success" do
      create(:purchase, link: product)
      http_double = Net::HTTPOK.new("1.1", "200", "OK")
      expect(SsrfFilter).to receive(:post).and_return(http_double)
      post :create, params: { url: seller.notification_endpoint }
      parsed = response.parsed_body
      expect(parsed["success"]).to eq(true)
      expect(parsed["message"]).to include "responded with HTTP 200"
    end

    it "surfaces a rejection even when the endpoint's error response has an empty body" do
      create(:purchase, link: product)
      http_double = Net::HTTPForbidden.new("1.1", "403", "Forbidden")
      expect(SsrfFilter).to receive(:post).and_return(http_double)
      post :create, params: { url: seller.notification_endpoint }
      parsed = response.parsed_body
      expect(parsed["success"]).to eq(false)
      expect(parsed["error_message"]).to include "403"
    end

    it "reports failure with the HTTP status when the endpoint rejects the ping" do
      create(:purchase, link: product)
      ping_url = seller.notification_endpoint
      http_double = Net::HTTPForbidden.new("1.1", "403", "Forbidden")
      expect(SsrfFilter).to receive(:post).and_return(http_double)
      post :create, params: { url: ping_url }
      parsed = response.parsed_body
      expect(parsed["success"]).to eq(false)
      expect(parsed["error_message"]).to include "403"
    end

    it "reports failure when the endpoint is unreachable" do
      create(:purchase, link: product)
      expect(SsrfFilter).to receive(:post).and_raise(Errno::ECONNREFUSED)
      post :create, params: { url: seller.notification_endpoint }
      parsed = response.parsed_body
      expect(parsed["success"]).to eq(false)
      expect(parsed["error_message"]).to include "couldn't reach your Ping URL"
    end

    it "does not send to an address that live pings refuse" do
      create(:purchase, link: product)

      post :create, params: { url: "http://127.0.0.1:4646/v1/jobs" }

      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["error_message"]).to include "couldn't reach your Ping URL"
      expect(WebMock).not_to have_requested(:any, /4646/)
    end

    it "fails and displays error if no sale present for the user" do
      expect(SsrfFilter).not_to receive(:post)
      post :create, params: { url: product.user.notification_endpoint }
      expect(response.body).to include "There are no sales on your account to test with. Please make a test purchase and try again."
    end

    it "fails and displays error if invalid URL is passed" do
      expect(SsrfFilter).not_to receive(:post)
      post :create, params: { url: "not_a_url" }
      expect(response.body).to include "That URL seems to be invalid."
    end
  end
end
