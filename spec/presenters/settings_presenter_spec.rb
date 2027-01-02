# frozen_string_literal: true

require "spec_helper"

describe SettingsPresenter do
  let(:product) do
    create(:product, purchasing_power_parity_disabled: true, user: create(:named_seller, purchasing_power_parity_limit: 60))
  end
  let(:seller) { product.user }
  let(:user) { seller }
  let(:pundit_user) { SellerContext.new(user:, seller:) }
  let(:presenter) { described_class.new(pundit_user:) }

  describe "#pages" do
    context "with owner as logged in user" do
      it "returns correct pages" do
        expect(presenter.pages).to eq(
          %w(main team payments billing password social_connections third_party_analytics advanced)
        )
      end

      context "when there is at least one alive OAuth app" do
        before do
          create("doorkeeper/access_token", resource_owner_id: seller.id, scopes: "creator_api")
        end

        it "includes authorized_applications page" do
          expect(presenter.pages).to include("authorized_applications")
        end
      end
    end

    context "with user as admin for owner" do
      let(:user) { create(:user) }

      before do
        create(:team_membership, user:, seller:, role: TeamMembership::ROLE_ADMIN)
      end

      it "returns correct pages" do
        expect(presenter.pages).to eq(
          %w(main team payments third_party_analytics advanced)
        )
      end
    end

    [TeamMembership::ROLE_ACCOUNTANT, TeamMembership::ROLE_MARKETING, TeamMembership::ROLE_SUPPORT].each do |role|
      context "with user as #{role} for owner" do
        let(:user) { create(:user) }

        before do
          create(:team_membership, user:, seller:, role:)
        end

        it "returns correct pages" do
          expect(presenter.pages).to eq(
            %w(team)
          )
        end
      end
    end
  end

  describe "#main_props" do
    it "returns correct props" do
      expect(presenter.main_props).to eq(
        settings_pages: presenter.pages,
        is_form_disabled: false,
        invalidate_active_sessions: true,
        ios_app_store_url: IOS_APP_STORE_URL,
        android_app_store_url: ANDROID_APP_STORE_URL,
        timezones: ActiveSupport::TimeZone.all.map { |tz| { name: tz.name, offset: tz.formatted_offset } },
        currencies: CURRENCY_CHOICES.map { |k, v| { name: v[:display_format], code: k } },
        user: {
          email: seller.form_email,
          username: "seller",
          support_email: seller.support_email,
          locale: seller.locale,
          timezone: seller.timezone,
          currency_type: seller.currency_type,
          has_unconfirmed_email: false,
          compliance_country: nil,
          purchasing_power_parity_enabled: false,
          purchasing_power_parity_limit: 60,
          purchasing_power_parity_payment_verification_disabled: false,
          products: [{ id: product.external_id, name: product.name }],
          purchasing_power_parity_excluded_product_ids: [product.external_id],
          enable_payment_email: true,
          enable_payment_push_notification: true,
          enable_recurring_subscription_charge_email: false,
          enable_recurring_subscription_charge_push_notification: false,
          enable_free_downloads_email: true,
          enable_free_downloads_push_notification: true,
          announcement_notification_enabled: true,
          feature_announcements: { subscribed: false, version: 0 },
          disable_comments_email: false,
          disable_reviews_email: false,
          disable_review_reminders: false,
          review_reminder_message: "",
          disable_buyer_refund_requests: false,
          hide_gumroad_app_links: false,
          show_nsfw_products: false,
          disable_affiliate_requests: false,
          product_level_support_emails: [],
          seller_refund_policy: {
            editable: true,
            refund_policy_enforced: false,
            allowed_refund_periods_in_days: [
              {
                key: 0,
                value: "No refunds allowed"
              },
              {
                key: 7,
                value: "7-day money back guarantee"
              },
              {
                key: 14,
                value: "14-day money back guarantee"
              },
              {
                key: 30,
                value: "30-day money back guarantee"
              },
              {
                key: 183,
                value: "6-month money back guarantee"
              }
            ],
            max_refund_period_in_days: 30,
            fine_print: nil,
            fine_print_enabled: false
          }
        }
      )
    end

    context "when a refund policy is enforced on the seller's account" do
      before { seller.update!(refund_policy_enforced: true) }

      it "excludes the 'No refunds allowed' option" do
        allowed_periods = presenter.main_props[:user][:seller_refund_policy][:allowed_refund_periods_in_days]

        expect(allowed_periods.map { _1[:key] }).to eq([7, 14, 30, 183])
      end

      it "exposes the enforcement so the UI can explain it" do
        expect(presenter.main_props[:user][:seller_refund_policy][:refund_policy_enforced]).to eq(true)
      end

      it "marks the refund policy section as not editable while the policy is enforced" do
        expect(presenter.main_props[:user][:seller_refund_policy][:editable]).to eq(false)
      end

      context "when the seller_refund_policy_disabled_for_all feature flag is on" do
        before do
          Feature.activate(:seller_refund_policy_disabled_for_all)
          seller.update!(refund_policy_enabled: false)
        end

        it "keeps the refund policy section not editable" do
          expect(presenter.main_props[:user][:seller_refund_policy][:editable]).to eq(false)
        end
      end
    end

    context "when the seller_refund_policy_disabled_for_all feature flag is on and no refund policy is enforced" do
      before { Feature.activate(:seller_refund_policy_disabled_for_all) }

      it "marks the refund policy section as not editable" do
        expect(presenter.main_props[:user][:seller_refund_policy][:editable]).to eq(false)
      end
    end

    context "when support emails exist" do
      before { product.update!(support_email: "support@example.com") }

      it "includes product_level_support_emails in main_props" do
        expect(presenter.main_props[:user][:product_level_support_emails]).to contain_exactly(
          {
            email: "support@example.com",
            product_ids: [product.external_id]
          }
        )
      end
    end

    context "when user has unconfirmed email" do
      before do
        seller.update!(unconfirmed_email: "john@example.com")
      end

      it "returns `user.has_unconfirmed_email` as true" do
        expect(presenter.main_props[:user][:has_unconfirmed_email]).to be(true)
      end

      it "returns the pending address, so that saving the form keeps the change" do
        expect(presenter.main_props[:user][:email]).to eq("john@example.com")
      end
    end

    context "when user does not have a persisted username" do
      before do
        seller.update_column(:username, nil)
      end

      it "returns an empty username" do
        expect(presenter.main_props[:user][:username]).to eq("")
      end
    end

    context "when comments are disabled" do
      before do
        seller.update!(disable_comments_email: true)
      end

      it "returns `user.disable_comments_email` as true" do
        expect(presenter.main_props[:user][:disable_comments_email]).to be(true)
      end
    end
  end

  describe "#application_props" do
    let(:app) do
      create(
        :oauth_application,
        name: "Test",
        redirect_uri: "https://example.com/test",
        uid: "uid-1234",
        secret: "secret-123"
      )
    end

    it "returns the correct data" do
      expect(presenter.application_props(app)).to eq(
        {
          settings_pages: presenter.pages,
          application: {
            id: app.external_id,
            name: "Test",
            redirect_uri: "https://example.com/test",
            icon_url: app.icon_url,
            uid: "uid-1234",
            secret: "secret-123",
          }
        })
    end
  end

  describe "#advanced_props" do
    let!(:custom_domain) { create(:custom_domain, user: seller, domain: "example.com") }

    context "when custom domain is unverified" do
      before do
        allow(CustomDomainVerificationService).to receive(:new).and_return(double(process: true))
        seller.update!(notification_endpoint: "https://example.org")
        seller.create_ping_signing_setting!(secret: "abc123")
      end

      it "returns correct props" do
        expect(presenter.advanced_props).to eq({
                                                 settings_pages: presenter.pages,
                                                 user_id: ObfuscateIds.encrypt(seller.id),
                                                 notification_endpoint: "https://example.org",
                                                 ping_signing_secret: "abc123",
                                                 blocked_customer_emails: "",
                                                 custom_domain_name: "example.com",
                                                 embedded_checkout_sites: nil,
                                                 custom_domain_verification_status: { message: "example.com domain is correctly configured!", success: true },
                                                 applications: [],
                                                 allow_deactivation: true,
                                                 formatted_balance_to_forfeit_on_account_deletion: nil,
                                                 recent_ping_deliveries: [],
                                               })
      end
    end

    it "returns the websites that can show the checkout when the seller has the framed checkout" do
      Feature.activate_user(:embedded_checkout, seller)
      seller.update!(embedded_checkout_sites: %w[https://example.com https://example.org])

      expect(presenter.advanced_props[:embedded_checkout_sites]).to eq("https://example.com\nhttps://example.org")
    end

    context "when custom domain is verified" do
      before do
        custom_domain.mark_verified!
        create(:blocked_customer_object, seller:, object_value: "test1@example.com", blocked_at: Time.current)
        create(:blocked_customer_object, seller:, object_value: "test2@example.net", blocked_at: Time.current)
      end

      it "returns correct props" do
        expect(presenter.advanced_props).to eq({
                                                 settings_pages: presenter.pages,
                                                 user_id: ObfuscateIds.encrypt(seller.id),
                                                 notification_endpoint: "",
                                                 ping_signing_secret: nil,
                                                 blocked_customer_emails: "test1@example.com\ntest2@example.net",
                                                 custom_domain_name: "example.com",
                                                 embedded_checkout_sites: nil,
                                                 custom_domain_verification_status: nil,
                                                 applications: [],
                                                 allow_deactivation: true,
                                                 formatted_balance_to_forfeit_on_account_deletion: nil,
                                                 recent_ping_deliveries: [],
                                               })
      end
    end

    context "when user has unpaid balances" do
      before do
        @balance = create(:balance, user: seller, state: :unpaid, amount_cents: 25_00)
      end

      it "returns correct props" do
        expect(presenter.advanced_props).to eq({
                                                 settings_pages: presenter.pages,
                                                 user_id: ObfuscateIds.encrypt(seller.id),
                                                 notification_endpoint: "",
                                                 ping_signing_secret: nil,
                                                 blocked_customer_emails: "",
                                                 custom_domain_name: "example.com",
                                                 embedded_checkout_sites: nil,
                                                 custom_domain_verification_status: { message: "Domain verification failed. Please make sure you have correctly configured the DNS record for example.com.", success: false },
                                                 applications: [],
                                                 allow_deactivation: true,
                                                 formatted_balance_to_forfeit_on_account_deletion: Money.new(2500, :usd).format(no_cents_if_whole: true),
                                                 recent_ping_deliveries: [],
                                               })
      end
    end

    context "when the seller has ping deliveries" do
      let!(:ping_delivery) do
        purchase = create(:free_purchase, seller:, link: create(:product, user: seller))
        create(:ping_delivery, user: seller, purchase:)
      end

      it "returns the most recent deliveries for that seller" do
        expect(presenter.advanced_props[:recent_ping_deliveries]).to eq([
                                                                          {
                                                                            id: ping_delivery.id,
                                                                            resource_name: "sale",
                                                                            sale_id: ping_delivery.purchase.external_id_numeric.to_s,
                                                                            subscription_id: nil,
                                                                            post_url: "https://example.com/hook",
                                                                            attempt: 1,
                                                                            outcome: "HTTP 200",
                                                                            succeeded: true,
                                                                            created_at: ping_delivery.created_at.as_json,
                                                                          },
                                                                        ])
      end
    end
  end

  describe "#third_party_analytics_props" do
    let!(:third_party_analytic) { create(:third_party_analytic, user: seller) }

    it "returns the correct props" do
      expect(presenter.third_party_analytics_props).to eq(
        disable_third_party_analytics: false,
        google_analytics_id: "",
        facebook_pixel_id: "",
        tiktok_pixel_id: "",
        skip_free_sale_analytics: false,
        facebook_meta_tag: "",
        google_meta_tag: "",
        enable_verify_domain_third_party_services: false,
        snippets: [{
          id: third_party_analytic.external_id,
          name: third_party_analytic.name,
          location: third_party_analytic.location,
          code: third_party_analytic.analytics_code,
          product: third_party_analytic.link.unique_permalink,
        }]
      )
    end

    context "when attributes are set" do
      let(:seller_options) do
        {
          disable_third_party_analytics: true,
          google_analytics_id: "G-123456789-1",
          facebook_pixel_id: "1234567899",
          tiktok_pixel_id: "CFH83AJC77UUUGLE2TJG",
          skip_free_sale_analytics: true,
          facebook_meta_tag: '<meta name="facebook-domain-verification" content="y5fgkbh7x91y5tnt6yt3sttk" />',
          google_meta_tag: '<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />',
          enable_verify_domain_third_party_services: true,
        }
      end

      let(:snippets) do
        [{
          id: third_party_analytic.external_id,
          name: third_party_analytic.name,
          location: third_party_analytic.location,
          code: third_party_analytic.analytics_code,
          product: third_party_analytic.link.unique_permalink,
        }]
      end

      before do
        seller.update!(seller_options)
      end

      it "returns correct values for props" do
        expect(presenter.third_party_analytics_props).to eq(
          seller_options.merge(snippets:)
        )
      end
    end
  end

  describe "#meta_conversions_props" do
    it "returns nil when the feature is off for the seller" do
      seller.create_meta_conversions_setting!(access_token: "token")

      expect(presenter.meta_conversions_props).to be_nil
    end

    context "when the feature is on for the seller" do
      before { Feature.activate_user(:meta_conversions_api, seller) }

      it "reports that no token is saved" do
        expect(presenter.meta_conversions_props).to eq(token_saved: false, token_rejected_at: nil)
      end

      it "reports a saved token and its rejection time without the token" do
        rejected_at = Time.utc(2026, 1, 2, 3, 4, 5)
        seller.create_meta_conversions_setting!(access_token: "token", token_rejected_at: rejected_at)

        expect(presenter.meta_conversions_props).to eq(token_saved: true, token_rejected_at: rejected_at)
      end
    end
  end

  describe "#password_props" do
    let(:settings_pages) { %w(main team payments billing password social_connections third_party_analytics advanced) }

    context "when seller is registered using a social provider" do
      before do
        seller.update!(provider: "facebook")
      end

      it "returns the correct props" do
        expect(presenter.password_props).to eq(require_old_password: false, settings_pages:, authenticator_app_enabled: false, passkeys: [])
      end
    end

    context "when seller is registered using email" do
      it "returns the correct props" do
        expect(presenter.password_props).to eq(require_old_password: true, settings_pages:, authenticator_app_enabled: false, passkeys: [])
      end
    end

    context "with passkeys" do
      it "returns the seller's passkeys ordered by creation date" do
        older = create(:webauthn_credential, user: seller, nickname: "Laptop", created_at: 2.days.ago, last_used_at: 1.hour.ago)
        newer = create(:webauthn_credential, user: seller, nickname: "Phone", created_at: 1.day.ago, last_used_at: nil)

        expect(presenter.password_props[:passkeys]).to eq([
                                                            { id: older.external_id, nickname: "Laptop", created_at: older.created_at.iso8601, last_used_at: older.last_used_at.iso8601 },
                                                            { id: newer.external_id, nickname: "Phone", created_at: newer.created_at.iso8601, last_used_at: nil },
                                                          ])
      end
    end
  end

  describe "#social_connections_props" do
    it "reports X connected from the current link rather than a manually entered handle" do
      seller.update!(twitter_handle: "example_creator")
      expect(presenter.social_connections_props[:twitter_connected]).to eq(false)
      expect(presenter.social_connections_props[:twitter_handle]).to eq("example_creator")

      seller.update!(twitter_user_id: "example-social-id")
      expect(presenter.social_connections_props[:twitter_connected]).to eq(true)
    end

    # A read-only token reads as connected, so the row would show a healthy connection with no
    # reason for the Reconnect it offers.
    it "reports a missing X write permission while an action is still blocked on it" do
      expect(presenter.social_connections_props[:twitter_write_permission_missing]).to eq(false)

      create(:marketing_action, user: seller, link: create(:product, user: seller),
                                error_code: Marketing::Action::X_WRITE_PERMISSION_MISSING)

      expect(described_class.new(pundit_user:).social_connections_props[:twitter_write_permission_missing]).to eq(true)
    end

    it "stops reporting a missing X write permission once the action closes" do
      create(:marketing_action, user: seller, link: create(:product, user: seller), status: "posted",
                                error_code: Marketing::Action::X_WRITE_PERMISSION_MISSING)

      expect(presenter.social_connections_props[:twitter_write_permission_missing]).to eq(false)
    end

    it "includes the YouTube handle only when connected" do
      expect(presenter.social_connections_props[:youtube_connected]).to eq(false)
      create(:user_youtube_identity, user: seller, channel_id: "UC123", handle: "googledevelopers")
      seller.reload
      props = described_class.new(pundit_user:).social_connections_props
      expect(props[:youtube_connected]).to eq(true)
      expect(props[:youtube_handle]).to eq("googledevelopers")
    end

    it "reports Instagram connected from the live identity, not a dormant verification row" do
      create(:social_connect_verification, user: seller, platform: "instagram", uid: "17841400000000000", handle: "oldhandle")
      seller.reload
      props = described_class.new(pundit_user:).social_connections_props
      expect(props[:instagram_connected]).to eq(false)
      expect(props[:instagram_handle]).to be_nil

      create(:user_instagram_identity, user: seller, instagram_user_id: "17841400000000000", handle: "gumroad")
      seller.reload
      props = described_class.new(pundit_user:).social_connections_props
      expect(props[:instagram_connected]).to eq(true)
      expect(props[:instagram_handle]).to eq("gumroad")
    end

    it "reports TikTok connected from the live identity" do
      expect(presenter.social_connections_props[:tiktok_connected]).to eq(false)
      create(:user_tiktok_identity, user: seller, tiktok_open_id: "open-123", handle: "gumroad")
      seller.reload
      props = described_class.new(pundit_user:).social_connections_props
      expect(props[:tiktok_connected]).to eq(true)
      expect(props[:tiktok_handle]).to eq("gumroad")
    end
  end

  describe "#authorized_applications_props" do
    context "when some applications have no access grants" do
      let(:oauth_application1) { create(:oauth_application, owner: seller) }
      let!(:oauth_application2) { create(:oauth_application, owner: seller) }

      before do
        oauth_application1.get_or_generate_access_token
        @access_grant = oauth_application1.access_grants.find_by!(resource_owner_id: seller.id)
      end

      it "returns props with only applications which have access grants" do
        expect(presenter.authorized_applications_props).to eq({
                                                                authorized_applications: [{
                                                                  name: oauth_application1.name,
                                                                  icon_url: oauth_application1.icon_url,
                                                                  is_own_app: true,
                                                                  first_authorized_at: @access_grant.created_at.iso8601,
                                                                  scopes: oauth_application1.scopes,
                                                                  id: oauth_application1.external_id,
                                                                }],
                                                                settings_pages: %w(main team payments billing authorized_applications password social_connections third_party_analytics advanced),
                                                              })
      end
    end

    context "when seller is not the owner of the application" do
      let(:oauth_application1) { create(:oauth_application) }

      before do
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application1, scopes: Doorkeeper.configuration.public_scopes.join(" "))
        @access_grant = Doorkeeper::AccessGrant.create!(application_id: oauth_application1.id, resource_owner_id: seller.id, redirect_uri: oauth_application1.redirect_uri,
                                                        expires_in: 1.day.from_now, scopes: Doorkeeper.configuration.public_scopes.join(" "))
      end
      it "returns props with is_own_app set to false" do
        expect(presenter.authorized_applications_props).to eq({
                                                                authorized_applications: [{
                                                                  name: oauth_application1.name,
                                                                  icon_url: oauth_application1.icon_url,
                                                                  is_own_app: false,
                                                                  first_authorized_at: @access_grant.created_at.iso8601,
                                                                  scopes: oauth_application1.scopes,
                                                                  id: oauth_application1.external_id,
                                                                }],
                                                                settings_pages: %w(main team payments billing authorized_applications password social_connections third_party_analytics advanced),
                                                              })
      end
    end

    it "returns authorized applications ordered by first_authorized_at" do
      oauth_application1 = create(:oauth_application, owner: seller)
      oauth_application2 = create(:oauth_application, owner: seller)
      oauth_application1.get_or_generate_access_token
      oauth_application2.get_or_generate_access_token

      access_grant1 = Doorkeeper::AccessGrant.create!(application_id: oauth_application1.id, resource_owner_id: seller.id, redirect_uri: oauth_application1.redirect_uri,
                                                      expires_in: 1.day.from_now, scopes: Doorkeeper.configuration.public_scopes.join(" "))

      access_grant2 = Doorkeeper::AccessGrant.create!(application_id: oauth_application2.id, resource_owner_id: seller.id, redirect_uri: oauth_application2.redirect_uri,
                                                      expires_in: 1.day.from_now, scopes: Doorkeeper.configuration.public_scopes.join(" "))

      access_grant1.update!(created_at: 1.day.ago)
      access_grant2.update!(created_at: 2.days.ago)

      expect(presenter.authorized_applications_props).to eq({
                                                              authorized_applications: [{
                                                                name: oauth_application2.name,
                                                                icon_url: oauth_application2.icon_url,
                                                                is_own_app: true,
                                                                first_authorized_at: access_grant2.created_at.iso8601,
                                                                scopes: oauth_application2.scopes,
                                                                id: oauth_application2.external_id,
                                                              }, {
                                                                name: oauth_application1.name,
                                                                icon_url: oauth_application1.icon_url,
                                                                is_own_app: true,
                                                                first_authorized_at: access_grant1.created_at.iso8601,
                                                                scopes: oauth_application1.scopes,
                                                                id: oauth_application1.external_id,
                                                              }],
                                                              settings_pages: %w(main team payments billing authorized_applications password social_connections third_party_analytics advanced),
                                                            })
    end

    context "when the seller re-authorized with a different scope set than their first grant" do
      let(:oauth_application) { create(:oauth_application, owner: seller) }

      before do
        # Order matters: the narrow grant must be the earliest one, which is what the page used to
        # render. A device-flow re-authorization mints a second grant rather than widening the first.
        @narrow_grant = Doorkeeper::AccessGrant.create!(application_id: oauth_application.id, resource_owner_id: seller.id,
                                                        redirect_uri: oauth_application.redirect_uri,
                                                        expires_in: 1.day.from_now, scopes: "view_profile")
        @narrow_grant.update!(created_at: 2.days.ago)
        Doorkeeper::AccessGrant.create!(application_id: oauth_application.id, resource_owner_id: seller.id,
                                        redirect_uri: oauth_application.redirect_uri,
                                        expires_in: 1.day.from_now, scopes: "account view_payouts refund_sales")
      end

      it "renders what the live tokens can reach, not the earliest grant's scopes" do
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application,
                                          scopes: "account view_payouts refund_sales")

        application = presenter.authorized_applications_props[:authorized_applications].sole

        expect(application[:scopes].to_a).to match_array(%w[account view_payouts refund_sales])
        expect(application[:first_authorized_at]).to eq(@narrow_grant.created_at.iso8601)
      end

      it "unions the scopes across every live token" do
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application, scopes: "view_profile")
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application, scopes: "account view_payouts")

        expect(presenter.authorized_applications_props[:authorized_applications].sole[:scopes].to_a)
          .to match_array(%w[view_profile account view_payouts])
      end

      it "ignores revoked tokens" do
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application, scopes: "view_profile")
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application,
                                          scopes: "account refund_sales", revoked_at: 1.hour.ago)

        expect(presenter.authorized_applications_props[:authorized_applications].sole[:scopes].to_a).to eq(%w[view_profile])
      end

      it "ignores another seller's tokens on the same application" do
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application, scopes: "view_profile")
        create("doorkeeper/access_token", resource_owner_id: create(:user).id, application: oauth_application, scopes: "account refund_sales")

        expect(presenter.authorized_applications_props[:authorized_applications].sole[:scopes].to_a).to eq(%w[view_profile])
      end

      it "ignores an expired token, which can reach nothing" do
        create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application, scopes: "view_profile")
        expired = create("doorkeeper/access_token", resource_owner_id: seller.id, application: oauth_application,
                                                    scopes: "account refund_sales", expires_in: 1.hour)
        # The factory stamps created_at itself, so age it afterwards — a token created now with any
        # positive expires_in is still live.
        expired.update_columns(created_at: 1.day.ago)

        expect(presenter.authorized_applications_props[:authorized_applications].sole[:scopes].to_a).to eq(%w[view_profile])
      end
    end

    # A per-application scope lookup grows with the seller's integrations, and the scopes have to
    # stay right per application while batched — a single shared union would leak one app's
    # capabilities onto another.
    it "reads every application's live scopes in one token query" do
      applications = Array.new(3) { create(:oauth_application, owner: create(:user)) }
      applications.each_with_index do |application, index|
        Doorkeeper::AccessGrant.create!(application_id: application.id, resource_owner_id: seller.id,
                                        redirect_uri: application.redirect_uri,
                                        expires_in: 1.day.from_now, scopes: "view_profile")
        create("doorkeeper/access_token", resource_owner_id: seller.id, application:,
                                          scopes: index.zero? ? "account refund_sales" : "view_payouts")
      end

      # Match on the select list, not any mention: `authorized_for` picks applications with a token
      # subquery, so a `FROM oauth_access_tokens` check counts that too and can never reach 1.
      token_queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_, _, _, _, payload|
        token_queries << payload[:sql] if payload[:sql].start_with?("SELECT `oauth_access_tokens`") && payload[:name] != "SCHEMA"
      end
      props = begin
        presenter.authorized_applications_props
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(token_queries.size).to eq(1), token_queries.join("\n")
      expect(props[:authorized_applications].map { |application| application[:scopes].to_a.sort })
        .to contain_exactly(%w[account refund_sales], %w[view_payouts], %w[view_payouts])
    end

    # The page indexes SCOPE_DESCRIPTIONS by scope, so a scope Doorkeeper allows but the component's
    # Scope union omits shows an empty bullet in Authorized Applications. Adding a scope to
    # doorkeeper.rb has to touch Index.tsx.
    it "cannot emit a scope the settings page has no description for" do
      scope_union = File.read(Rails.root.join("app/javascript/pages/Settings/AuthorizedApplications/Index.tsx"))
                        .split("type Scope =").second.split(";").first.scan(/"([a-z_]+)"/).flatten

      configured = Doorkeeper.configuration.scopes.to_a
      expect(configured - scope_union).to be_empty, "Doorkeeper scopes missing from Index.tsx's Scope union: #{(configured - scope_union).join(', ')}"
    end
  end

  describe "#payments_props" do
    before do
      seller.update(payment_address: "")

      @base_props = {
        settings_pages: presenter.pages,
        is_form_disabled: false,
        should_show_country_modal: true,
        buyer_local_currency_enabled: false,
        disable_buyer_local_currency: false,
        buyer_currency_charging_enabled: false,
        disable_buyer_currency_rounding: false,
        buyer_currency_clean_prices_enabled: false,
        aus_backtax_details: {
          show_au_backtax_prompt: false,
          total_amount_to_au: "$0.00",
          au_backtax_amount: "$0.00",
          opt_in_date: nil,
          credit_creation_date: Date.today.next_month.beginning_of_month.strftime("%B %-d, %Y"),
          opted_in_to_au_backtax: false,
          legal_entity_name: "",
          are_au_backtaxes_paid: false,
          au_backtaxes_paid_date: nil,
        },
        stripe_connect: {
          has_connected_stripe: false,
          stripe_connect_account_id: nil,
          stripe_connect_routing_active: false,
          blocks_managed_account: false,
          show_account_details: false,
          stripe_disconnect_allowed: true,
          supported_countries_help_text: "This feature is available in <a href='https://stripe.com/en-in/global'>all countries where Stripe operates</a>, except India, Indonesia, Malaysia, Mexico, Philippines, and Thailand.",
        },
        countries: Compliance::Countries.for_select_for_seller_compliance.to_h,
        person_countries: Compliance::Countries.for_select.to_h,
        representative_countries: Compliance::Countries.for_select_for_business_representative.to_h,
        ip_country_code: nil,
        bank_account_details: {
          show_bank_account: false,
          show_paypal: true,
          card_data_handling_mode: "stripejs.0",
          is_a_card: false,
          card: nil,
          routing_number: nil,
          account_number_visual: nil,
          bank_account: nil,
        },
        paypal_address: nil,
        paypal_connect_email: nil,
        fee_info: {
          merchant_account_fee_info: {
            summary: "Your fees depend on how buyers find your product:",
            items: [
              { label: "Direct sales", value: "10% + 50¢ Gumroad fee + 2.9% + 30¢ processing fee" },
              { label: "Discover sales", value: "30%, processing fee included" },
            ],
          },
          connect_account_fee_info: {
            summary: "Your fees depend on how buyers find your product:",
            items: [
              { label: "Direct sales", value: "10% + 50¢ Gumroad fee" },
              { label: "Discover sales", value: "30% Gumroad fee" },
            ],
          },
        },
        user: {
          country_supports_native_payouts: false,
          no_payout_rail_in_country: false,
          country_supports_iban: false,
          country_code: nil,
          payout_currency: nil,
          is_from_europe: false,
          need_full_ssn: false,
          individual_tax_id_needed_countries: [Compliance::Countries::USA.alpha2,
                                               Compliance::Countries::CAN.alpha2,
                                               Compliance::Countries::HKG.alpha2,
                                               Compliance::Countries::SGP.alpha2,
                                               Compliance::Countries::ARE.alpha2,
                                               Compliance::Countries::MEX.alpha2,
                                               Compliance::Countries::BGD.alpha2,
                                               Compliance::Countries::MOZ.alpha2,
                                               Compliance::Countries::URY.alpha2,
                                               Compliance::Countries::ARG.alpha2,
                                               Compliance::Countries::PER.alpha2,
                                               Compliance::Countries::CRI.alpha2,
                                               Compliance::Countries::CHL.alpha2,
                                               Compliance::Countries::COL.alpha2,
                                               Compliance::Countries::GTM.alpha2,
                                               Compliance::Countries::DOM.alpha2,
                                               Compliance::Countries::BOL.alpha2,
                                               Compliance::Countries::KAZ.alpha2,
                                               Compliance::Countries::PRY.alpha2,
                                               Compliance::Countries::PAK.alpha2],
          individual_tax_id_entered: false,
          individual_tax_id_last_four: nil,
          individual_tax_id_is_last_four: false,
          has_outstanding_full_ssn_requirement: false,
          has_outstanding_identity_document_requirement: false,
          has_outstanding_nationality_requirement: false,
          has_outstanding_state_requirement: false,
          has_outstanding_business_state_requirement: false,
          business_tax_id_entered: false,
          business_tax_id_last_four: nil,
          requires_credit_card: false,
          is_charged_paypal_payout_fee: true,
          joined_at: seller.created_at.iso8601,
        },
        compliance_info: {
          is_business: false,
          business_name: nil,
          business_name_kanji: nil,
          business_name_kana: nil,
          business_type: nil,
          business_street_address: nil,
          business_building_number: nil,
          business_building_number_kana: nil,
          business_street_address_kanji: nil,
          business_street_address_kana: nil,
          business_city: nil,
          business_city_kana: nil,
          business_state: nil,
          business_country: nil,
          business_zip_code: nil,
          business_phone: nil,
          job_title: nil,
          first_name: nil,
          last_name: nil,
          first_name_kanji: nil,
          last_name_kanji: nil,
          first_name_kana: nil,
          last_name_kana: nil,
          street_address: nil,
          building_number: nil,
          building_number_kana: nil,
          street_address_kanji: nil,
          street_address_kana: nil,
          city: nil,
          city_kana: nil,
          state: nil,
          country: nil,
          zip_code: nil,
          phone: nil,
          nationality: nil,
          dob_month: 0,
          dob_day: 0,
          dob_year: 0,
        },
        min_dob_year: Date.today.year - UserComplianceInfo::MINIMUM_DATE_OF_BIRTH_AGE,
        us_business_types: UserComplianceInfo::BusinessTypes::BUSINESS_TYPES_US.map { |code, name| { code:, name: } },
        uae_business_types: UserComplianceInfo::BusinessTypes::BUSINESS_TYPES_UAE.map { |code, name| { code:, name: } },
        india_business_types: UserComplianceInfo::BusinessTypes::BUSINESS_TYPES_INDIA.map { |code, name| { code:, name: } },
        canada_business_types: UserComplianceInfo::BusinessTypes::BUSINESS_TYPES_CANADA.map { |code, name| { code:, name: } },
        states: {
          us: Compliance::Countries.subdivisions_for_select(Compliance::Countries::USA.alpha2).map { |code, name| { code:, name: } },
          ca: Compliance::Countries.subdivisions_for_select(Compliance::Countries::CAN.alpha2).map { |code, name| { code:, name: } },
          au: Compliance::Countries.subdivisions_for_select(Compliance::Countries::AUS.alpha2).map { |code, name| { code:, name: } },
          mx: Compliance::Countries.subdivisions_for_select(Compliance::Countries::MEX.alpha2).map { |code, name| { code:, name: } },
          ae: Compliance::Countries.subdivisions_for_select(Compliance::Countries::ARE.alpha2).map { |code, name| { code:, name: } },
          ir: Compliance::Countries.subdivisions_for_select(Compliance::Countries::IRL.alpha2).map { |code, name| { code:, name: } },
          br: Compliance::Countries.subdivisions_for_select(Compliance::Countries::BRA.alpha2).map { |code, name| { code:, name: } },
          jp: Compliance::Countries.japan_prefectures_for_select,
        },
        saved_card: nil,
        formatted_balance_to_forfeit_on_country_change: nil,
        formatted_balance_to_forfeit_on_payout_method_change: nil,
        paypal_switch_loses_bank_rail: false,
        account_status: {
          show_section: false,
          is_suspended: false,
          suspension_reason: nil,
          compliance_actions: [],
          needs_id_upload: false,
          gumroad_status: nil,
          social_connections_for_review: nil,
          stripe_rejected: false,
          stripe_rejected_balance_status: nil,
          stripe_rejected_formatted_balance: nil,
          stripe_rejected_payout_date: nil,
        },
        payouts_paused_internally: false,
        automatic_payout_hold: nil,
        chargeback_rate_warning: nil,
        payouts_paused_by: nil,
        payouts_paused_by_user: false,
        payout_threshold_cents: Payouts::MIN_AMOUNT_CENTS,
        minimum_payout_threshold_cents: Payouts::MIN_AMOUNT_CENTS,
        payout_country_name: nil,
        payout_frequency: User::PayoutSchedule::WEEKLY,
        payout_frequency_daily_supported: false,
        instant_payout_fee_percent: StripePayoutProcessor::INSTANT_PAYOUT_FEE_PERCENT,
        can_manage_beneficial_owners: false,
        legal_guardian: { required: false, unsupported: false, blocking_payouts: false, guardian: nil },
      }
    end

    it "returns correct props for a seller who has no compliance info or payout method" do
      expect(presenter.payments_props).to eq(@base_props)
    end

    # The seller sees the clean prices toggle when they turn local currency back on, before a save.
    it "says that clean prices are on for a seller who turned local currency off" do
      [:buyer_local_currency, Checkout::BuyerCurrencyEligibility::FEATURE_NAME, Checkout::PagePrice::FEATURE_NAME].each do |flag|
        Feature.activate_user(flag, seller)
      end
      seller.update!(disable_buyer_local_currency: true)

      expect(presenter.payments_props).to include(
        disable_buyer_local_currency: true,
        buyer_currency_clean_prices_enabled: true,
      )
    end

    it "excludes Puerto Rico but keeps the other US outlying areas in the seller compliance country dropdown" do
      countries = presenter.payments_props[:countries]
      expect(countries).not_to have_key("PR")
      %w[AS GU MP UM VI].each do |territory|
        expect(countries).to have_key(territory), "expected #{territory} to remain selectable but it was excluded"
      end
      expect(countries).to have_key("US")
    end

    it "excludes the French overseas departments from the compliance dropdown but keeps them for people's countries" do
      props = presenter.payments_props
      %w[GF GP MQ YT MF].each do |code|
        expect(props[:countries]).not_to have_key(code)
        expect(props[:person_countries]).to have_key(code)
        expect(props[:representative_countries]).to have_key(code)
      end
      expect(props[:countries]).to include("FR", "RE")
      expect(props[:representative_countries]).not_to have_key("PR")
    end

    it "names a Stripe-restricted country even though it is omitted from the dropdown" do
      create(:user_compliance_info, user: seller, country: "Syria")

      props = presenter.payments_props
      expect(props[:countries]).not_to have_key("SY")
      expect(props[:payout_country_name]).to eq("Syrian Arab Republic")
    end

    it "shows the AU backtax prompt when the creator owes more than $100 and the creator has received an email" do
      seller.update!(au_backtax_owed_cents: 100_01)
      create(:australia_backtax_email_info, user: seller)

      expect(presenter.payments_props).to eq(@base_props.merge!({
                                                                  aus_backtax_details: @base_props[:aus_backtax_details].merge({
                                                                                                                                 show_au_backtax_prompt: true,
                                                                                                                                 au_backtax_amount: "$100.01"
                                                                                                                               }),
                                                                }))
    end

    it "does not show the AU backtax prompt when the creator owes less than $100" do
      seller.update!(au_backtax_owed_cents: 99_00)
      create(:australia_backtax_email_info, user: seller)

      expect(presenter.payments_props).to eq(@base_props.merge!({
                                                                  aus_backtax_details: @base_props[:aus_backtax_details].merge({
                                                                                                                                 show_au_backtax_prompt: false,
                                                                                                                                 au_backtax_amount: "$99.00"
                                                                                                                               }),
                                                                }))
    end

    context "when seller is from the US" do
      before do
        @user_compliance_info = create(:user_compliance_info, user: seller)

        @user_details = @base_props[:user].merge({
                                                   country_supports_native_payouts: true,
                                                   country_code: "US",
                                                   payout_currency: "usd",
                                                   individual_tax_id_needed_countries: [Compliance::Countries::USA.alpha2,
                                                                                        Compliance::Countries::CAN.alpha2,
                                                                                        Compliance::Countries::HKG.alpha2,
                                                                                        Compliance::Countries::SGP.alpha2,
                                                                                        Compliance::Countries::ARE.alpha2,
                                                                                        Compliance::Countries::MEX.alpha2,
                                                                                        Compliance::Countries::BGD.alpha2,
                                                                                        Compliance::Countries::MOZ.alpha2,
                                                                                        Compliance::Countries::URY.alpha2,
                                                                                        Compliance::Countries::ARG.alpha2,
                                                                                        Compliance::Countries::PER.alpha2,
                                                                                        Compliance::Countries::CRI.alpha2,
                                                                                        Compliance::Countries::CHL.alpha2,
                                                                                        Compliance::Countries::COL.alpha2,
                                                                                        Compliance::Countries::GTM.alpha2,
                                                                                        Compliance::Countries::DOM.alpha2,
                                                                                        Compliance::Countries::BOL.alpha2,
                                                                                        Compliance::Countries::KAZ.alpha2,
                                                                                        Compliance::Countries::PRY.alpha2,
                                                                                        Compliance::Countries::PAK.alpha2],
                                                   individual_tax_id_entered: true,
                                                   individual_tax_id_last_four: "0000",
                                                   individual_tax_id_is_last_four: false,
                                                 })

        @compliance_info_details = @base_props[:compliance_info].merge({
                                                                         first_name: @user_compliance_info.first_name,
                                                                         last_name: @user_compliance_info.last_name,
                                                                         street_address: @user_compliance_info.street_address,
                                                                         city: @user_compliance_info.city,
                                                                         state: @user_compliance_info.state,
                                                                         country: @user_compliance_info.country_code,
                                                                         business_country: @user_compliance_info.country_code,
                                                                         zip_code: @user_compliance_info.zip_code,
                                                                         phone: @user_compliance_info.phone,
                                                                         nationality: @user_compliance_info.nationality,
                                                                         dob_day: @user_compliance_info.birthday.day,
                                                                         dob_month: @user_compliance_info.birthday.month,
                                                                         dob_year: @user_compliance_info.birthday.year
                                                                       })

        @base_us_props = @base_props.merge({
                                             should_show_country_modal: false,
                                             user: @user_details,
                                             compliance_info: @compliance_info_details,
                                             bank_account_details: @base_props[:bank_account_details].merge({
                                                                                                              show_bank_account: true,
                                                                                                              show_paypal: false,
                                                                                                            }),
                                             aus_backtax_details: @base_props[:aus_backtax_details].merge({
                                                                                                            legal_entity_name: @user_compliance_info.first_and_last_name,
                                                                                                          }),
                                             payout_country_name: "United States",
                                           })
      end

      it "returns correct props when seller does not have a payout method" do
        expect(presenter.payments_props).to eq(@base_us_props)
      end

      it "includes the suspension reason when the seller is suspended for a policy violation" do
        seller.flag_for_tos_violation!(author_name: "test", bulk: true)
        seller.suspend_for_tos_violation!(author_name: "test", bulk: true)

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       account_status: @base_us_props[:account_status].merge(
                                                                         show_section: true,
                                                                         is_suspended: true,
                                                                         suspension_reason: "Your account has been suspended for a policy violation.",
                                                                       ),
                                                                     }))
      end

      it "includes the suspension reason when the seller is suspended for fraud" do
        seller.flag_for_fraud!(author_name: "test")
        seller.suspend_for_fraud!(author_name: "test")

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       account_status: @base_us_props[:account_status].merge(
                                                                         show_section: true,
                                                                         is_suspended: true,
                                                                         suspension_reason: "Your account has been suspended due to fraudulent activity.",
                                                                       ),
                                                                     }))
      end

      it "returns correct props when seller has a bank account" do
        active_bank_account = create(:ach_account, user: seller)
        seller.mark_compliant!(author_name: "ContentModeration")

        bank_account_details = @base_us_props[:bank_account_details].merge({
                                                                             show_bank_account: true,
                                                                             show_paypal: false,
                                                                             routing_number: active_bank_account.routing_number,
                                                                             account_number_visual: active_bank_account.account_number_visual,
                                                                             bank_account: {
                                                                               account_holder_full_name: active_bank_account.account_holder_full_name,
                                                                             },
                                                                           })

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       bank_account_details:,
                                                                     }))
      end

      it "returns correct props when seller has a Stripe Connect account" do
        stripe_connect_account = create(:merchant_account_stripe_connect, user: seller)

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       stripe_connect: {
                                                                         has_connected_stripe: true,
                                                                         stripe_connect_account_id: stripe_connect_account.charge_processor_merchant_id,
                                                                         stripe_connect_routing_active: false,
                                                                         blocks_managed_account: true,
                                                                         show_account_details: false,
                                                                         stripe_disconnect_allowed: true,
                                                                         supported_countries_help_text: "This feature is available in <a href='https://stripe.com/en-in/global'>all countries where Stripe operates</a>, except India, Indonesia, Malaysia, Mexico, Philippines, and Thailand.",
                                                                       },
                                                                     }))
      end

      it "stops a non-routing Stripe Connect account from blocking a managed account once the rollout is on for the seller" do
        create(:merchant_account_stripe_connect, user: seller)
        Feature.activate_user(User::FeatureStatus::MANAGED_ACCOUNT_BESIDE_INACTIVE_CONNECT_FEATURE, seller)

        expect(presenter.payments_props[:stripe_connect]).to include(
          has_connected_stripe: true,
          stripe_connect_routing_active: false,
          blocks_managed_account: false,
        )
      end

      describe "showing the account details beside a Stripe Connect account" do
        subject(:show_account_details) { presenter.payments_props[:stripe_connect][:show_account_details] }

        it "is on when the connected account is in Australia" do
          create(:merchant_account_stripe_connect, user: seller, country: "AU")

          expect(show_account_details).to be(true)
        end

        it "is on when the seller's personal country is Australia" do
          create(:merchant_account_stripe_connect, user: seller, country: "US")
          seller.alive_user_compliance_info.mark_deleted!
          create(:user_compliance_info, user: seller, country: "Australia")

          expect(show_account_details).to be(true)
        end

        it "is on when the seller's business country is Australia" do
          create(:merchant_account_stripe_connect, user: seller, country: "US")
          seller.alive_user_compliance_info.mark_deleted!
          create(:user_compliance_info_business, user: seller, business_country: "Australia")

          expect(show_account_details).to be(true)
        end

        it "is off when nothing points to Australia" do
          create(:merchant_account_stripe_connect, user: seller, country: "US")

          expect(show_account_details).to be(false)
        end

        it "is off without a connected account" do
          seller.alive_user_compliance_info.mark_deleted!
          create(:user_compliance_info, user: seller, country: "Australia")

          expect(show_account_details).to be(false)
        end
      end

      it "includes Stripe verification requests if applicable" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID,
                                              verification_error: { code: "verification_failed_keyed_identity" })

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       user: @base_us_props[:user].merge(
                                                                         need_full_ssn: true,
                                                                         has_outstanding_full_ssn_requirement: true,
                                                                         has_outstanding_identity_document_requirement: true,
                                                                       ),
                                                                       account_status: @base_us_props[:account_status].merge(
                                                                         show_section: true,
                                                                         compliance_actions: [{ message: "Complete pending verification requirements via Stripe", href: "/settings/payments/remediation" }],
                                                                         needs_id_upload: true,
                                                                       ),
                                                                     }))
      end

      it "asks only for SSN last-4 once a past full-SSN request was provided" do
        create(:merchant_account, user: seller)
        request = create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        request.mark_provided!

        expect(presenter.payments_props[:user][:need_full_ssn]).to eq(false)
        expect(presenter.payments_props[:user][:has_outstanding_full_ssn_requirement]).to eq(false)
      end

      it "asks only for SSN last-4 when Stripe's open request is itself partial" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID,
                                              only_needs_field_to_be_partially_provided: true)

        expect(presenter.payments_props[:user][:need_full_ssn]).to eq(false)
      end

      it "surfaces a Stripe postal-code rejection as a compliance action while payout setup is blocked" do
        # Regression coverage for gumroad-private#1247: Stripe rejects the postal code
        # asynchronously after the settings save, so without this banner the seller sees a
        # successful save and retries blindly.
        seller.add_payout_note(content: "#{StripeMerchantAccountManager::POSTAL_CODE_FAILURE_NOTE_PREFIX}: postal_code_invalid — Invalid NL postal code")

        account_status = presenter.payments_props[:account_status]
        expect(account_status[:show_section]).to eq(true)
        expect(account_status[:compliance_actions]).to contain_exactly(
          hash_including(message: a_string_matching(/couldn't verify the postal code you entered for United States/), href: nil)
        )
      end

      it "does not surface the postal-code rejection once a Stripe account exists" do
        create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_postal_note_test")
        seller.add_payout_note(content: "#{StripeMerchantAccountManager::POSTAL_CODE_FAILURE_NOTE_PREFIX}: postal_code_invalid — Invalid NL postal code")

        expect(presenter.payments_props[:account_status][:compliance_actions]).to eq([])
      end

      it "does not surface a postal-code rejection whose breadcrumb note was cleared" do
        # The note is soft-deleted when a later account creation succeeds or the seller
        # saves a corrected address, so a deleted note means the block is resolved.
        note = seller.add_payout_note(content: "#{StripeMerchantAccountManager::POSTAL_CODE_FAILURE_NOTE_PREFIX}: postal_code_invalid — Invalid NL postal code")
        note.update!(deleted_at: Time.current)

        account_status = presenter.payments_props[:account_status]
        expect(account_status[:compliance_actions]).to eq([])
        expect(account_status[:show_section]).to eq(false)
      end

      it "does not surface a postal-code rejection that predates the seller's latest compliance-info save" do
        # If the seller corrects their address and the next account-creation attempt fails
        # for an unrelated reason, the old note stays alive (it's only cleared on success).
        # The rejection is stale — it belongs to the pre-correction address — so the banner
        # must not blame the corrected postal code.
        note = seller.add_payout_note(content: "#{StripeMerchantAccountManager::POSTAL_CODE_FAILURE_NOTE_PREFIX}: postal_code_invalid — Invalid NL postal code")
        note.update!(created_at: 1.day.ago)
        seller.alive_user_compliance_info.dup_and_save! do |info|
          info.zip_code = "94104"
          info.skip_stripe_job_on_create = true
        end

        account_status = presenter.payments_props[:account_status]
        expect(account_status[:compliance_actions]).to eq([])
        expect(account_status[:show_section]).to eq(false)
      end

      describe "Stripe intervention with no local compliance request" do
        # gumroad-private#1751: a Stripe intervention puts a requirement in
        # past_due without creating a UserComplianceInfoRequest, so the seller
        # saw a "payouts paused" banner with no way to act on it for five weeks.
        before do
          create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_intervention_test")
          seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
        end

        it "offers the remediation link even though no compliance request exists" do
          expect(seller.user_compliance_info_requests.requested).to be_empty

          expect(presenter.payments_props[:account_status][:compliance_actions]).to contain_exactly(
            { message: "Complete pending verification requirements via Stripe", href: "/settings/payments/remediation" }
          )
        end

        it "does not offer it when the pause came from an admin rather than Stripe" do
          seller.update!(payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN)

          expect(presenter.payments_props[:account_status][:compliance_actions]).to eq([])
        end

        it "does not offer it when the seller paused their own payouts" do
          seller.update!(payouts_paused_internally: false, payouts_paused_by: nil, payouts_paused_by_user: true)

          expect(presenter.payments_props[:account_status][:compliance_actions]).to eq([])
        end
      end

      describe "bank-account rejection banner" do
        let(:bank_note_content) { "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: invalid_bank_account — Bank code unrecognized" }

        it "asks the seller to re-save details while automated retries are still running" do
          create(:ach_account, user: seller)
          seller.add_payout_note(content: bank_note_content)

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:show_section]).to eq(true)
          expect(account_status[:compliance_actions]).to contain_exactly(
            hash_including(message: a_string_matching(/re-check it once a week for up to #{RetryStripeRejectedPayoutSetupsJob::RETRY_WINDOW_WEEKS} weeks/o), href: nil)
          )
        end

        it "mirrors the retries-exhausted email once the loop gives up, rather than blaming the account" do
          # give_up! is the common producer of this branch and sets abandoned_at with NO
          # abandoned_reason. It also counts transient failures toward the cap, so exhaustion is
          # not evidence the details are wrong — the banner must not contradict the email.
          create(:ach_account, user: seller)
          note = seller.add_payout_note(content: bank_note_content)
          note.json_data["abandoned_at"] = Time.current.iso8601
          note.save!

          expect(presenter.payments_props[:account_status][:compliance_actions]).to contain_exactly(
            hash_including(message: a_string_matching(/still hasn't been able to verify it.*contact support/m), href: nil)
          )
        end

        it "quotes back the refused values on a directory miss so the seller knows what to check" do
          rejected = create(:uzbekistan_bank_account, user: seller, bank_code: "JSCLUZ22XXX", branch_code: "00401")
          note = seller.add_payout_note(content: bank_note_content)
          note.json_data["stripe_error_message"] = "We couldn't find the bank for that bank/branch code"
          note.json_data["bank_account_id"] = rejected.id
          note.save!

          message = presenter.payments_props[:account_status][:compliance_actions].first[:message]
          expect(message).to include("bank code JSCLUZ22XXX and branch code 00401")
          expect(message).to include("check both")
          expect(message).not_to include("branch code is the half")
        end

        it "does not quote values for an unstamped note that may describe a replaced row" do
          # A note written before we stamped bank_account_id reaches the banner through the
          # selector's timestamp fallback, so it can outlive the row it was about. Nothing here can
          # tell whether the active codes are the ones Stripe refused, so quote neither.
          rejected = create(:uzbekistan_bank_account, user: seller, bank_code: "JSCLUZ22XXX", branch_code: "00401")
          rejected.mark_deleted!
          create(:uzbekistan_bank_account, user: seller, bank_code: "KACHUZ22XXX", branch_code: "01158")
          note = seller.add_payout_note(content: bank_note_content)
          note.json_data["stripe_error_message"] = "We couldn't find the bank for that bank/branch code"
          note.save!

          message = presenter.payments_props[:account_status][:compliance_actions].first[:message]
          expect(message).to include("couldn't verify the bank account you entered")
          expect(message).not_to include("KACHUZ22XXX")
          expect(message).not_to include("JSCLUZ22XXX")
          expect(message).not_to include("check both")
        end

        it "does not quote values for a rejection that is not a directory miss" do
          create(:uzbekistan_bank_account, user: seller, bank_code: "JSCLUZ22XXX", branch_code: "00401")
          seller.add_payout_note(content: bank_note_content)

          message = presenter.payments_props[:account_status][:compliance_actions].first[:message]
          expect(message).to_not include("JSCLUZ22XXX")
        end

        it "tells a block-listed seller their details were fine, not to re-check them" do
          # Asked BEFORE the terminal branch: both ask for a different account, but only this copy
          # says the details were correct, which is what kept the gumroad-private#1476 seller
          # re-saving a valid account for three months.
          create(:ach_account, user: seller)
          note = seller.add_payout_note(content: bank_note_content)
          note.json_data["stripe_error_message"] = "You cannot use this external account because it is on your block list."
          note.save!

          messages = presenter.payments_props[:account_status][:compliance_actions].map { _1[:message] }
          expect(messages).to contain_exactly(a_string_matching(/there's nothing wrong with the details you entered/))
          expect(messages.first).to match(/add a different bank account/)
          expect(messages.first).to_not match(/re-check it once a week|double-check your account and bank code/)
        end

        it "stays silent for a seller paid through their own connected Stripe account" do
          # Connecting Stripe does not delete the bank row, and nothing clears the note either:
          # bank notes are only soft-deleted by a successful managed-account sync, which never
          # runs while Connect is active. Without the explicit check the banner is permanent.
          create(:ach_account, user: seller)
          create(:merchant_account_stripe_connect, user: seller)
          seller.update!(check_merchant_account_is_linked: true)
          expect(seller.has_stripe_account_connected?).to be true
          seller.add_payout_note(content: bank_note_content)

          expect(presenter.payments_props[:account_status][:compliance_actions]).to eq([])
        end

        it "stays silent for a seller who left bank payouts, so the banner can't outlive the account it blames" do
          # Switching to PayPal deletes the BankAccount row and nothing soft-deletes the note,
          # so defaulting to "show" would nag a seller whose payouts already work.
          seller.add_payout_note(content: bank_note_content)

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:compliance_actions]).to eq([])
          expect(account_status[:show_section]).to eq(false)
        end

        it "ignores a rejection that predates the bank account currently on file" do
          # Re-entering details creates a NEW BankAccount row, so an older note describes
          # details the seller has already replaced.
          note = seller.add_payout_note(content: bank_note_content)
          note.update!(created_at: 2.days.ago)
          create(:ach_account, user: seller)

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:compliance_actions]).to eq([])
          expect(account_status[:show_section]).to eq(false)
        end

        it "surfaces the rejection when the seller already has a managed Stripe account" do
          # The common producer is update_bank_account on an existing managed account, which
          # leaves stripe_account present while payouts stay broken — gating on a missing account
          # hid the banner from exactly the sellers who hit this path.
          create(:ach_account, user: seller)
          create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_bank_note_test")
          seller.add_payout_note(content: bank_note_content)

          expect(presenter.payments_props[:account_status][:compliance_actions]).to contain_exactly(
            hash_including(message: a_string_matching(/couldn't verify the bank account you entered/), href: nil)
          )
        end

        it "stays silent when the retries stopped for something the seller can't fix by re-saving" do
          # A platform-level block, or a move off Stripe payouts, abandons the note with a reason
          # this banner has no copy for. Falling through to the exhausted-retries wording would
          # tell the seller to check details that were never the problem.
          create(:ach_account, user: seller)
          note = seller.add_payout_note(content: bank_note_content)
          note.json_data["abandoned_at"] = Time.current.iso8601
          note.json_data["abandoned_reason"] = RetryStripeRejectedPayoutSetupForSellerJob::ABANDONED_REASON_ACCOUNT_BLOCKED
          note.save!

          expect(presenter.payments_props[:account_status][:compliance_actions]).to eq([])
        end

        it "yields to the terminal-rejection banner, which already says the account is finished" do
          create(:ach_account, user: seller)
          merchant_account = create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_bank_note_rejected", stripe_disabled_reason: "rejected.listed")
          create(:balance, user: seller, merchant_account:, amount_cents: 50)
          seller.add_payout_note(content: bank_note_content)

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:stripe_rejected]).to eq(true)
          expect(account_status[:compliance_actions]).to eq([])
        end

        it "does not surface a bank rejection whose breadcrumb note was cleared by a successful sync" do
          create(:ach_account, user: seller)
          note = seller.add_payout_note(content: bank_note_content)
          note.update!(deleted_at: Time.current)

          expect(presenter.payments_props[:account_status][:compliance_actions]).to eq([])
        end

        it "surfaces a terminal bank rejection and tells the seller to use a different account" do
          # Stripe can refuse the account the seller saved (payouts to it have failed before) after
          # the settings page has already reported a clean save, so without this banner the seller
          # has no way to learn that waiting and re-entering the same account are both dead ends.
          create(:ach_account, user: seller)
          seller.add_payout_note(content: "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: bank_account_unusable — This bank account can't be used because previous payments or payouts failed.")

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:show_section]).to eq(true)
          expect(account_status[:compliance_actions]).to contain_exactly(
            hash_including(message: a_string_matching(/add a different bank account/), href: nil)
          )
          expect(account_status[:compliance_actions].first[:message]).not_to match(/re-check/)
        end

        it "tells a seller whose bank code was mistyped to correct it rather than wait" do
          create(:ach_account, user: seller)
          seller.add_payout_note(content: "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: routing_number_invalid — Invalid routing number for PK.")

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:compliance_actions]).to contain_exactly(
            hash_including(message: a_string_matching(/re-save them\. Waiting won't clear this one/), href: nil)
          )
        end

        it "keeps the wait-and-re-check wording for a bank the partner simply doesn't know yet" do
          create(:ach_account, user: seller)
          seller.add_payout_note(content: "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: unknown — We couldn't find the bank for that BIC")

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:compliance_actions]).to contain_exactly(
            hash_including(message: a_string_matching(/automatically re-check/), href: nil)
          )
        end

        it "surfaces a bank rejection recorded against a seller who already has a Stripe account" do
          # update_bank_account requires a live Stripe account, so a rejection hit while CHANGING
          # banks always lands on a seller who has one. Suppressing the banner here (as the postal
          # one is suppressed) would hide it from exactly that population, whose payouts keep going
          # to the external account Stripe still holds.
          create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_bank_note_test")
          create(:ach_account, user: seller)
          seller.add_payout_note(content: "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: bank_account_unusable — This bank account can't be used because previous payments or payouts failed.")

          expect(presenter.payments_props[:account_status][:compliance_actions]).to contain_exactly(
            hash_including(message: a_string_matching(/add a different bank account/), href: nil)
          )
        end

        it "does not surface a bank rejection that predates the bank account the seller now has saved" do
          # Entering different bank details creates a NEW BankAccount row, so a note older than that
          # row describes details the seller has already replaced and must not be blamed.
          note = seller.add_payout_note(content: "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: bank_account_unusable — This bank account can't be used because previous payments or payouts failed.")
          note.update!(created_at: 1.day.ago)
          create(:ach_account, user: seller)

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:compliance_actions]).to eq([])
          expect(account_status[:show_section]).to eq(false)
        end

        it "blames the bank row Stripe actually rejected, not whichever row is active when the note lands" do
          # update_bank_account makes network calls, so a seller can save replacement details before
          # the rejection for the previous row is written. The stale note is then NEWER than the new
          # row and would win on timestamp alone, showing the old account's terminal "use a different
          # account" guidance for details Stripe has not objected to.
          rejected_account = create(:ach_account, user: seller)
          stale_note = seller.add_payout_note(content: "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: bank_account_unusable — This bank account can't be used because previous payments or payouts failed.")
          stale_note.json_data["bank_account_id"] = rejected_account.id
          stale_note.save!
          rejected_account.mark_deleted!

          current_account = create(:ach_account, user: seller)
          stale_note.update!(created_at: current_account.created_at + 1.minute)

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:compliance_actions]).to eq([])
          expect(account_status[:show_section]).to eq(false)
        end

        it "does not demand a bank fix from a seller who has moved to PayPal payouts" do
          # Switching to PayPal soft-deletes the bank row, and bank-sync notes are only cleared on a
          # SUCCESSFUL sync, so the note stays alive forever. Without the no-bank-account guard this
          # seller (whose payouts work fine) would see a permanent banner telling them to fix a bank
          # account they deliberately removed. That is precisely the seller the terminal-rejection
          # email steers to PayPal when they have no second bank account to offer.
          bank_account = create(:ach_account, user: seller)
          seller.add_payout_note(content: "#{StripeMerchantAccountManager::BANK_SYNC_FAILURE_NOTE_PREFIX}: bank_account_unusable — This bank account can't be used because previous payments or payouts failed.")
          bank_account.mark_deleted!
          seller.update!(payment_address: "payouts@example.com")

          account_status = presenter.payments_props[:account_status]
          expect(account_status[:compliance_actions]).to eq([])
          expect(account_status[:show_section]).to eq(false)
        end
      end

      describe "a saved IBAN that belongs to someone else" do
        let!(:bank_account) { create(:azerbaijan_bank_account, user: seller) }

        before { bank_account.update_column(:account_number, "AZ03NABZ01350100000000002944") }

        it "asks the seller for the IBAN of their own account" do
          account_status = presenter.payments_props[:account_status]

          expect(account_status[:show_section]).to eq(true)
          expect(account_status[:compliance_actions]).to eq(
            [{ message: "The IBAN you saved belongs to someone else, such as a bank or company, so we can't send your payouts to it. Enter the IBAN of a bank account in your name.", href: nil }]
          )
        end

        it "stays quiet for a seller who is paid through their own Stripe account" do
          seller.update!(check_merchant_account_is_linked: true)
          create(:merchant_account_stripe_connect, user: seller)

          expect(presenter.payments_props[:account_status][:compliance_actions]).to eq([])
        end
      end

      it "flags the Stripe account as rejected and hides the remediation link when the rejection is terminal" do
        merchant_account = create(:merchant_account, user: seller, stripe_disabled_reason: "rejected.listed")
        create(:balance, user: seller, merchant_account:, amount_cents: 50)

        expect(presenter.payments_props[:account_status]).to eq(@base_us_props[:account_status].merge(
          show_section: true,
          compliance_actions: [],
          stripe_rejected: true,
          stripe_rejected_balance_status: "too_small",
          stripe_rejected_formatted_balance: "$0.50",
        ))
      end

      it "treats a rejected account with an open verification request as appealable, keeping the remediation link instead of the banner" do
        # e.g. Japan `rejected.listed` collision: Stripe marks the account
        # rejected but still has a live identity-document request open.
        merchant_account = create(:merchant_account, user: seller, stripe_disabled_reason: "rejected.listed")
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        create(:balance, user: seller, merchant_account:, amount_cents: 50)

        account_status = presenter.payments_props[:account_status]
        expect(account_status[:stripe_rejected]).to eq(false)
        expect(account_status[:stripe_rejected_balance_status]).to be_nil
        expect(account_status[:compliance_actions]).to include(
          hash_including(href: Rails.application.routes.url_helpers.remediation_settings_payments_path)
        )
      end

      it "reports no balance status when a rejected account has nothing left to pay out" do
        create(:merchant_account, user: seller, stripe_disabled_reason: "rejected.listed")

        expect(presenter.payments_props[:account_status][:stripe_rejected]).to eq(true)
        expect(presenter.payments_props[:account_status][:stripe_rejected_balance_status]).to be_nil
      end

      it "reports the auto-payout balance status when a rejected account holds a payable balance" do
        merchant_account = create(:merchant_account, user: seller, stripe_disabled_reason: "rejected.listed")
        create(:balance, user: seller, merchant_account:, amount_cents: 68_17)

        account_status = presenter.payments_props[:account_status]
        expect(account_status[:stripe_rejected_balance_status]).to eq("auto_payout")
        expect(account_status[:stripe_rejected_formatted_balance]).to eq("$68.17")
        expect(account_status[:stripe_rejected_payout_date]).to eq(seller.next_payout_date.strftime("%B %-d, %Y"))
      end

      it "reports the stripe-hold balance status when Stripe paused payouts on the rejected account" do
        merchant_account = create(:merchant_account, user: seller, stripe_disabled_reason: "rejected.listed")
        create(:balance, user: seller, merchant_account:, amount_cents: 68_17)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)

        expect(presenter.payments_props[:account_status][:stripe_rejected_balance_status]).to eq("stripe_hold")
      end

      it "reports the generic held balance status when payouts are paused by admin (not Stripe)" do
        merchant_account = create(:merchant_account, user: seller, stripe_disabled_reason: "rejected.listed")
        create(:balance, user: seller, merchant_account:, amount_cents: 68_17)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN)

        expect(presenter.payments_props[:account_status][:stripe_rejected_balance_status]).to eq("held")
      end

      it "reports the generic held balance status when the seller paused their own payouts" do
        merchant_account = create(:merchant_account, user: seller, stripe_disabled_reason: "rejected.listed")
        create(:balance, user: seller, merchant_account:, amount_cents: 68_17)
        seller.update!(payouts_paused_by_user: true)

        expect(presenter.payments_props[:account_status][:stripe_rejected_balance_status]).to eq("held")
      end

      it "keeps the under review status alongside Stripe verification requirements" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        seller.put_on_probation!(author_name: "test")

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       user: @base_us_props[:user].merge(has_outstanding_identity_document_requirement: true),
                                                                       account_status: @base_us_props[:account_status].merge(
                                                                         show_section: true,
                                                                         compliance_actions: [{ message: "Complete pending verification requirements via Stripe", href: "/settings/payments/remediation" }],
                                                                         needs_id_upload: true,
                                                                         gumroad_status: "Your account is under review and payouts are on hold until it's resolved. We're reviewing it because our team is looking at activity on your account before releasing your payouts.",
                                                                         social_connections_for_review: [{ provider: "twitter", connected: false }],
                                                                       ),
                                                                     }))
      end

      it "keeps the admin pause source alongside Stripe verification requirements" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        seller.update!(payouts_paused_internally: true)

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       user: @base_us_props[:user].merge(has_outstanding_identity_document_requirement: true),
                                                                       payouts_paused_internally: true,
                                                                       payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN,
                                                                       account_status: @base_us_props[:account_status].merge(
                                                                         show_section: true,
                                                                         compliance_actions: [{ message: "Complete pending verification requirements via Stripe", href: "/settings/payments/remediation" }],
                                                                         needs_id_upload: true,
                                                                       ),
                                                                     }))
      end

      it "keeps both the under review status and admin pause source when Stripe verification is also required" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        seller.put_on_probation!(author_name: "test")
        seller.update!(payouts_paused_internally: true)

        expect(presenter.payments_props).to eq(@base_us_props.merge!({
                                                                       user: @base_us_props[:user].merge(has_outstanding_identity_document_requirement: true),
                                                                       payouts_paused_internally: true,
                                                                       payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN,
                                                                       account_status: @base_us_props[:account_status].merge(
                                                                         show_section: true,
                                                                         compliance_actions: [{ message: "Complete pending verification requirements via Stripe", href: "/settings/payments/remediation" }],
                                                                         needs_id_upload: true,
                                                                         gumroad_status: "Your account is under review and payouts are on hold until it's resolved. We're reviewing it because our team is looking at activity on your account before releasing your payouts.",
                                                                         social_connections_for_review: [{ provider: "twitter", connected: false }],
                                                                       ),
                                                                     }))
      end

      it "sets needs_id_upload to true when document-type compliance requests exist" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)

        expect(presenter.payments_props[:account_status][:needs_id_upload]).to eq(true)
      end

      it "sets needs_id_upload to true for each document-type field" do
        create(:merchant_account, user: seller)
        [
          UserComplianceInfoFields::Individual::PASSPORT,
          UserComplianceInfoFields::Individual::VISA,
          UserComplianceInfoFields::Individual::STRIPE_ENHANCED_IDENTITY_VERIFICATION,
        ].each do |field|
          user = create(:user)
          create(:merchant_account, user:)
          create(:user_compliance_info_request, user:, field_needed: field)
          presenter = SettingsPresenter.new(pundit_user: SellerContext.new(user:, seller: user))
          expect(presenter.payments_props[:account_status][:needs_id_upload]).to eq(true), "expected needs_id_upload to be true for #{field}"
        end
      end

      it "sets needs_id_upload to false when only non-document-type compliance requests exist" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::FIRST_NAME)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::Address::STREET)

        expect(presenter.payments_props[:account_status][:needs_id_upload]).to eq(false)
      end

      it "sets needs_id_upload to false for additional document requests" do
        create(:merchant_account, user: seller)
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_ADDITIONAL_DOCUMENT_ID)

        expect(presenter.payments_props[:account_status][:needs_id_upload]).to eq(false)
      end
    end

    context "when the seller is a business with a different personal and business country" do
      it "returns payout_currency based on the business country, not the personal country" do
        create(:user_compliance_info_business, user: seller, country: "United States", business_country: "Canada")

        expect(presenter.payments_props[:user][:payout_currency]).to eq("cad")
      end
    end

    context "when the seller has a non-US business_tax_id with trailing letters" do
      it "exposes the last four characters of the stored value, preserving letters" do
        create(:user_compliance_info_business, user: seller, country: "Ireland", business_country: "Ireland", business_tax_id: "3490731JH")

        expect(presenter.payments_props[:user][:business_tax_id_last_four]).to eq("31JH")
      end
    end

    context "when a stored tax ID contains Unicode whitespace (legacy rows saved before write-time normalization)" do
      it "serializes payments_props to JSON and exposes the last four digits" do
        # Tax IDs come back BINARY from their binary columns; a trailing multi-byte character
        # like U+202F used to get cut in half by the byte-based [-4..] slice, producing
        # invalid UTF-8 that crashed JSON serialization and 500ed /settings/payments.
        create(:user_compliance_info_business, user: seller, country: "France", business_country: "France", business_tax_id: "912\u202F904\u202F331", individual_tax_id: "12\u202F345\u202F678")

        props = presenter.payments_props
        expect(props[:user][:business_tax_id_last_four]).to eq("4331")
        expect(props[:user][:individual_tax_id_last_four]).to eq("5678")
        expect { JSON.generate(props) }.not_to raise_error
      end
    end

    describe "individual_tax_id_is_last_four" do
      it "is true when only the last four digits of the SSN are on file" do
        create(:user_compliance_info, user: seller, individual_tax_id: "1234")

        expect(presenter.payments_props[:user][:individual_tax_id_is_last_four]).to be(true)
      end

      it "is true when a formatted last-four value decrypts to four digits" do
        create(:user_compliance_info, user: seller, individual_tax_id: " 12 34 ")

        expect(presenter.payments_props[:user][:individual_tax_id_is_last_four]).to be(true)
      end

      it "is false when the full nine-digit SSN is on file" do
        create(:user_compliance_info, user: seller, individual_tax_id: "123-45-6789")

        expect(presenter.payments_props[:user][:individual_tax_id_is_last_four]).to be(false)
      end

      it "is false when no tax ID is on file" do
        create(:user_compliance_info, user: seller, individual_tax_id: nil)

        expect(presenter.payments_props[:user][:individual_tax_id_is_last_four]).to be(false)
      end
    end

    describe "has_outstanding_full_ssn_requirement" do
      before { create(:user_compliance_info, user: seller, individual_tax_id: "1234") }

      it "is true when a full TAX_ID request is outstanding" do
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID)

        expect(presenter.payments_props[:user][:has_outstanding_full_ssn_requirement]).to be(true)
      end

      it "is false when the only TAX_ID request is partial (ssn_last_4)" do
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID,
                                              only_needs_field_to_be_partially_provided: true)

        expect(presenter.payments_props[:user][:has_outstanding_full_ssn_requirement]).to be(false)
      end

      it "is false when the full TAX_ID request was already provided (e.g. cleared via document upload)" do
        request = create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        request.mark_provided!

        expect(presenter.payments_props[:user][:has_outstanding_full_ssn_requirement]).to be(false)
      end

      it "is false when no TAX_ID request exists" do
        expect(presenter.payments_props[:user][:has_outstanding_full_ssn_requirement]).to be(false)
      end
    end

    describe "has_outstanding_identity_document_requirement" do
      it "is true when Stripe's verification.document request is open" do
        create(:user_compliance_info_request, user: seller,
                                              field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)

        expect(presenter.payments_props[:user][:has_outstanding_identity_document_requirement]).to be(true)
      end

      it "is false once the document request was provided" do
        request = create(:user_compliance_info_request, user: seller,
                                                        field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        request.mark_provided!

        expect(presenter.payments_props[:user][:has_outstanding_identity_document_requirement]).to be(false)
      end

      it "is false when no document request exists" do
        expect(presenter.payments_props[:user][:has_outstanding_identity_document_requirement]).to be(false)
      end
    end

    describe "has_outstanding_nationality_requirement" do
      it "is true when Stripe's individual.nationality requirement is open" do
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::NATIONALITY)

        expect(presenter.payments_props[:user][:has_outstanding_nationality_requirement]).to be(true)
      end

      it "is true for an existing raw Stripe nationality request" do
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_NATIONALITY)

        expect(presenter.payments_props[:user][:has_outstanding_nationality_requirement]).to be(true)
      end

      it "is false when the nationality request was already provided" do
        request = create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::NATIONALITY)
        request.mark_provided!

        expect(presenter.payments_props[:user][:has_outstanding_nationality_requirement]).to be(false)
      end

      it "is false when no nationality request exists" do
        expect(presenter.payments_props[:user][:has_outstanding_nationality_requirement]).to be(false)
      end
    end

    describe "outstanding state requirements" do
      it "flags the individual state when Stripe's individual.address.state requirement is open" do
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::Address::STATE)

        expect(presenter.payments_props[:user]).to include(has_outstanding_state_requirement: true, has_outstanding_business_state_requirement: false)
      end

      it "flags the business state when Stripe's company.address.state requirement is open" do
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::LegalEntity::Address::STATE)

        expect(presenter.payments_props[:user]).to include(has_outstanding_state_requirement: false, has_outstanding_business_state_requirement: true)
      end

      it "flags neither once the state request was provided" do
        create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::Address::STATE).mark_provided!

        expect(presenter.payments_props[:user]).to include(has_outstanding_state_requirement: false, has_outstanding_business_state_requirement: false)
      end
    end

    context "when the seller is from Brazil" do
      before do
        @user_compliance_info = create(:user_compliance_info, user: seller, country: "Brazil")
      end

      it "returns 0% Gumroad fee in the connect account fee info" do
        expect(presenter.payments_props[:fee_info][:connect_account_fee_info]).to eq(summary: "You pay a 0% Gumroad fee on all sales.", items: [])
      end
    end

    context "when the seller has custom fee set" do
      before do
        seller.update!(custom_fee_per_thousand: 75)
      end

      it "returns custom Gumroad fee percent in the fee info" do
        fee_info = presenter.payments_props[:fee_info]
        expect(fee_info[:merchant_account_fee_info][:items].first).to eq(label: "Direct sales", value: "7.5% + 50¢ Gumroad fee + 2.9% + 30¢ processing fee")
        expect(fee_info[:connect_account_fee_info][:items].first).to eq(label: "Direct sales", value: "7.5% + 50¢ Gumroad fee")
      end
    end

    context "when payouts are paused internally" do
      before do
        seller.update!(payouts_paused_internally: true)
      end

      it "returns true for payouts_paused_internally" do
        expect(presenter.payments_props[:payouts_paused_internally]).to eq(true)
      end
    end

    context "when payouts are paused by the chargeback-rate check" do
      def pause_for_chargeback_rate!
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        seller.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )
      end

      it "flags the reserve as available, also when the seller has paused their own payouts" do
        pause_for_chargeback_rate!
        expect(presenter.payments_props[:automatic_payout_hold]).to eq({ reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25 })

        seller.update!(payouts_paused_by_user: true)
        expect(presenter.payments_props[:automatic_payout_hold]).to eq({ reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25 })
        expect(presenter.payments_props[:payouts_paused_by_user]).to eq(true)
      end

      it "names the chargeback hold while the reserve is switched off" do
        pause_for_chargeback_rate!
        allow(Feature).to receive(:active?).and_call_original
        allow(Feature).to receive(:active?).with(:disable_chargeback_rate_payout_reserve).and_return(true)

        expect(presenter.payments_props[:automatic_payout_hold]).to eq({ reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: nil })
      end

      it "does not flag other internal pauses" do
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        expect(presenter.payments_props[:automatic_payout_hold]).to be_nil

        seller.update!(payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN)
        expect(presenter.payments_props[:automatic_payout_hold]).to be_nil
      end
    end

    context "when the seller was warned that their chargeback rate is close to the limit" do
      it "gives the rate and the limit" do
        seller.comments.create!(
          content: "Warned by email: chargeback rate (1.3%)",
          comment_type: Comment::COMMENT_TYPE_NOTE,
          author_name: User::CHARGEBACK_RATE_WARNING_COMMENT_AUTHOR
        )
        allow(seller).to receive(:lost_chargebacks_for_payout_gate).and_return({ volume: "1.3%", count: "1.0%" })

        expect(presenter.payments_props[:chargeback_rate_warning]).to eq({ volume: "1.3%", window_days: 365, limit_percent: 1.5, reserve_percent: 25 })
      end
    end

    context "when payouts are paused by user" do
      before do
        seller.update!(payouts_paused_by_user: true)
      end

      it "returns true for payouts_paused_by_user" do
        expect(presenter.payments_props[:payouts_paused_by_user]).to eq(true)
      end
    end

    context "when seller has a payout threshold set" do
      before do
        seller.update!(payout_threshold_cents: 5000)
      end

      it "returns the payout threshold" do
        expect(presenter.payments_props[:payout_threshold_cents]).to eq(5000)
      end

      it "returns a number when the stored threshold is a string" do
        seller.update!(payout_threshold_cents: "5000")

        expect(presenter.payments_props[:payout_threshold_cents]).to eq(5000)
      end
    end

    context "when the seller's country has a local payout minimum" do
      before do
        Redis::Namespace.new(:currencies, redis: $redis).set("INR", "92.82")
        create(:user_compliance_info_empty, user: seller, country: "India")
        seller.update!(payout_threshold_cents: 100_00)
      end

      it "leaves the props alone while the flag is off" do
        expect(presenter.payments_props).to include(payout_threshold_cents: 100_00, minimum_payout_threshold_cents: 100_00)
        expect(presenter.payments_props).not_to have_key(:formatted_minimum_payout_threshold)
      end

      it "sends the local minimum, and not the $100 older saves stored" do
        Feature.activate_user(:local_payout_minimums, seller)

        expect(presenter.payments_props).to include(payout_threshold_cents: 10_00, minimum_payout_threshold_cents: 10_00, formatted_minimum_payout_threshold: "$10 (based on ₹1,000)")
      end
    end

    context "when seller is in a cross-border payout country with a stored threshold below the country minimum" do
      let!(:compliance_info) { create(:user_compliance_info_korea, user: seller) }

      before do
        seller.update!(payout_threshold_cents: 1000)
      end

      it "returns the stored payout threshold, not the effective minimum" do
        expect(seller.minimum_payout_amount_cents).to be > 1000
        expect(presenter.payments_props[:payout_threshold_cents]).to eq(1000)
      end
    end

    context "when seller has a quarterly payout frequency" do
      before do
        seller.update!(payout_frequency: User::PayoutSchedule::QUARTERLY)
      end

      it "returns the quarterly payout frequency" do
        expect(presenter.payments_props[:payout_frequency]).to eq(User::PayoutSchedule::QUARTERLY)
      end
    end

    context "when the seller can receive PayPal payouts" do
      it "returns true for show_paypal if country does not support bank payouts" do
        create(:user_compliance_info, user: seller, country: "Brazil")
        seller.update!(payment_address: nil)

        expect(presenter.payments_props[:bank_account_details][:show_paypal]).to eq(true)
      end

      it "returns true for show_paypal if seller already has a PayPal payment address setup" do
        create(:user_compliance_info, user: seller, country: "United States")
        seller.update!(payment_address: nil)
        expect(presenter.payments_props[:bank_account_details][:show_paypal]).to eq(false)

        seller.update!(payment_address: "payme@example.com")
        expect(presenter.payments_props[:bank_account_details][:show_paypal]).to eq(true)

        seller.update!(payment_address: "")
        expect(presenter.payments_props[:bank_account_details][:show_paypal]).to eq(false)
      end

      context "when the seller is paid through a connected PayPal account with no saved address" do
        before do
          create(:user_compliance_info, user: seller, country: "Norway")
          seller.update!(payment_address: "")
          create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L")
          allow_any_instance_of(MerchantAccount).to receive(:paypal_account_details).and_return({ "primary_email" => "connected@example.com" })
        end

        it "offers the PayPal form, filled with the address payouts go to" do
          expect(seller.native_payouts_supported?).to eq(true)

          props = presenter.payments_props
          expect(props[:bank_account_details][:show_paypal]).to eq(true)
          expect(props[:paypal_address]).to be_nil
          expect(props[:paypal_connect_email]).to eq("connected@example.com")
        end

        it "still renders the page when PayPal cannot be reached" do
          allow_any_instance_of(MerchantAccount).to receive(:paypal_account_details).and_raise(StandardError, "PayPal is down")
          expect(ErrorNotifier).to receive(:notify).with(instance_of(StandardError))

          props = presenter.payments_props
          expect(props[:paypal_connect_email]).to be_nil
          expect(props[:bank_account_details][:show_paypal]).to eq(true)
        end

        it "skips the PayPal lookup when the seller receives bank payouts" do
          create(:norway_bank_account, user: seller)
          expect_any_instance_of(MerchantAccount).not_to receive(:paypal_account_details)

          expect(presenter.payments_props[:paypal_connect_email]).to be_nil
        end

        it "shows the saved address once the seller sets their own" do
          seller.update!(payment_address: "payme@example.com")

          expect(presenter.payments_props).to include(paypal_address: "payme@example.com", paypal_connect_email: nil)
        end
      end

      it "returns true for show_paypal if user country is Egypt" do
        create(:user_compliance_info, user: seller, country: "Egypt")
        seller.update!(payment_address: nil)

        expect(presenter.payments_props[:bank_account_details][:show_paypal]).to eq(true)
      end

      it "returns true for show_paypal if user country is Kazakhstan" do
        create(:user_compliance_info, user: seller, country: "Kazakhstan")
        seller.update!(payment_address: nil)

        expect(presenter.payments_props[:bank_account_details][:show_paypal]).to eq(true)
      end
    end

    context "when seller's payouts are paused" do
      it "returns the payout pause source" do
        seller.update!(payouts_paused_internally: true)
        expect(presenter.payments_props[:payouts_paused_internally]).to be(true)
        expect(presenter.payments_props[:payouts_paused_by_user]).to be(false)
        expect(presenter.payments_props[:payouts_paused_by]).to eq(User::PAYOUT_PAUSE_SOURCE_ADMIN)

        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
        expect(presenter.payments_props[:payouts_paused_internally]).to be(true)
        expect(presenter.payments_props[:payouts_paused_by_user]).to be(false)
        expect(presenter.payments_props[:payouts_paused_by]).to eq(User::PAYOUT_PAUSE_SOURCE_STRIPE)

        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        expect(presenter.payments_props[:payouts_paused_by]).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        expect(presenter.payments_props[:payouts_paused_internally]).to be(true)
        expect(presenter.payments_props[:payouts_paused_by_user]).to be(false)

        seller.update!(payouts_paused_internally: false, payouts_paused_by_user: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_USER)
        expect(presenter.payments_props[:payouts_paused_by]).to eq(User::PAYOUT_PAUSE_SOURCE_USER)
        expect(presenter.payments_props[:payouts_paused_internally]).to be(false)
        expect(presenter.payments_props[:payouts_paused_by_user]).to be(true)

        seller.update!(payouts_paused_internally: false, payouts_paused_by_user: false, payouts_paused_by: nil)
        expect(presenter.payments_props[:payouts_paused_internally]).to be(false)
        expect(presenter.payments_props[:payouts_paused_by_user]).to be(false)
        expect(presenter.payments_props[:payouts_paused_by]).to eq(nil)
      end
    end

    it "masks a cross-border SEPA IBAN without the seller's country" do
      create(:user_compliance_info, user: seller, country: "Czechia")
      create(:czech_republic_bank_account, user: seller, account_number: "LT121000011101001000", account_number_last_four: "1000")

      expect(presenter.payments_props[:bank_account_details][:account_number_visual]).to eq("******1000")
    end
  end

  describe "#payments_props :can_manage_beneficial_owners gating" do
    before do
      create(:user_compliance_info_business, user: seller)
      create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_test_bo_gate")
    end

    it "exposes true for the owner of a business with a Gumroad-managed Stripe account" do
      expect(presenter.payments_props[:can_manage_beneficial_owners]).to be(true)
    end

    context "when the logged-in user is an admin for the seller" do
      let(:user) { create(:user) }

      before do
        create(:team_membership, user:, seller:, role: TeamMembership::ROLE_ADMIN)
      end

      it "exposes true because team admins can now manage payout settings, including beneficial owners" do
        expect(presenter.payments_props[:can_manage_beneficial_owners]).to be(true)
      end
    end

    context "when the logged-in user is a support team member for the seller" do
      let(:user) { create(:user) }

      before do
        create(:team_membership, user:, seller:, role: TeamMembership::ROLE_SUPPORT)
      end

      it "exposes false so the section is hidden from roles without :update? on payments" do
        expect(presenter.payments_props[:can_manage_beneficial_owners]).to be(false)
      end
    end
  end

  describe "#payments_props :legal_guardian" do
    # 15 today, derived rather than a literal date: a fixed birthday ages past 18 and every example
    # here would silently become an adult-seller example asserting nothing.
    let(:minor_birthday) { 15.years.ago.to_date }

    it "asks a US seller aged 13-17 for a guardian" do
      create(:user_compliance_info, user: seller, birthday: minor_birthday)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:required]).to be(true)
      expect(props[:unsupported]).to be(false)
      expect(props[:blocking_payouts]).to be(true)
      expect(props[:guardian]).to be_nil
    end

    it "reports a complete guardian as no longer blocking payouts" do
      guardian = create(:guardian, user: seller)
      create(:user_compliance_info, user: seller, birthday: minor_birthday, guardian:)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:required]).to be(true)
      expect(props[:blocking_payouts]).to be(false)
      expect(props[:guardian][:id]).to eq(guardian.external_id)
      expect(props[:guardian][:has_completed_info]).to be(true)
    end

    it "still blocks payouts when the guardian on file is incomplete" do
      guardian = create(:guardian, user: seller, individual_tax_id: nil)
      create(:user_compliance_info, user: seller, birthday: minor_birthday, guardian:)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:blocking_payouts]).to be(true)
      expect(props[:guardian][:has_individual_tax_id]).to be(false)
    end

    # Nothing may leak the identifier itself: it is encrypted with a key a web request cannot read
    # back, so the only honest thing to send is whether one is on file.
    it "never sends the guardian's tax identifier" do
      guardian = create(:guardian, user: seller, individual_tax_id: "123456789")
      create(:user_compliance_info, user: seller, birthday: minor_birthday, guardian:)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:guardian]).not_to have_key(:individual_tax_id)
      expect(props[:guardian].to_json).not_to include("123456789")
    end

    it "marks a seller aged 13-17 outside the supported countries as unsupported, and never asks them for a guardian" do
      create(:user_compliance_info, user: seller, birthday: minor_birthday,
                                    country: "Brazil", state: "SP", zip_code: "01000-000")

      props = presenter.payments_props[:legal_guardian]

      expect(props[:required]).to be(false)
      expect(props[:unsupported]).to be(true)
      expect(props[:blocking_payouts]).to be(true)
    end

    it "asks nothing of an adult seller" do
      create(:user_compliance_info, user: seller, birthday: 30.years.ago.to_date)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:required]).to be(false)
      expect(props[:unsupported]).to be(false)
      expect(props[:blocking_payouts]).to be(false)
    end

    # A seller mid-onboarding is unpayable for reasons that have nothing to do with a guardian, and
    # blocking_payouts drives guardian copy only — so it must stay false rather than putting a
    # guardian notice in front of someone who has no birthday on file yet.
    it "does not blame the guardian for a seller who has filled in nothing" do
      props = presenter.payments_props[:legal_guardian]

      expect(props[:required]).to be(false)
      expect(props[:unsupported]).to be(false)
      expect(props[:blocking_payouts]).to be(false)
      expect(props[:guardian]).to be_nil
    end

    it "reports no guardian once theirs has been removed" do
      guardian = create(:guardian, user: seller)
      create(:user_compliance_info, user: seller, birthday: minor_birthday, guardian:)
      guardian.mark_deleted!

      props = presenter.payments_props[:legal_guardian]

      expect(props[:guardian]).to be_nil
      expect(props[:blocking_payouts]).to be(true)
    end

    # The gate exempts these sellers, so the page must not ask them either — a form here would
    # collect an adult's identity details for a verification we cannot perform, and an ask the
    # payout gate does not enforce is the mirror image of the stranding this pairing prevents.
    it "never asks a seller paid through their own connected Stripe account" do
      create(:user_compliance_info, user: seller, birthday: minor_birthday)
      create(:merchant_account_stripe_connect, user: seller, country: "US")
      seller.update!(check_merchant_account_is_linked: true)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:required]).to be(false)
      expect(props[:unsupported]).to be(false)
      expect(props[:blocking_payouts]).to be(false)
    end

    # A Brazilian connected account cannot be paid out by Stripe, so the payout gate does NOT exempt
    # it. Exempting it here on the broader has_stripe_account_connected? left this seller blocked
    # while the page said nothing at all about why.
    it "still reports the age requirement to a minor whose connected Stripe account is Brazilian" do
      create(:user_compliance_info, user: seller, birthday: minor_birthday,
                                    country: "Brazil", state: "SP", zip_code: "01000-000")
      create(:merchant_account_stripe_connect, user: seller, country: "BR")
      seller.update!(check_merchant_account_is_linked: true)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:unsupported]).to be(true)
      expect(props[:blocking_payouts]).to be(true)
    end

    # Their route is picking a country, not waiting to turn 18 — the country modal is already
    # asking them to. Telling them payouts start at 18 would be wrong the moment they choose US.
    it "neither asks nor writes off a seller aged 13-17 with no country on file yet" do
      compliance_info = create(:user_compliance_info, user: seller, birthday: minor_birthday)
      compliance_info.update_columns(country: nil)

      props = presenter.payments_props[:legal_guardian]

      expect(props[:required]).to be(false)
      expect(props[:unsupported]).to be(false)
    end
  end
end
