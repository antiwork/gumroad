# frozen_string_literal: true

require "spec_helper"

describe User::PingNotification do
  describe "#ping_signing_secret" do
    it "reads the secret in the writing role, so a ping sent right after rotation is signed with the new one" do
      user = create(:user)
      user.create_ping_signing_setting!(secret: "s3cret")

      expect(ApplicationRecord).to receive(:connected_to).with(role: :writing).and_call_original

      expect(user.ping_signing_secret).to eq("s3cret")
    end
  end

  describe "#send_test_ping" do
    before do
      @user = create(:user)
      @purchase = create(:purchase, seller: @user, link: create(:product, user: @user))
      @ping_params = @purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME).merge(test: true)
    end

    context "when notification_content_type if application/json" do
      before do
        @user.update_attribute(:notification_content_type, Mime[:json])
      end

      it "sends JSON payload in test ping" do
        expect(SsrfFilter).to receive(:post).with("https://example.com", hash_including(body: @ping_params.to_json, headers: { "Content-Type" => "application/json" }))

        expect do
          @user.send_test_ping("https://example.com")
        end.to_not raise_error
      end
    end

    it "includes the last sale's url_params in the test ping" do
      @user.update_attribute(:notification_content_type, Mime[:json])
      @purchase.update!(url_parameters: { "utm_source" => "newsletter" })

      expect(SsrfFilter).to receive(:post) do |_url, options|
        expect(JSON.parse(options[:body])["url_params"]).to eq("utm_source" => "newsletter")
      end

      @user.send_test_ping("https://example.com")
    end

    it "carries the resource name every live sale ping sends" do
      @user.update_attribute(:notification_content_type, Mime[:json])

      expect(SsrfFilter).to receive(:post) do |_url, options|
        expect(JSON.parse(options[:body])["resource_name"]).to eq(ResourceSubscription::SALE_RESOURCE_NAME)
      end

      @user.send_test_ping("https://example.com")
    end

    context "when notification_content_type is application/x-www-form-urlencoded" do
      before do
        @user.update_attribute(:notification_content_type, Mime[:url_encoded_form])
      end

      it "sends form-encoded payload in test ping" do
        expect(SsrfFilter).to receive(:post).with("https://example.com", hash_including(body: HTTParty::HashConversions.to_params(@ping_params.deep_stringify_keys), headers: { "Content-Type" => "application/x-www-form-urlencoded" }))

        expect do
          @user.send_test_ping("https://example.com")
        end.to_not raise_error
      end

      it "encodes brackets in the payload keys" do
        @purchase.purchase_custom_fields << build(:purchase_custom_field, name: "name [for field] [[]]!@#$%^&", value: "John")

        expect(SsrfFilter).to receive(:post) do |url, options|
          expect(url).to eq("https://example.com")
          expect(options[:http_options]).to eq(open_timeout: 5, read_timeout: 5)
          expect(options[:headers]).to include("Content-Type" => "application/x-www-form-urlencoded")

          sent = Rack::Utils.parse_nested_query(options[:body])
          expect(sent).not_to include("name [for field] [[]]!@#$%^&" => "John")
          expect(sent["custom_fields"]).not_to include("name [for field] [[]]!@#$%^&" => "John")
          expect(sent).to include("name %5Bfor field%5D %5B%5B%5D%5D!@#$%^&" => "John")
          expect(sent["custom_fields"]).to include("name %5Bfor field%5D %5B%5B%5D%5D!@#$%^&" => "John")
        end

        expect do
          @user.send_test_ping("https://example.com")
        end.to_not raise_error
      end

      context "when the seller has a signing secret" do
        before do
          @user.create_ping_signing_setting!(secret: "s3cret")
        end

        # The seller's own receiver is what they are testing, so the test ping has to be verifiable
        # with the same recipe as a real one: the header's timestamp against the bytes that are sent.
        it "signs the test ping" do
          expect(SsrfFilter).to receive(:post) do |_url, options|
            header = options[:headers]["X-Gumroad-Signature"]
            timestamp = header[/\At=(\d+),v1=\h+\z/, 1]
            wire_body = options[:body]

            expect(timestamp.to_i).to be_within(5).of(Time.current.to_i)
            expect(header[/,v1=(\h+)\z/, 1]).to eq(OpenSSL::HMAC.hexdigest("SHA256", "s3cret", "#{timestamp}.#{wire_body}"))
          end

          expect do
            @user.send_test_ping("https://example.com")
          end.to_not raise_error
        end
      end
    end
  end

  describe "#urls_for_ping_notification" do
    it "contains notification_endpoint and notification_content_type for 'sale' resource if present" do
      user = create(:user)
      post_urls = user.urls_for_ping_notification(ResourceSubscription::SALE_RESOURCE_NAME)
      expect(post_urls).to match_array([])

      user.update_attribute(:notification_endpoint, "http://notification.com")
      post_urls = user.urls_for_ping_notification(ResourceSubscription::SALE_RESOURCE_NAME)
      expect(post_urls).to match_array([[user.notification_endpoint, user.notification_content_type]])
    end

    # Creator-facing docs and AI agents describe Ping as sales-only and route every other event type
    # elsewhere. If notification_endpoint ever starts firing on another resource, that advice
    # becomes wrong — redden here rather than in the docs.
    it "never sends notification_endpoint anything but 'sale'" do
      user = create(:user, notification_endpoint: "http://notification.com")

      (ResourceSubscription::VALID_RESOURCE_NAMES - [ResourceSubscription::SALE_RESOURCE_NAME]).each do |resource_name|
        expect(user.urls_for_ping_notification(resource_name)).to be_empty, "#{resource_name} unexpectedly reached the Ping endpoint"
      end
    end

    it "contains the post_urls and content_type for the respective resources based on input parameter" do
      user = create(:user, notification_endpoint: "http://notification.com")
      oauth_app = create(:oauth_application, owner: user)
      create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "view_sales")
      sale_resource_subscription = create(:resource_subscription, oauth_application: oauth_app, user:,
                                                                  post_url: "http://notification.com/sale")
      refunded_resource_subscription = create(:resource_subscription, oauth_application: oauth_app, user:,
                                                                      resource_name: ResourceSubscription::REFUNDED_RESOURCE_NAME,
                                                                      post_url: "http://notification.com/refund")
      cancelled_resource_subscription = create(:resource_subscription, oauth_application: oauth_app, user:,
                                                                       resource_name: ResourceSubscription::CANCELLED_RESOURCE_NAME,
                                                                       post_url: "http://notification.com/cancellation")

      sale_post_urls = user.urls_for_ping_notification(ResourceSubscription::SALE_RESOURCE_NAME)
      expect(sale_post_urls).to match_array([[sale_resource_subscription.post_url, sale_resource_subscription.content_type],
                                             [user.notification_endpoint, user.notification_content_type]])

      refunded_post_urls = user.urls_for_ping_notification(ResourceSubscription::REFUNDED_RESOURCE_NAME)
      expect(refunded_post_urls).to match_array([[refunded_resource_subscription.post_url, refunded_resource_subscription.content_type]])

      cancelled_post_urls = user.urls_for_ping_notification(ResourceSubscription::CANCELLED_RESOURCE_NAME)
      expect(cancelled_post_urls).to match_array([[cancelled_resource_subscription.post_url, cancelled_resource_subscription.content_type]])
    end

    it "does not contain URLs for resource subscriptions if the user revoked access to the application" do
      user = create(:user)
      oauth_app = create(:oauth_application, owner: user)
      token = create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "view_sales")
      sale_resource_subscription = create(:resource_subscription, oauth_application: oauth_app, user:)

      sale_post_urls = user.urls_for_ping_notification(ResourceSubscription::SALE_RESOURCE_NAME)
      expect(sale_post_urls).to match_array([[sale_resource_subscription.post_url, sale_resource_subscription.content_type]])

      token.update!(revoked_at: Time.current)

      sale_post_urls = user.urls_for_ping_notification(ResourceSubscription::SALE_RESOURCE_NAME)
      expect(sale_post_urls).to match_array([])
    end
  end

  describe "#ping_notification_deliverable?" do
    let(:user) { create(:user) }
    let(:oauth_app) { create(:oauth_application, owner: user) }
    let(:subscription) { create(:resource_subscription, oauth_application: oauth_app, user:) }

    it "is true with a post URL and a live scoped token" do
      create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "view_sales")

      expect(user.ping_notification_deliverable?(subscription)).to be true
    end

    it "is false without a live token" do
      expect(user.ping_notification_deliverable?(subscription)).to be false
    end

    it "is false for a flagged application without a live token" do
      oauth_app.update!(is_first_party_agent_app: true)

      expect(user.ping_notification_deliverable?(subscription)).to be false
    end

    it "is false without a post URL" do
      create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "view_sales")
      subscription.update_column(:post_url, nil)

      expect(user.ping_notification_deliverable?(subscription)).to be false
    end

    it "is false when the application row no longer exists" do
      subscription
      OauthApplication.where(id: oauth_app.id).delete_all

      expect(user.ping_notification_deliverable?(subscription.reload)).to be false
    end
  end

  describe "#ping_notification_targets" do
    let(:user) { create(:user) }
    let(:oauth_app) { create(:oauth_application, owner: user) }

    it "classifies a subscription with a live view_sales token as deliverable" do
      create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "view_sales")
      subscription = create(:resource_subscription, oauth_application: oauth_app, user:)

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.deliverable_subscriptions).to eq([subscription])
      expect(targets.undeliverable_subscriptions).to be_empty
      expect(targets.post_urls).to match_array([[subscription.post_url, subscription.content_type]])
    end

    it "classifies a subscription whose token was revoked after creation as undeliverable" do
      token = create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "view_sales")
      subscription = create(:resource_subscription, oauth_application: oauth_app, user:)
      token.update!(revoked_at: Time.current)

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.undeliverable_subscriptions).to eq([subscription])
      expect(targets.deliverable_subscriptions).to be_empty
      expect(targets.post_urls).to be_empty
    end

    it "classifies a subscription with no post URL as undeliverable" do
      create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "view_sales")
      subscription = create(:resource_subscription, oauth_application: oauth_app, user:)
      subscription.update_column(:post_url, nil)

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.undeliverable_subscriptions).to eq([subscription])
    end

    it "omits a subscription whose application was deleted from both lists" do
      create(:resource_subscription, oauth_application: oauth_app, user:)
      # update_column, not mark_deleted!: the latter cascades deleted_at onto the subscriptions, so
      # the alive scope empties and the guard under test never executes.
      oauth_app.update_column(:deleted_at, Time.current)

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.deliverable_subscriptions).to be_empty
      expect(targets.undeliverable_subscriptions).to be_empty
    end

    # The historical hard-delete bug leaves oauth_application_id pointing at a missing row. Without
    # the nil guard this raises NoMethodError inside the critical-queue ping worker on every sale.
    it "omits a subscription whose application row no longer exists" do
      subscription = create(:resource_subscription, oauth_application: oauth_app, user:)
      OauthApplication.where(id: oauth_app.id).delete_all
      subscription.reload

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.deliverable_subscriptions).to be_empty
      expect(targets.undeliverable_subscriptions).to be_empty
    end

    it "reports a same-name unflagged Store Agent subscription as undeliverable" do
      agent_app = create(:oauth_application, owner: user, name: OauthApplication::FIRST_PARTY_AGENT_APP_NAME)
      subscription = create(:resource_subscription, oauth_application: agent_app, user:)

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.deliverable_subscriptions).to be_empty
      expect(targets.undeliverable_subscriptions).to eq([subscription])
      expect(targets.post_urls).to be_empty
    end

    it "does not report a flagged Store Agent subscription as undeliverable" do
      agent_app = create(:oauth_application, owner: user, name: OauthApplication::FIRST_PARTY_AGENT_APP_NAME, is_first_party_agent_app: true)
      create(:resource_subscription, oauth_application: agent_app, user:)

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.deliverable_subscriptions).to be_empty
      expect(targets.undeliverable_subscriptions).to be_empty
    end

    it "includes the seller's own notification endpoint in post_urls without a subscription" do
      user.update!(notification_endpoint: "https://example.com/hook")

      targets = user.ping_notification_targets(ResourceSubscription::SALE_RESOURCE_NAME)

      expect(targets.post_urls).to match_array([["https://example.com/hook", user.notification_content_type]])
      expect(targets.undeliverable_subscriptions).to be_empty
    end
  end
end
