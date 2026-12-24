# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorized_admin_api_method"

describe Api::Internal::Admin::UsersController do
  let(:admin_user) { create(:admin_user) }
  let(:user_id_required_message) { "user_id is required for mutating admin actions. Use /internal/admin/users/info to look up the user_id by email or username." }

  shared_examples "supports user lookup by user_id" do |action, method: :post, build_user: -> { create(:user) }, extra_params: {}, success_status: :ok|
    describe "user_id lookup" do
      it "looks up the user by user_id" do
        user = instance_exec(&build_user)
        public_send(method, action, params: extra_params.merge(user_id: user.external_id))
        expect(response).to have_http_status(success_status)
      end

      it "returns 404 when user_id does not match any user" do
        public_send(method, action, params: extra_params.merge(user_id: "999999999999"))
        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
      end

      it "prefers user_id over email when both are provided" do
        target = instance_exec(&build_user)
        other = instance_exec(&build_user)
        public_send(method, action, params: extra_params.merge(user_id: target.external_id, email: other.email))
        expect(response).to have_http_status(success_status)
      end
    end
  end

  shared_examples "requires user_id for user mutation" do |action, extra_params: {}|
    it "returns 400 when only email is provided" do
      user = create(:user)

      post action, params: extra_params.merge(email: user.email)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end
  end

  shared_examples "checks expected_email for user mutation" do |action, build_user: -> { create(:user) }, extra_params: {}|
    it "rejects mismatched expected_email without mutating the user" do
      user = instance_exec(&build_user)

      post action, params: extra_params.merge(user_id: user.external_id, expected_email: "other@example.com")

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({ success: false, message: "expected_email does not match the user's current email" }.as_json)
    end
  end

  describe "GET info" do
    include_examples "admin api authorization required", :get, :info

    before { stub_const("GUMROAD_ADMIN_ID", admin_user.id) }

    it "returns a bad request when email is missing" do
      get :info

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :info, params: { email: "missing@example.com" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "looks up the user by username" do
      user = create(:compliant_user, email: "byusername@example.com", username: "byusername")

      get :info, params: { username: "byusername" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
      expect(response.parsed_body["user"]["username"]).to eq("byusername")
    end

    it "includes the seller's recent ping deliveries" do
      user = create(:compliant_user, email: "pings@example.com")
      purchase = create(:free_purchase, seller: user, link: create(:product, user:))
      delivery = create(:ping_delivery, user:, purchase:, response_code: nil, error_class: "SocketError", succeeded: false)

      get :info, params: { email: "pings@example.com" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user"]["recent_ping_deliveries"]).to eq([
                                                                             {
                                                                               "id" => delivery.id,
                                                                               "resource_name" => "sale",
                                                                               "sale_id" => purchase.external_id_numeric.to_s,
                                                                               "subscription_id" => nil,
                                                                               "post_url" => "https://example.com/hook",
                                                                               "attempt" => 1,
                                                                               "outcome" => "SocketError",
                                                                               "succeeded" => false,
                                                                               "created_at" => delivery.created_at.as_json,
                                                                             },
                                                                           ])
    end

    it "resolves a hyphenated storefront handle to an underscored username" do
      user = create(:compliant_user, email: "legacyhandle@example.com")
      user.update_columns(username: "legacy_handle")

      get :info, params: { username: "legacy-handle" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
      expect(response.parsed_body["user"]["username"]).to eq("legacy_handle")
    end

    it "falls back to the external id when a seller has no persisted username" do
      user = create(:compliant_user)
      user.update_columns(username: nil)

      get :info, params: { username: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
    end

    it "returns not found rather than erroring when the username param is malformed" do
      get :info, params: { username: ["seller"] }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns not found when the username does not match any user" do
      get :info, params: { username: "nobody-has-this-username" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "prefers email over username when both are provided" do
      by_email = create(:compliant_user, email: "preferred@example.com", username: "otherusername")
      create(:compliant_user, email: "ignored@example.com", username: "wantedusername")

      get :info, params: { email: "preferred@example.com", username: "wantedusername" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(by_email.external_id)
    end

    it "returns a comprehensive info payload for a compliant seller" do
      user = create(:compliant_user,
                    email: "seller@example.com",
                    name: "Seller One",
                    username: "sellerone",
                    locale: "fr",
                    timezone: "Eastern Time (US & Canada)",
                    account_created_ip: "1.2.3.4",
                    current_sign_in_ip: nil,
                    current_sign_in_at: nil,
                    last_sign_in_ip: nil,
                    last_sign_in_at: nil)

      get :info, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)

      info = response.parsed_body["user"]
      expect(info).to include(
        "id" => user.external_id,
        "email" => user.email,
        "unconfirmed_email" => nil,
        "name" => "Seller One",
        "username" => "sellerone",
        "deleted_at" => nil,
        "locale" => "fr",
        "timezone" => "Eastern Time (US & Canada)",
        "active_watched_user" => nil,
        "two_factor_authentication_enabled" => false
      )
      expect(info["created_at"]).to eq(user.created_at.as_json)
      expect(info["sign_in"]).to eq(
        "account_created_ip" => "1.2.3.4",
        "current_ip" => nil,
        "current_at" => nil,
        "last_ip" => nil,
        "last_at" => nil,
        "count" => 0
      )

      expect(info["risk_state"]).to include(
        "status" => "Compliant",
        "user_risk_state" => "compliant",
        "suspended" => false,
        "flagged_for_fraud" => false,
        "flagged_for_tos_violation" => false,
        "on_probation" => false,
        "compliant" => true,
        "last_status_changed_at" => nil
      )

      expect(info["payouts"]).to include(
        "paused_internally" => false,
        "paused_by_user" => false,
        "paused_by_source" => nil,
        "paused_for_reason" => nil
      )

      expect(info["stats"]).to include(
        "sales_count" => 0,
        "total_earnings_formatted" => "$0.00",
        "unpaid_balance_formatted" => "$0.00",
        "comments_count" => 0
      )
    end

    it "reports the confirmed email and, separately, a pending unconfirmed one" do
      user = create(:compliant_user, email: "confirmed@example.com", unconfirmed_email: "pending@example.com")

      get :info, params: { user_id: user.external_id }

      info = response.parsed_body["user"]
      expect(info["email"]).to eq("confirmed@example.com")
      expect(info["unconfirmed_email"]).to eq("pending@example.com")
    end

    it "reports the confirmed email when the account looks itself up by that address" do
      user = create(:compliant_user, email: "confirmed@example.com", unconfirmed_email: "pending@example.com")

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["email"]).to eq("confirmed@example.com")
    end

    it "includes populated social handles and OAuth provider" do
      user = create(:compliant_user,
                    twitter_user_id: "1",
                    twitter_handle: "alice",
                    facebook_uid: "fb1",
                    google_uid: "gid1",
                    provider: "google_oauth2")

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["social"]).to eq(
        "twitter_user_id" => "1",
        "twitter_handle" => "alice",
        "facebook_uid" => "fb1",
        "google_uid" => "gid1",
        "oauth_provider" => "google_oauth2",
        "external_authentications" => []
      )
    end

    it "includes blank social fields with an empty external authentications list" do
      user = create(:compliant_user,
                    twitter_user_id: nil,
                    twitter_handle: nil,
                    facebook_uid: nil,
                    google_uid: nil,
                    provider: nil)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["social"]).to eq(
        "twitter_user_id" => nil,
        "twitter_handle" => nil,
        "facebook_uid" => nil,
        "google_uid" => nil,
        "oauth_provider" => nil,
        "external_authentications" => []
      )
    end

    it "includes linked external authentications" do
      user = create(:compliant_user)
      authentication = create(:user_external_authentication, user:, provider: "apple", uid: "001-test")

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["social"]["external_authentications"]).to contain_exactly(
        {
          "provider" => "apple",
          "uid" => "001-test",
          "linked_at" => authentication.created_at.as_json
        }
      )
    end

    it "orders linked external authentications by creation time" do
      user = create(:compliant_user)
      newer = create(:user_external_authentication, user:, provider: "apple", uid: "newer", created_at: 1.day.ago)
      older = create(:user_external_authentication, user:, provider: "apple", uid: "older", created_at: 2.days.ago)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["social"]["external_authentications"]).to eq(
        [
          {
            "provider" => "apple",
            "uid" => "older",
            "linked_at" => older.created_at.as_json
          },
          {
            "provider" => "apple",
            "uid" => "newer",
            "linked_at" => newer.created_at.as_json
          }
        ]
      )
    end

    it "does not expose credential fields or token values" do
      user = create(:compliant_user)
      user.update_columns(
        twitter_oauth_token: "secret-twitter-token",
        twitter_oauth_secret: "secret-twitter-secret",
        facebook_access_token: "secret-facebook-token",
        otp_secret_key: "secret-otp-key",
        reset_password_token: "secret-reset-token",
        encrypted_password: "secret-encrypted-password"
      )

      get :info, params: { email: user.email }

      credential_patterns = %w[
        twitter_oauth_token
        twitter_oauth_secret
        facebook_access_token
        otp_secret_key
        reset_password_token
        encrypted_password
        secret-twitter-token
        secret-twitter-secret
        secret-facebook-token
        secret-otp-key
        secret-reset-token
        secret-encrypted-password
      ]
      expect(response.body).not_to match(Regexp.union(credential_patterns))
    end

    it "includes populated sign-in tracking fields" do
      current_sign_in_at = 1.hour.ago.change(usec: 0)
      last_sign_in_at = 2.days.ago.change(usec: 0)
      user = create(:compliant_user,
                    account_created_ip: "1.2.3.4",
                    current_sign_in_ip: "5.6.7.8",
                    current_sign_in_at:,
                    last_sign_in_ip: "9.10.11.12",
                    last_sign_in_at:,
                    sign_in_count: 42)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["sign_in"]).to eq(
        "account_created_ip" => "1.2.3.4",
        "current_ip" => "5.6.7.8",
        "current_at" => current_sign_in_at.as_json,
        "last_ip" => "9.10.11.12",
        "last_at" => last_sign_in_at.as_json,
        "count" => 42
      )
    end

    it "reports the suspension status and latest status timestamp for a suspended user" do
      user = create(:tos_user, email: "suspended@example.com")
      comment = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_SUSPENDED, created_at: 2.days.ago)

      get :info, params: { email: user.email }

      info = response.parsed_body["user"]
      expect(info["risk_state"]).to include(
        "status" => "Suspended",
        "suspended" => true,
        "compliant" => false,
        "last_status_changed_at" => comment.created_at.as_json
      )
    end

    it "reflects two-factor authentication when enabled" do
      user = create(:compliant_user, email: "tfa@example.com")
      user.update!(two_factor_authentication_enabled: true)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["two_factor_authentication_enabled"]).to be(true)
    end

    it "surfaces the country from the alive user compliance info" do
      user = create(:compliant_user, email: "geo@example.com")
      create(:user_compliance_info, user:, country: "Germany")

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["country"]).to eq("Germany")
    end

    it "reports admin-paused payouts with the latest pause comment as the reason" do
      user = create(:compliant_user, email: "paused@example.com")
      user.update!(payouts_paused_internally: true, payouts_paused_by: GUMROAD_ADMIN_ID)
      user.comments.create!(author_id: GUMROAD_ADMIN_ID, comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED, content: "Manual review pending")

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["payouts"]).to include(
        "paused_internally" => true,
        "paused_by_source" => User::PAYOUT_PAUSE_SOURCE_ADMIN,
        "paused_for_reason" => "Manual review pending"
      )
    end

    it "reports system-paused payouts without exposing a paused_for_reason" do
      user = create(:compliant_user, email: "syspaused@example.com")
      user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["payouts"]).to include(
        "paused_internally" => true,
        "paused_by_source" => User::PAYOUT_PAUSE_SOURCE_SYSTEM,
        "paused_for_reason" => nil
      )
    end

    it "reports paused_by_user when the seller has self-paused via Settings" do
      user = create(:compliant_user, email: "selfpaused@example.com")
      user.update!(payouts_paused_by_user: true)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["payouts"]).to include(
        "paused_internally" => false,
        "paused_by_user" => true,
        "paused_by_source" => User::PAYOUT_PAUSE_SOURCE_USER
      )
    end

    it "surfaces a deactivated user with a populated deleted_at" do
      user = create(:compliant_user, email: "deactivated@example.com")
      user.deactivate!

      get :info, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      info = response.parsed_body["user"]
      expect(info["id"]).to eq(user.external_id)
      expect(info["deleted_at"]).to eq(user.reload.deleted_at.as_json)
    end

    it "looks up a soft-deleted user by user_id" do
      user = create(:compliant_user, email: "deleted-by-id@example.com")
      user.mark_deleted!

      get :info, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      info = response.parsed_body["user"]
      expect(info["id"]).to eq(user.external_id)
      expect(info["deleted_at"]).to eq(user.reload.deleted_at.as_json)
    end

    include_examples "supports user lookup by user_id", :info, method: :get, build_user: -> { create(:compliant_user) }

    it "uses the latest risk-state comment for last_status_changed_at, including on_probation transitions" do
      user = create(:compliant_user, email: "probation@example.com")
      create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_COMPLIANT, created_at: 1.month.ago)
      probation_comment = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_ON_PROBATION, created_at: 1.day.ago)
      user.update_column(:user_risk_state, "on_probation")

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["risk_state"]).to include(
        "user_risk_state" => "on_probation",
        "on_probation" => true,
        "last_status_changed_at" => probation_comment.created_at.as_json
      )
    end

    it "computes sales_count and total_earnings_formatted from the seller's successful sales" do
      seller = create(:compliant_user, email: "earner@example.com")
      product = create(:product, user: seller)
      create(:free_purchase, link: product, seller:)
      create(:free_purchase, link: product, seller:)
      create(:failed_purchase, link: product, seller:)
      allow_any_instance_of(User).to receive(:sales_cents_total).and_return(1500)

      get :info, params: { email: seller.email }

      stats = response.parsed_body["user"]["stats"]
      expect(stats["sales_count"]).to eq(2)
      expect(stats["total_earnings_formatted"]).to eq("$15.00")
    end

    it "includes the active watched user" do
      user = create(:compliant_user, email: "watched@example.com")
      watched_user = create(:watched_user,
                            user:,
                            revenue_threshold_cents: 20_000,
                            revenue_cents: 12_500,
                            unpaid_balance_cents: 2_500,
                            notes: "Review again")
      watched_user.update!(last_synced_at: 1.hour.ago)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["active_watched_user"]).to eq(
        "id" => watched_user.external_id,
        "revenue_threshold_cents" => 20_000,
        "revenue_cents" => 12_500,
        "unpaid_balance_cents" => 2_500,
        "notes" => "Review again",
        "created_at" => watched_user.created_at.iso8601,
        "last_synced_at" => watched_user.last_synced_at.iso8601
      )
    end

    it "reports an unconnected Stripe account when the user has no alive Stripe merchant account" do
      user = create(:compliant_user, email: "no-stripe@example.com")

      expect(Stripe::Account).not_to receive(:retrieve)

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["stripe"]).to eq("connected" => false)
    end

    it "surfaces the Stripe Connect account id, dashboard url, and live verification state" do
      user = create(:compliant_user, email: "stripe-connected@example.com")
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_123abc")

      allow(Stripe::Account).to receive(:retrieve).with("acct_123abc").and_return(
        double(:account,
               charges_enabled: true,
               payouts_enabled: false,
               details_submitted: true,
               requirements: double(:requirements,
                                    disabled_reason: "requirements.past_due",
                                    currently_due: %w[individual.id_number],
                                    past_due: %w[external_account],
                                    pending_verification: []))
      )

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["stripe"]).to eq(
        "connected" => true,
        "stripe_connect_account_id" => "acct_123abc",
        "stripe_dashboard_url" => "https://dashboard.stripe.com/connect/accounts/acct_123abc",
        "verification" => {
          "charges_enabled" => true,
          "payouts_enabled" => false,
          "details_submitted" => true,
          "disabled_reason" => "requirements.past_due",
          "currently_due_count" => 1,
          "past_due_count" => 1,
          "pending_verification_count" => 0
        }
      )
    end

    it "makes at most one Stripe call and degrades to an error subfield when Stripe raises" do
      user = create(:compliant_user, email: "stripe-error@example.com")
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_revoked")

      expect(Stripe::Account).to receive(:retrieve).with("acct_revoked").once.and_raise(
        Stripe::PermissionError.new("access revoked")
      )

      get :info, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      stripe = response.parsed_body["user"]["stripe"]
      expect(stripe).to include(
        "connected" => true,
        "stripe_connect_account_id" => "acct_revoked",
        "stripe_dashboard_url" => "https://dashboard.stripe.com/connect/accounts/acct_revoked"
      )
      expect(stripe["verification"]).to eq("error" => "access revoked")
    end

    it "includes only the impersonate link now that the admin web UI is gone" do
      user = create(:compliant_user, email: "links@example.com")

      get :info, params: { email: user.email }

      links = response.parsed_body["user"]["admin_links"]
      expect(links["impersonate"]).to include("/admin/impersonate?user_identifier=#{user.external_id}")
      expect(links.keys).to eq(["impersonate"])
    end

    it "adds the View Stripe account link only when an alive Stripe merchant account exists" do
      user = create(:compliant_user, email: "stripe-link@example.com")
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_link")
      allow(Stripe::Account).to receive(:retrieve).and_return(
        double(:account, charges_enabled: true, payouts_enabled: true, details_submitted: true,
                         requirements: double(:requirements, disabled_reason: nil, currently_due: [], past_due: [], pending_verification: []))
      )

      get :info, params: { email: user.email }

      expect(response.parsed_body["user"]["admin_links"]["stripe_dashboard"]).to include(
        "/admin/redirect_to_stripe_dashboard?user_identifier=#{user.external_id}"
      )
    end
  end

  describe "GET affiliates" do
    include_examples "admin api authorization required", :get, :affiliates

    before { stub_const("GUMROAD_ADMIN_ID", admin_user.id) }

    def affiliate_payload(external_id)
      response.parsed_body["affiliates"].find { _1["id"] == external_id }
    end

    it "returns bad request when direction is missing" do
      user = create(:user)

      get :affiliates, params: { user_id: user.external_id }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "direction must be 'granted' or 'received'" }.as_json)
    end

    it "returns bad request when direction is invalid" do
      user = create(:user)

      get :affiliates, params: { user_id: user.external_id, direction: "both" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "direction must be 'granted' or 'received'" }.as_json)
    end

    it "returns bad request when neither user_id nor email is provided" do
      get :affiliates, params: { direction: "granted" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :affiliates, params: { user_id: "missing", direction: "granted" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns an empty list with cursor pagination metadata" do
      user = create(:user)

      get :affiliates, params: { email: user.email, direction: "received" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "success" => true,
        "user_id" => user.external_id,
        "direction" => "received",
        "affiliates" => [],
        "pagination" => { "next" => nil, "limit" => 20 }
      )
    end

    it "looks up soft-deleted users" do
      user = create(:user, :deleted)

      get :affiliates, params: { user_id: user.external_id, direction: "granted" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
    end

    it "does not write an admin audit log" do
      user = create(:user)

      expect do
        get :affiliates, params: { user_id: user.external_id, direction: "granted" }
      end.not_to change { AdminApiAuditLog.count }
    end

    it "lists granted direct affiliates and collaborators with affiliate users as counterparties" do
      seller = create(:user, email: "seller@example.com")
      direct_affiliate_user = create(:user, email: "direct@example.com", name: "Direct Affiliate")
      collaborator_user = create(:user, email: "collab@example.com", name: "Collaborator User")
      direct_product = create(:product, user: seller, name: "Direct guide")
      collaborator_product = create(:product, user: seller, name: "Collab guide")
      direct_affiliate = create(:direct_affiliate, seller:, affiliate_user: direct_affiliate_user, affiliate_basis_points: 1000, products: [direct_product], created_at: 2.hours.ago)
      ProductAffiliate.find_by!(affiliate: direct_affiliate, product: direct_product).update!(affiliate_basis_points: nil)
      collaborator = create(:collaborator, seller:, affiliate_user: collaborator_user, apply_to_all_products: false, affiliate_basis_points: 2000, created_at: 1.hour.ago)
      create(:product_affiliate, affiliate: collaborator, product: collaborator_product, affiliate_basis_points: 1500)

      get :affiliates, params: { user_id: seller.external_id, direction: "granted" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"].map { _1["id"] }).to eq([collaborator.external_id, direct_affiliate.external_id])
      direct_payload = affiliate_payload(direct_affiliate.external_id)
      expect(direct_payload).to include(
        "type" => "DirectAffiliate",
        "direction" => "granted",
        "affiliate_basis_points" => 1000,
        "apply_to_all_products" => false,
        "alive" => true,
        "deleted_at" => nil,
        "created_at" => direct_affiliate.created_at.as_json
      )
      expect(direct_payload["counterparty"]).to eq(
        "id" => direct_affiliate_user.external_id,
        "email" => "direct@example.com",
        "name" => "Direct Affiliate"
      )
      expect(direct_payload["products"]).to contain_exactly(
        {
          "id" => direct_product.external_id,
          "name" => "Direct guide",
          "basis_points" => 1000,
          "destination_url" => nil
        }
      )

      collaborator_payload = affiliate_payload(collaborator.external_id)
      expect(collaborator_payload).to include(
        "type" => "Collaborator",
        "direction" => "granted",
        "affiliate_basis_points" => 2000
      )
      expect(collaborator_payload["counterparty"]).to include(
        "id" => collaborator_user.external_id,
        "email" => "collab@example.com",
        "name" => "Collaborator User"
      )
      expect(collaborator_payload["products"]).to contain_exactly(
        {
          "id" => collaborator_product.external_id,
          "name" => "Collab guide",
          "basis_points" => 1500,
          "destination_url" => nil
        }
      )
    end

    it "lists received affiliates with sellers as counterparties" do
      affiliate_user = create(:user, email: "affiliate@example.com")
      seller = create(:user, email: "seller@example.com", name: "Seller User")
      product = create(:product, user: seller, name: "Seller guide")
      direct_affiliate = create(:direct_affiliate, seller:, affiliate_user:, affiliate_basis_points: 1200, products: [product])

      get :affiliates, params: { email: affiliate_user.email, direction: "received" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"].map { _1["id"] }).to eq([direct_affiliate.external_id])
      payload = response.parsed_body["affiliates"].first
      expect(payload).to include(
        "type" => "DirectAffiliate",
        "direction" => "received",
        "affiliate_basis_points" => 1200
      )
      expect(payload["counterparty"]).to eq(
        "id" => seller.external_id,
        "email" => "seller@example.com",
        "name" => "Seller User"
      )
    end

    it "excludes global affiliates" do
      user = create(:user)
      product = create(:product)
      create(:product_affiliate, affiliate: user.global_affiliate, product:)

      get :affiliates, params: { user_id: user.external_id, direction: "received" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"]).to eq([])
    end

    it "includes soft-deleted affiliates" do
      seller = create(:user)
      affiliate_user = create(:user)
      deleted_at = 1.day.ago
      direct_affiliate = create(:direct_affiliate, seller:, affiliate_user:, deleted_at:)

      get :affiliates, params: { user_id: seller.external_id, direction: "granted" }

      expect(response).to have_http_status(:ok)
      payload = response.parsed_body["affiliates"].first
      expect(payload).to include(
        "id" => direct_affiliate.external_id,
        "alive" => false,
        "deleted_at" => deleted_at.as_json
      )
    end

    it "falls back to the parent basis points when a product row has no override" do
      seller = create(:user)
      affiliate_user = create(:user)
      product = create(:product, user: seller)
      direct_affiliate = create(:direct_affiliate, seller:, affiliate_user:, affiliate_basis_points: 1800, products: [product])
      ProductAffiliate.find_by!(affiliate: direct_affiliate, product:).update!(affiliate_basis_points: nil)

      get :affiliates, params: { user_id: seller.external_id, direction: "granted" }

      expect(response.parsed_body["affiliates"].first["products"].first["basis_points"]).to eq(1800)
    end

    it "uses product basis points when a product row has an override" do
      seller = create(:user)
      affiliate_user = create(:user)
      product = create(:product, user: seller)
      collaborator = create(:collaborator, seller:, affiliate_user:, apply_to_all_products: false, affiliate_basis_points: 2000)
      create(:product_affiliate, affiliate: collaborator, product:, affiliate_basis_points: 2500, destination_url: "https://example.com/collab")

      get :affiliates, params: { user_id: seller.external_id, direction: "granted" }

      expect(response.parsed_body["affiliates"].first["products"]).to contain_exactly(
        {
          "id" => product.external_id,
          "name" => product.name,
          "basis_points" => 2500,
          "destination_url" => "https://example.com/collab"
        }
      )
    end

    it "reflects apply_to_all_products without expanding blanket relationships into products" do
      seller = create(:user)
      affiliate_user = create(:user)
      direct_affiliate = create(:direct_affiliate, seller:, affiliate_user:, apply_to_all_products: true)

      get :affiliates, params: { user_id: seller.external_id, direction: "granted" }

      payload = response.parsed_body["affiliates"].first
      expect(payload).to include(
        "id" => direct_affiliate.external_id,
        "apply_to_all_products" => true,
        "products" => []
      )
    end

    it "paginates affiliates with a cursor" do
      seller = create(:user)
      newest = create(:direct_affiliate, seller:, affiliate_user: create(:user), created_at: 1.hour.ago)
      middle = create(:direct_affiliate, seller:, affiliate_user: create(:user), created_at: 2.hours.ago)
      oldest = create(:direct_affiliate, seller:, affiliate_user: create(:user), created_at: 3.hours.ago)

      get :affiliates, params: { user_id: seller.external_id, direction: "granted", limit: 2 }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"].map { _1["id"] }).to eq([newest.external_id, middle.external_id])
      cursor = response.parsed_body["pagination"]["next"]
      expect(cursor).to be_present
      expect(response.parsed_body["pagination"]["limit"]).to eq(2)

      get :affiliates, params: { user_id: seller.external_id, direction: "granted", limit: 2, cursor: }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"].map { _1["id"] }).to eq([oldest.external_id])
      expect(response.parsed_body["pagination"]).to eq({ "next" => nil, "limit" => 2 })
    end

    it "returns bad request when the cursor is invalid" do
      user = create(:user)

      get :affiliates, params: { user_id: user.external_id, direction: "granted", cursor: "invalid" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "invalid cursor" }.as_json)
    end

    it "applies a granted cursor to the received scope without binding the cursor to the direction" do
      user = create(:user)
      granted_anchor = create(:direct_affiliate, seller: user, affiliate_user: create(:user), created_at: 3.days.ago)
      create(:direct_affiliate, seller: user, affiliate_user: create(:user), created_at: 4.days.ago)
      newer_received = create(:direct_affiliate, seller: create(:user), affiliate_user: user, created_at: 2.days.ago)
      older_received = create(:direct_affiliate, seller: create(:user), affiliate_user: user, created_at: 4.days.ago)

      get :affiliates, params: { user_id: user.external_id, direction: "granted", limit: 1 }

      expect(response.parsed_body["affiliates"].map { _1["id"] }).to eq([granted_anchor.external_id])
      cursor = response.parsed_body["pagination"]["next"]

      get :affiliates, params: { user_id: user.external_id, direction: "received", limit: 2, cursor: }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"].map { _1["id"] }).to eq([older_received.external_id])
      expect(response.parsed_body["affiliates"].map { _1["id"] }).not_to include(newer_received.external_id)
    end

    it "scopes results to the requested user" do
      seller = create(:user)
      other_seller = create(:user)
      matching_affiliate = create(:direct_affiliate, seller:, affiliate_user: create(:user))
      create(:direct_affiliate, seller: other_seller, affiliate_user: create(:user))

      get :affiliates, params: { user_id: seller.external_id, direction: "granted" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"].map { _1["id"] }).to eq([matching_affiliate.external_id])
    end

    it "preloads received affiliate products and sellers instead of issuing one query per affiliate" do
      affiliate_user = create(:user)
      3.times do
        seller = create(:user)
        products = create_list(:product, 2, user: seller)
        create(:direct_affiliate, seller:, affiliate_user:, products:)
      end
      select_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s.squish
        next if payload[:name] == "SCHEMA"
        next unless sql.start_with?("SELECT")
        next if sql.include?("`admin_api_tokens`")
        next if sql.include?("`oauth_access_tokens`")

        select_queries << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :affiliates, params: { user_id: affiliate_user.external_id, direction: "received" }
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["affiliates"].length).to eq(3)
      expect(select_queries.length).to be <= 6, "expected at most 6 SELECTs but got #{select_queries.length}:\n#{select_queries.join("\n")}"
    end

    include_examples "supports user lookup by user_id", :affiliates, method: :get, extra_params: { direction: "granted" }
  end

  describe "GET comments" do
    include_examples "admin api authorization required", :get, :comments

    before { stub_const("GUMROAD_ADMIN_ID", admin_user.id) }

    def comment_ids
      response.parsed_body["comments"].map { _1["id"] }
    end

    it "returns bad request when neither user_id nor email is provided" do
      get :comments

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :comments, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns an empty list with cursor pagination metadata" do
      user = create(:user)

      get :comments, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "success" => true,
        "user_id" => user.external_id,
        "comments" => [],
        "pagination" => { "next" => nil, "limit" => 20 }
      )
    end

    it "looks up soft-deleted users" do
      user = create(:user, :deleted)

      get :comments, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
    end

    it "lists comments for the user ordered by created_at and id descending" do
      user = create(:user)
      timestamp = 1.hour.ago.change(usec: 0)
      older = create(:comment, commentable: user, author: admin_user, author_name: "Older Admin", comment_type: Comment::COMMENT_TYPE_NOTE, content: "Older note", created_at: 2.hours.ago)
      first_same_time = create(:comment, commentable: user, author: admin_user, author_name: "First Admin", comment_type: Comment::COMMENT_TYPE_NOTE, content: "First note", created_at: timestamp)
      second_same_time = create(:comment, commentable: user, author: admin_user, author_name: "Second Admin", comment_type: Comment::COMMENT_TYPE_SUSPENSION_NOTE, content: "Second note", created_at: timestamp)

      get :comments, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(comment_ids).to eq([second_same_time.external_id, first_same_time.external_id, older.external_id])
      expect(response.parsed_body["comments"].first).to include(
        "id" => second_same_time.external_id,
        "author_name" => "Second Admin",
        "content" => "Second note",
        "comment_type" => Comment::COMMENT_TYPE_SUSPENSION_NOTE,
        "created_at" => second_same_time.created_at.iso8601,
        "deleted_at" => nil,
        "alive" => true
      )
    end

    it "falls back to the author name and then System when the snapshot is blank" do
      user = create(:user)
      author = create(:admin_user, name: "Riley Admin")
      snapshot = create(:comment, commentable: user, author:, author_name: "Snapshot Name", comment_type: Comment::COMMENT_TYPE_NOTE)
      author_fallback = create(:comment, commentable: user, author:, author_name: nil, comment_type: Comment::COMMENT_TYPE_NOTE)
      system_fallback = create(:comment, commentable: user, author:, author_name: "Temporary", comment_type: Comment::COMMENT_TYPE_NOTE)
      system_fallback.update_columns(author_id: nil, author_name: nil)

      get :comments, params: { user_id: user.external_id }

      payloads = response.parsed_body["comments"].index_by { _1["id"] }
      expect(payloads[snapshot.external_id]["author_name"]).to eq("Snapshot Name")
      expect(payloads[author_fallback.external_id]["author_name"]).to eq("Riley Admin")
      expect(payloads[system_fallback.external_id]["author_name"]).to eq("System")
    end

    it "filters to a single comment_type" do
      user = create(:user)
      note = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE)
      create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_SUSPENSION_NOTE)

      get :comments, params: { user_id: user.external_id, comment_type: "note" }

      expect(response).to have_http_status(:ok)
      expect(comment_ids).to eq([note.external_id])
    end

    it "filters to multiple comment types from a comma-separated list" do
      user = create(:user)
      note = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE, created_at: 2.hours.ago)
      suspension_note = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_SUSPENSION_NOTE, created_at: 1.hour.ago)
      create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_FLAGGED, created_at: 30.minutes.ago)

      get :comments, params: { user_id: user.external_id, comment_type: "note,suspension_note" }

      expect(response).to have_http_status(:ok)
      expect(comment_ids).to eq([suspension_note.external_id, note.external_id])
    end

    it "rejects an unknown comment_type value" do
      user = create(:user)

      get :comments, params: { user_id: user.external_id, comment_type: "bogus" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "comment_type contains invalid value: bogus" }.as_json)
    end

    it "rejects a comma-separated comment_type list with any invalid value" do
      user = create(:user)

      get :comments, params: { user_id: user.external_id, comment_type: "note,bogus" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "comment_type contains invalid value: bogus" }.as_json)
    end

    it "rejects a comma-only comment_type value instead of silently returning all comments" do
      user = create(:user)
      create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE)

      get :comments, params: { user_id: user.external_id, comment_type: "," }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "comment_type contains invalid value: ," }.as_json)
    end

    it "includes soft-deleted comments with deletion state exposed" do
      user = create(:user)
      deleted_comment = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE)
      deleted_comment.mark_deleted!

      get :comments, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      payload = response.parsed_body["comments"].first
      expect(payload).to include(
        "id" => deleted_comment.external_id,
        "alive" => false,
        "deleted_at" => deleted_comment.reload.deleted_at.iso8601
      )
    end

    it "scopes results to the requested user and excludes comments on other records" do
      user = create(:user)
      matching = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE)
      create(:comment, commentable: create(:user), comment_type: Comment::COMMENT_TYPE_NOTE)
      create(:comment, commentable: create(:product), comment_type: Comment::COMMENT_TYPE_NOTE)

      get :comments, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(comment_ids).to eq([matching.external_id])
    end

    it "paginates comments with a cursor" do
      user = create(:user)
      newest = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE, created_at: 1.hour.ago)
      middle = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE, created_at: 2.hours.ago)
      oldest = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_NOTE, created_at: 3.hours.ago)

      get :comments, params: { user_id: user.external_id, limit: 2 }

      expect(response).to have_http_status(:ok)
      expect(comment_ids).to eq([newest.external_id, middle.external_id])
      cursor = response.parsed_body["pagination"]["next"]
      expect(cursor).to be_present
      expect(response.parsed_body["pagination"]["limit"]).to eq(2)

      get :comments, params: { user_id: user.external_id, limit: 2, cursor: }

      expect(response).to have_http_status(:ok)
      expect(comment_ids).to eq([oldest.external_id])
      expect(response.parsed_body["pagination"]).to eq({ "next" => nil, "limit" => 2 })
    end

    it "returns bad request when the cursor is invalid" do
      user = create(:user)

      get :comments, params: { user_id: user.external_id, cursor: "invalid" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "invalid cursor" }.as_json)
    end

    it "preloads authors instead of issuing one query per comment" do
      user = create(:user)
      3.times do |index|
        author = create(:admin_user, name: "Admin #{index}")
        create(:comment, commentable: user, author:, author_name: nil, comment_type: Comment::COMMENT_TYPE_NOTE)
      end
      select_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s.squish
        next if payload[:name] == "SCHEMA"
        next unless sql.start_with?("SELECT")
        next if sql.include?("`admin_api_tokens`")
        next if sql.include?("`oauth_access_tokens`")

        select_queries << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :comments, params: { user_id: user.external_id }
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["comments"].length).to eq(3)
      expect(select_queries.length).to be <= 4, "expected at most 4 SELECTs but got #{select_queries.length}:\n#{select_queries.join("\n")}"
    end

    include_examples "supports user lookup by user_id", :comments, method: :get
  end

  describe "GET compliance_info" do
    include_examples "admin api authorization required", :get, :compliance_info

    before { stub_const("GUMROAD_ADMIN_ID", admin_user.id) }

    it "returns bad request when neither user_id nor email is provided" do
      get :compliance_info

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :compliance_info, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns null compliance_info and an empty info_requests list when the user has never submitted KYC" do
      user = create(:user)

      get :compliance_info, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(
        "success" => true,
        "user_id" => user.external_id,
        "compliance_info" => nil,
        "info_requests" => []
      )
    end

    it "looks up soft-deleted users" do
      user = create(:user, :deleted)

      get :compliance_info, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
    end

    it "does not write an admin audit log" do
      user = create(:user)

      expect do
        get :compliance_info, params: { user_id: user.external_id }
      end.not_to change { AdminApiAuditLog.count }
    end

    it "returns submitted KYC fields for an individual seller with the tax ID masked to last four" do
      user = create(:user)
      info = create(:user_compliance_info,
                    user:,
                    first_name: "Alice",
                    last_name: "Investigator",
                    dba: "Alice & Co",
                    birthday: Date.new(1985, 6, 7),
                    individual_tax_id: "123456789",
                    nationality: "US",
                    phone: "5551234567",
                    job_title: "Owner",
                    stripe_identity_document_id: "idoc_individual")

      get :compliance_info, params: { user_id: user.external_id }

      payload = response.parsed_body["compliance_info"]
      expect(payload).to include(
        "id" => info.external_id,
        "is_business" => false,
        "first_name" => "Alice",
        "last_name" => "Investigator",
        "legal_name" => "Alice Investigator",
        "dba" => "Alice & Co",
        "birthday" => "1985-06-07",
        "nationality" => "US",
        "phone" => "5551234567",
        "job_title" => "Owner",
        "business_name" => nil,
        "business_type" => nil,
        "business_phone" => nil,
        "business_vat_id_number" => nil,
        "business_address" => nil
      )
      expect(payload["address"]).to eq(
        "street_address" => "address_full_match",
        "city" => "San Francisco",
        "state" => "California",
        "state_code" => "CA",
        "zip_code" => "94107",
        "country" => "United States",
        "country_code" => "US"
      )
      expect(payload["tax_ids"]).to eq(
        "individual_last_four" => "6789",
        "business_last_four" => nil
      )
      expect(payload["identity_documents"]).to eq(
        "stripe_identity_document_id" => "idoc_individual",
        "stripe_company_document_id" => nil,
        "stripe_additional_document_id" => nil
      )
      expect(payload["created_at"]).to eq(info.created_at.as_json)
      expect(payload["updated_at"]).to eq(info.updated_at.as_json)
    end

    it "returns business KYC fields with the business address and business tax ID last four" do
      user = create(:user)
      info = create(:user_compliance_info_business,
                    user:,
                    business_name: "Acme LLC",
                    business_type: UserComplianceInfo::BusinessTypes::LLC,
                    business_tax_id: "123456789",
                    business_phone: "5550009999",
                    business_vat_id_number: "GB123456789",
                    stripe_company_document_id: "idoc_company",
                    stripe_additional_document_id: "idoc_additional")

      get :compliance_info, params: { user_id: user.external_id }

      payload = response.parsed_body["compliance_info"]
      expect(payload).to include(
        "id" => info.external_id,
        "is_business" => true,
        "legal_name" => "Acme LLC",
        "business_name" => "Acme LLC",
        "business_type" => UserComplianceInfo::BusinessTypes::LLC,
        "business_phone" => "5550009999",
        "business_vat_id_number" => "GB123456789"
      )
      expect(payload["business_address"]).to eq(
        "street_address" => "address_full_match",
        "city" => "Burbank",
        "state" => "California",
        "state_code" => "CA",
        "zip_code" => "91506",
        "country" => "United States",
        "country_code" => "US"
      )
      expect(payload["tax_ids"]).to eq(
        "individual_last_four" => "0000",
        "business_last_four" => "6789"
      )
      expect(payload["identity_documents"]).to include(
        "stripe_company_document_id" => "idoc_company",
        "stripe_additional_document_id" => "idoc_additional"
      )
    end

    it "returns the latest alive compliance info when older records are soft-deleted" do
      user = create(:user)
      old_info = create(:user_compliance_info, user:, first_name: "Old")
      old_info.mark_deleted!
      newest = create(:user_compliance_info, user:, first_name: "Newest")

      get :compliance_info, params: { user_id: user.external_id }

      expect(response.parsed_body["compliance_info"]["id"]).to eq(newest.external_id)
      expect(response.parsed_body["compliance_info"]["first_name"]).to eq("Newest")
    end

    it "returns the trailing characters of an alphanumeric non-US business_tax_id verbatim" do
      user = create(:user)
      create(:user_compliance_info_business,
             user:,
             country: "Ireland",
             business_country: "Ireland",
             business_tax_id: "3490731JH",
             stripe_company_document_id: "idoc_company")

      get :compliance_info, params: { user_id: user.external_id }

      expect(response.parsed_body["compliance_info"]["tax_ids"]).to include(
        "business_last_four" => "31JH"
      )
    end

    it "omits last_four for tax IDs that were never set" do
      user = create(:user)
      create(:user_compliance_info_empty, user:)

      get :compliance_info, params: { user_id: user.external_id }

      expect(response.parsed_body["compliance_info"]["tax_ids"]).to eq(
        "individual_last_four" => nil,
        "business_last_four" => nil
      )
    end

    it "lists only requested info_requests and excludes provided ones, marking overdue rows" do
      user = create(:user)
      overdue = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID, state: "requested", due_at: 3.days.ago, created_at: 5.days.ago)
      upcoming = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::DATE_OF_BIRTH, state: "requested", due_at: 5.days.from_now, created_at: 2.days.ago)
      undated = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Business::TAX_ID, state: "requested", due_at: nil, created_at: 1.day.ago)
      create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::FIRST_NAME, state: "provided", provided_at: 1.day.ago)

      get :compliance_info, params: { user_id: user.external_id }

      rows = response.parsed_body["info_requests"]
      expect(rows.map { _1["id"] }).to eq([overdue, upcoming, undated].map(&:external_id))
      expect(rows.first).to include(
        "field_needed" => UserComplianceInfoFields::Individual::TAX_ID,
        "state" => "requested",
        "due_at" => overdue.due_at.as_json,
        "overdue" => true,
        "created_at" => overdue.created_at.as_json,
        "last_email_sent_at" => nil
      )
      expect(rows[1]).to include(
        "field_needed" => UserComplianceInfoFields::Individual::DATE_OF_BIRTH,
        "overdue" => false
      )
      expect(rows[2]).to include(
        "field_needed" => UserComplianceInfoFields::Business::TAX_ID,
        "due_at" => nil,
        "overdue" => false
      )
    end

    it "exposes the most recent email reminder timestamp when present" do
      user = create(:user)
      request_record = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID, state: "requested", due_at: 1.day.from_now)
      reminder_time = 2.hours.ago.change(usec: 0)
      request_record.record_email_sent!(reminder_time)

      get :compliance_info, params: { user_id: user.external_id }

      row = response.parsed_body["info_requests"].first
      expect(row["last_email_sent_at"]).to eq(reminder_time.as_json)
    end

    it "scopes info_requests to the requested user" do
      user = create(:user)
      other_user = create(:user)
      mine = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID, state: "requested")
      create(:user_compliance_info_request, user: other_user, field_needed: UserComplianceInfoFields::Individual::TAX_ID, state: "requested")

      get :compliance_info, params: { user_id: user.external_id }

      expect(response.parsed_body["info_requests"].map { _1["id"] }).to eq([mine.external_id])
    end

    include_examples "supports user lookup by user_id", :compliance_info, method: :get
  end

  describe "GET radar_stats" do
    include_examples "admin api authorization required", :get, :radar_stats

    before { stub_const("GUMROAD_ADMIN_ID", admin_user.id) }

    let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }

    def recent_efw_purchase_ids
      response.parsed_body["recent_efws"].map { _1["purchase_id"] }
    end

    it "returns bad request when neither user_id nor email is provided" do
      get :radar_stats

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :radar_stats, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns empty stats and cursor pagination metadata" do
      user = create(:user)

      get :radar_stats, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(
        {
          success: true,
          user_id: user.external_id,
          radar_stats: {
            successful_purchases: 0,
            efw_count: 0,
            efw_by_fraud_type: {},
            efw_with_elevated_risk: 0,
            efw_with_highest_risk: 0,
            dispute_count: 0,
            dispute_rate: 0.0,
          },
          recent_efws: [],
          pagination: { next: nil, limit: 20 },
        }.as_json
      )
    end

    it "looks up soft-deleted users" do
      user = create(:user, :deleted)

      get :radar_stats, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
    end

    it "does not write an admin audit log" do
      user = create(:user)

      expect do
        get :radar_stats, params: { user_id: user.external_id }
      end.not_to change { AdminApiAuditLog.count }
    end

    it "returns seller Radar aggregates with cursor-paginated recent EFWs" do
      seller = create(:user)
      product = create(:product, user: seller)
      newest_purchase = create(:purchase, link: product, seller:, created_at: 1.day.ago)
      oldest_purchase = create(:purchase, link: product, seller:, created_at: 2.days.ago)
      disputed_purchase = create(:purchase, link: product, seller:, created_at: 3.days.ago)
      create(:failed_purchase, link: product, seller:, created_at: 1.day.ago)
      create(:purchase, link: product, seller:, created_at: 100.days.ago)
      charge = create(:charge, seller:)
      create(:dispute, purchase: disputed_purchase, created_at: 1.day.ago)
      create(:dispute, purchase: newest_purchase, state: "won", created_at: 1.day.ago)
      create(:dispute, purchase: oldest_purchase, created_at: 100.days.ago)
      newest_efw = create(:early_fraud_warning,
                          purchase: newest_purchase,
                          processor_id: "issfr_newest",
                          fraud_type: EarlyFraudWarning::FRAUD_TYPE_MADE_WITH_STOLEN_CARD,
                          charge_risk_level: EarlyFraudWarning::CHARGE_RISK_LEVEL_HIGHEST,
                          created_at: 1.hour.ago)
      charge_efw = create(:early_fraud_warning,
                          purchase: nil,
                          charge:,
                          processor_id: "issfr_charge",
                          fraud_type: EarlyFraudWarning::FRAUD_TYPE_MISC,
                          charge_risk_level: EarlyFraudWarning::CHARGE_RISK_LEVEL_ELEVATED,
                          resolution: EarlyFraudWarning::RESOLUTION_RESOLVED_IGNORED,
                          created_at: 2.hours.ago)
      oldest_efw = create(:early_fraud_warning,
                          purchase: oldest_purchase,
                          processor_id: "issfr_oldest",
                          fraud_type: EarlyFraudWarning::FRAUD_TYPE_MADE_WITH_STOLEN_CARD,
                          charge_risk_level: EarlyFraudWarning::CHARGE_RISK_LEVEL_ELEVATED,
                          created_at: 3.hours.ago)
      create(:early_fraud_warning,
             purchase: disputed_purchase,
             processor_id: "issfr_too_old",
             created_at: 100.days.ago)
      create(:early_fraud_warning, processor_id: "issfr_other")

      get :radar_stats, params: { user_id: seller.external_id, limit: 2 }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["radar_stats"]).to eq(
        {
          successful_purchases: 3,
          efw_count: 3,
          efw_by_fraud_type: {
            EarlyFraudWarning::FRAUD_TYPE_MADE_WITH_STOLEN_CARD => 2,
            EarlyFraudWarning::FRAUD_TYPE_MISC => 1,
          },
          efw_with_elevated_risk: 2,
          efw_with_highest_risk: 1,
          dispute_count: 1,
          dispute_rate: 33.33,
        }.as_json
      )
      expect(recent_efw_purchase_ids).to eq([newest_purchase.external_id, "CH-#{charge.external_id}"])
      expect(response.parsed_body["recent_efws"].first).to include(
        "purchase_id" => newest_purchase.external_id,
        "fraud_type" => EarlyFraudWarning::FRAUD_TYPE_MADE_WITH_STOLEN_CARD,
        "charge_risk_level" => EarlyFraudWarning::CHARGE_RISK_LEVEL_HIGHEST,
        "resolution" => EarlyFraudWarning::RESOLUTION_UNKNOWN,
        "created_at" => newest_efw.created_at.as_json
      )
      expect(response.parsed_body["recent_efws"].second).to include(
        "purchase_id" => "CH-#{charge.external_id}",
        "fraud_type" => EarlyFraudWarning::FRAUD_TYPE_MISC,
        "charge_risk_level" => EarlyFraudWarning::CHARGE_RISK_LEVEL_ELEVATED,
        "resolution" => EarlyFraudWarning::RESOLUTION_RESOLVED_IGNORED,
        "created_at" => charge_efw.created_at.as_json
      )
      cursor = response.parsed_body["pagination"]["next"]
      expect(cursor).to be_present
      expect(response.parsed_body["pagination"]["limit"]).to eq(2)
      expected_radar_stats = response.parsed_body["radar_stats"]

      get :radar_stats, params: { user_id: seller.external_id, limit: 2, cursor: }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["radar_stats"]).to eq(expected_radar_stats)
      expect(recent_efw_purchase_ids).to eq([oldest_purchase.external_id])
      expect(response.parsed_body["recent_efws"].first["created_at"]).to eq(oldest_efw.created_at.as_json)
      expect(response.parsed_body["pagination"]).to eq({ "next" => nil, "limit" => 2 })
    end

    it "returns bad request when the cursor is invalid" do
      user = create(:user)

      get :radar_stats, params: { user_id: user.external_id, cursor: "invalid" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "invalid cursor" }.as_json)
    end

    include_examples "supports user lookup by user_id", :radar_stats, method: :get
  end

  describe "GET purchases" do
    include_examples "admin api authorization required", :get, :purchases

    before do
      stub_const("GUMROAD_ADMIN_ID", admin_user.id)
      allow(Radar::ChargeRiskLevelService).to receive(:fetch_bulk).and_return({})
    end

    let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }

    def purchase_ids
      response.parsed_body["purchases"].map { _1["id"] }
    end

    it "returns bad request when neither user_id nor email is provided" do
      get :purchases

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :purchases, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns an empty list with cursor pagination metadata" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "success" => true,
        "user_id" => user.external_id,
        "purchases" => [],
        "pagination" => { "next" => nil, "limit" => 20 }
      )
    end

    it "looks up soft-deleted users" do
      user = create(:user, :deleted)

      get :purchases, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
    end

    it "does not write an admin audit log" do
      user = create(:user)

      expect do
        get :purchases, params: { user_id: user.external_id }
      end.not_to change { AdminApiAuditLog.count }
    end

    it "returns purchases matched by purchaser_id and by email, newest first" do
      buyer = create(:user, email: "buyer@example.com")
      anonymous_match = create(:purchase, email: buyer.email, created_at: 3.hours.ago)
      logged_in = create(:purchase, purchaser: buyer, email: "other@example.com", created_at: 2.hours.ago)
      newest = create(:purchase, purchaser: buyer, email: buyer.email, created_at: 1.hour.ago)
      create(:purchase, email: "someone-else@example.com", created_at: 30.minutes.ago)

      get :purchases, params: { user_id: buyer.external_id }

      expect(response).to have_http_status(:ok)
      expect(purchase_ids).to eq([newest, logged_in, anonymous_match].map { _1.external_id_numeric.to_s })
    end

    it "serializes each row with the shared purchase payload" do
      buyer = create(:user, email: "buyer@example.com")
      seller = create(:user, email: "seller@example.com")
      product = create(:product, user: seller, name: "Investigation guide")
      purchase = create(:purchase, purchaser: buyer, seller:, link: product, email: buyer.email, price_cents: 12_34)

      get :purchases, params: { user_id: buyer.external_id }

      payload = response.parsed_body["purchases"].first
      expect(payload).to include(
        "id" => purchase.external_id_numeric.to_s,
        "email" => buyer.email,
        "seller_email" => "seller@example.com",
        "seller" => {
          "id" => seller.external_id,
          "email" => "seller@example.com",
          "name" => seller.name,
        },
        "product_name" => "Investigation guide",
        "price_cents" => 12_34,
        "purchase_state" => "successful"
      )
    end

    it "serializes nil seller fields when a purchase has no seller" do
      buyer = create(:user, email: "buyer@example.com")
      purchase = create(:free_purchase, purchaser: buyer, email: buyer.email)
      purchase.update_columns(seller_id: nil)

      get :purchases, params: { user_id: buyer.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["purchases"].first).to include(
        "id" => purchase.external_id_numeric.to_s,
        "seller_email" => nil,
        "seller" => nil
      )
    end

    it "filters by a single purchase_state" do
      buyer = create(:user)
      successful = create(:purchase, purchaser: buyer)
      create(:failed_purchase, purchaser: buyer)

      get :purchases, params: { user_id: buyer.external_id, status: "successful" }

      expect(purchase_ids).to eq([successful.external_id_numeric.to_s])
    end

    it "filters by multiple purchase states from a comma-separated list" do
      buyer = create(:user)
      successful = create(:purchase, purchaser: buyer, created_at: 2.hours.ago)
      failed = create(:failed_purchase, purchaser: buyer, created_at: 1.hour.ago)
      create(:purchase, purchaser: buyer, purchase_state: "not_charged", created_at: 30.minutes.ago)

      get :purchases, params: { user_id: buyer.external_id, status: "successful,failed" }

      expect(purchase_ids).to eq([failed, successful].map { _1.external_id_numeric.to_s })
    end

    it "rejects an unknown status value" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id, status: "not_a_state" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to start_with("status must be one of")
    end

    it "rejects a comma-only status value instead of silently returning an empty list" do
      buyer = create(:user)
      create(:purchase, purchaser: buyer)

      get :purchases, params: { user_id: buyer.external_id, status: "," }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to start_with("status must be one of")
    end

    it "accepts every state defined on the Purchase state machine, including preorder_concluded_unsuccessfully" do
      buyer = create(:user)
      purchase = create(:purchase, purchaser: buyer)
      purchase.update_column(:purchase_state, "preorder_concluded_unsuccessfully")

      get :purchases, params: { user_id: buyer.external_id, status: "preorder_concluded_unsuccessfully" }

      expect(response).to have_http_status(:ok)
      expect(purchase_ids).to eq([purchase.external_id_numeric.to_s])
    end

    it "filters by a created_at window using ISO 8601 timestamps" do
      buyer = create(:user)
      too_old = create(:purchase, purchaser: buyer, created_at: 3.days.ago)
      in_window = create(:purchase, purchaser: buyer, created_at: 1.day.ago)
      too_new = create(:purchase, purchaser: buyer, created_at: 1.hour.ago)

      get :purchases, params: {
        user_id: buyer.external_id,
        start_at: 2.days.ago.iso8601,
        end_at: 6.hours.ago.iso8601
      }

      expect(purchase_ids).to eq([in_window.external_id_numeric.to_s])
      expect(purchase_ids).not_to include(too_old.external_id_numeric.to_s, too_new.external_id_numeric.to_s)
    end

    it "rejects an unparseable start_at" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id, start_at: "yesterday" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "start_at must be a valid ISO 8601 timestamp" }.as_json)
    end

    it "rejects an unparseable end_at" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id, end_at: "soon" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "end_at must be a valid ISO 8601 timestamp" }.as_json)
    end

    it "filters by chargedback=true" do
      buyer = create(:user)
      clean = create(:purchase, purchaser: buyer)
      chargedback = create(:purchase, purchaser: buyer, chargeback_date: 1.day.ago)

      get :purchases, params: { user_id: buyer.external_id, chargedback: true }

      expect(purchase_ids).to eq([chargedback.external_id_numeric.to_s])
      expect(purchase_ids).not_to include(clean.external_id_numeric.to_s)
    end

    it "filters by chargedback=false" do
      buyer = create(:user)
      clean = create(:purchase, purchaser: buyer)
      create(:purchase, purchaser: buyer, chargeback_date: 1.day.ago)

      get :purchases, params: { user_id: buyer.external_id, chargedback: false }

      expect(purchase_ids).to eq([clean.external_id_numeric.to_s])
    end

    it "rejects an empty chargedback value instead of silently filtering to chargedback=false" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id, chargedback: "" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "chargedback must be true or false" }.as_json)
    end

    it "rejects an empty has_early_fraud_warning value" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id, has_early_fraud_warning: "" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "has_early_fraud_warning must be true or false" }.as_json)
    end

    it "rejects an unparseable has_affiliate value" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id, has_affiliate: "" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "has_affiliate must be true or false" }.as_json)
    end

    it "filters by has_early_fraud_warning=true" do
      buyer = create(:user)
      flagged = create(:purchase, purchaser: buyer)
      create(:early_fraud_warning, purchase: flagged)
      create(:purchase, purchaser: buyer)

      get :purchases, params: { user_id: buyer.external_id, has_early_fraud_warning: true }

      expect(purchase_ids).to eq([flagged.external_id_numeric.to_s])
    end

    it "filters by has_early_fraud_warning=false" do
      buyer = create(:user)
      flagged = create(:purchase, purchaser: buyer)
      create(:early_fraud_warning, purchase: flagged)
      clean = create(:purchase, purchaser: buyer)

      get :purchases, params: { user_id: buyer.external_id, has_early_fraud_warning: false }

      expect(purchase_ids).to eq([clean.external_id_numeric.to_s])
    end

    it "filters by has_affiliate=true" do
      buyer = create(:user)
      seller = create(:user)
      product = create(:product, user: seller)
      affiliate = create(:direct_affiliate, seller:, affiliate_user: create(:user))
      with_affiliate = create(:purchase, purchaser: buyer, seller:, link: product, affiliate:)
      create(:purchase, purchaser: buyer)

      get :purchases, params: { user_id: buyer.external_id, has_affiliate: true }

      expect(purchase_ids).to eq([with_affiliate.external_id_numeric.to_s])
    end

    it "filters by stripe_fingerprint" do
      buyer = create(:user)
      matching = create(:purchase, purchaser: buyer, stripe_fingerprint: "fp_shared")
      create(:purchase, purchaser: buyer, stripe_fingerprint: "fp_other")

      get :purchases, params: { user_id: buyer.external_id, stripe_fingerprint: "fp_shared" }

      expect(purchase_ids).to eq([matching.external_id_numeric.to_s])
    end

    it "filters by ip_address" do
      buyer = create(:user)
      matching = create(:purchase, purchaser: buyer, ip_address: "203.0.113.7")
      create(:purchase, purchaser: buyer, ip_address: "198.51.100.4")

      get :purchases, params: { user_id: buyer.external_id, ip_address: "203.0.113.7" }

      expect(purchase_ids).to eq([matching.external_id_numeric.to_s])
    end

    it "scopes results to the requested user" do
      buyer = create(:user)
      other_buyer = create(:user)
      mine = create(:purchase, purchaser: buyer)
      create(:purchase, purchaser: other_buyer)

      get :purchases, params: { user_id: buyer.external_id }

      expect(purchase_ids).to eq([mine.external_id_numeric.to_s])
    end

    it "skips the email branch when the user has no email so NULL-email purchases are not leaked" do
      oauth_buyer = create(:user, provider: "google_oauth2", google_uid: "g-uid")
      oauth_buyer.update_columns(email: nil)
      own_purchase = create(:purchase, purchaser: oauth_buyer)
      unrelated = create(:purchase)
      unrelated.update_columns(email: nil)

      get :purchases, params: { user_id: oauth_buyer.external_id }

      expect(response).to have_http_status(:ok)
      expect(purchase_ids).to eq([own_purchase.external_id_numeric.to_s])
      expect(purchase_ids).not_to include(unrelated.external_id_numeric.to_s)
    end

    it "paginates purchases with a cursor" do
      buyer = create(:user)
      newest = create(:purchase, purchaser: buyer, created_at: 1.hour.ago)
      middle = create(:purchase, purchaser: buyer, created_at: 2.hours.ago)
      oldest = create(:purchase, purchaser: buyer, created_at: 3.hours.ago)

      get :purchases, params: { user_id: buyer.external_id, limit: 2 }

      expect(response).to have_http_status(:ok)
      expect(purchase_ids).to eq([newest, middle].map { _1.external_id_numeric.to_s })
      cursor = response.parsed_body["pagination"]["next"]
      expect(cursor).to be_present
      expect(response.parsed_body["pagination"]["limit"]).to eq(2)

      get :purchases, params: { user_id: buyer.external_id, limit: 2, cursor: }

      expect(response).to have_http_status(:ok)
      expect(purchase_ids).to eq([oldest.external_id_numeric.to_s])
      expect(response.parsed_body["pagination"]).to eq({ "next" => nil, "limit" => 2 })
    end

    it "returns bad request when the cursor is invalid" do
      user = create(:user)

      get :purchases, params: { user_id: user.external_id, cursor: "invalid" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "invalid cursor" }.as_json)
    end

    include_examples "supports user lookup by user_id", :purchases, method: :get
  end

  describe "GET related" do
    include_examples "admin api authorization required", :get, :related

    before { stub_const("GUMROAD_ADMIN_ID", admin_user.id) }

    def credit_card_with_fingerprint(fingerprint)
      CreditCard.create!(
        stripe_fingerprint: fingerprint,
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        stripe_customer_id: "cus_#{SecureRandom.hex(6)}",
        expiry_month: 12,
        expiry_year: 2030,
        charge_processor_id: StripeChargeProcessor.charge_processor_id
      )
    end

    def related_user_payload(user)
      response.parsed_body["related_users"].find { _1["id"] == user.external_id }
    end

    it "returns bad request when neither user_id nor email is provided" do
      get :related

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :related, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "rejects unknown signal values" do
      user = create(:user)

      get :related, params: { user_id: user.external_id, signals: "ip,bogus" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "signals contains invalid value: bogus" }.as_json)
    end

    it "rejects a comma-only signals value" do
      user = create(:user)

      get :related, params: { user_id: user.external_id, signals: ",,," }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "signals contains invalid value: ,,," }.as_json)
    end

    it "returns the full default-signals response" do
      target = create(:user,
                      account_created_ip: "1.2.3.4",
                      current_sign_in_ip: nil,
                      last_sign_in_ip: nil,
                      payment_address: "shared-payment@example.com",
                      credit_card: credit_card_with_fingerprint("fp_shared"))
      ip_match = create(:user, account_created_ip: "1.2.3.4", current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: nil)
      payment_match = create(:user, account_created_ip: nil, current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: "shared-payment@example.com")
      card_match = create(:user, account_created_ip: nil, current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: nil, credit_card: credit_card_with_fingerprint("fp_shared"))

      get :related, params: { user_id: target.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "success" => true,
        "user_id" => target.external_id,
        "signals_evaluated" => %w[ip payment_address card_fingerprint],
        "per_signal_limit" => 50,
        "truncated" => {
          "ip" => false,
          "payment_address" => false,
          "card_fingerprint" => false,
        }
      )
      expect(response.parsed_body["related_users"].map { _1["id"] }).to contain_exactly(ip_match.external_id, payment_match.external_id, card_match.external_id)
      expect(related_user_payload(ip_match)["relations"]).to contain_exactly(
        {
          "signal" => "ip",
          "shared_value" => "1.2.3.4",
          "via" => ["account_created_ip"],
        }
      )
      expect(related_user_payload(payment_match)["relations"]).to eq([
                                                                       {
                                                                         "signal" => "payment_address",
                                                                         "shared_value" => "shared-payment@example.com",
                                                                       }
                                                                     ])
      expect(related_user_payload(card_match)["relations"]).to eq([
                                                                    {
                                                                      "signal" => "card_fingerprint",
                                                                      "shared_value" => nil,
                                                                    }
                                                                  ])
    end

    it "scopes related users to the requested signals" do
      target = create(:user, account_created_ip: "1.2.3.4", current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: "shared-payment@example.com")
      ip_match = create(:user, account_created_ip: "1.2.3.4", current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: nil)
      payment_match = create(:user, account_created_ip: nil, current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: "shared-payment@example.com")

      get :related, params: { user_id: target.external_id, signals: "ip" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["signals_evaluated"]).to eq(["ip"])
      expect(response.parsed_body["related_users"].map { _1["id"] }).to eq([ip_match.external_id])
      expect(response.parsed_body["related_users"].map { _1["id"] }).not_to include(payment_match.external_id)
    end

    it "applies the per-signal limit and reports truncation" do
      target = create(:user, account_created_ip: "1.2.3.4", current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: nil)
      create_list(:user, 3, account_created_ip: "1.2.3.4", current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: nil)

      get :related, params: { user_id: target.external_id, signals: "ip", limit: 1 }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["per_signal_limit"]).to eq(1)
      expect(response.parsed_body["related_users"].length).to eq(1)
      expect(response.parsed_body["truncated"]).to eq("ip" => true)
    end

    it "includes each related user's risk state" do
      target = create(:user, account_created_ip: "1.2.3.4", current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: nil)
      related = create(:user, account_created_ip: "1.2.3.4", current_sign_in_ip: nil, last_sign_in_ip: nil, payment_address: nil, user_risk_state: "suspended_for_fraud")
      create(:comment, commentable: related, comment_type: Comment::COMMENT_TYPE_SUSPENDED, created_at: 1.hour.ago)

      get :related, params: { user_id: target.external_id, signals: "ip" }

      expect(response).to have_http_status(:ok)
      expect(related_user_payload(related)["risk_state"]).to eq(Admin::UserRiskStatePresenter.new(related).props.as_json)
    end

    it "keeps related user enrichment queries bounded" do
      target = create(:user,
                      account_created_ip: "1.2.3.4",
                      current_sign_in_ip: nil,
                      last_sign_in_ip: nil,
                      payment_address: "shared-payment@example.com",
                      credit_card: credit_card_with_fingerprint("fp_shared"))
      5.times do
        related = create(:user,
                         account_created_ip: "1.2.3.4",
                         current_sign_in_ip: nil,
                         last_sign_in_ip: nil,
                         payment_address: "shared-payment@example.com",
                         credit_card: credit_card_with_fingerprint("fp_shared"))
        create(:comment, commentable: related, comment_type: Comment::COMMENT_TYPE_SUSPENDED)
      end

      select_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s.squish
        next if payload[:name] == "SCHEMA"
        next unless sql.start_with?("SELECT")
        next if sql.include?("`admin_api_tokens`")
        next if sql.include?("`oauth_access_tokens`")

        select_queries << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :related, params: { user_id: target.external_id }
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["related_users"].length).to eq(5)
      expect(select_queries.length).to be <= 8, "expected at most 8 SELECTs but got #{select_queries.length}:\n#{select_queries.join("\n")}"
    end

    include_examples "supports user lookup by user_id", :related, method: :get
  end

  describe "GET suspension" do
    include_examples "admin api authorization required", :get, :suspension

    it "returns compliant status for an unsuspended user" do
      user = create(:compliant_user, email: "seller@example.com")

      get :suspension, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "Compliant",
        updated_at: nil,
        appeal_url: nil
      }.as_json)
    end

    it "returns suspended status with the latest status comment timestamp" do
      user = create(:tos_user, email: "suspended@example.com")
      comment = create(:comment, commentable: user, comment_type: Comment::COMMENT_TYPE_SUSPENDED, created_at: 2.days.ago)

      get :suspension, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "Suspended",
        updated_at: comment.created_at.as_json,
        appeal_url: nil
      }.as_json)
    end

    it "returns a bad request when email is missing" do
      get :suspension

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :suspension, params: { email: "missing@example.com" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns not found when user_id matches a soft-deleted user" do
      user = create(:compliant_user)
      user.mark_deleted!

      get :suspension, params: { user_id: user.external_id }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    include_examples "supports user lookup by user_id", :suspension, method: :get, build_user: -> { create(:compliant_user) }
  end

  describe "GET social_connections" do
    include_examples "admin api authorization required", :get, :social_connections

    it "returns the user's verified social connections with the shared-identity count" do
      user = create(:user, email: "seller@example.com")
      verification = create(:social_connect_verification, user:, platform: "twitter", uid: "shared-uid", handle: "seller")
      create(:social_connect_verification, platform: "twitter", uid: "shared-uid")

      get :social_connections, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        latest_shadow_evaluation: nil,
        social_connections: [
          {
            platform: "twitter",
            uid: "shared-uid",
            handle: "seller",
            currently_linked: false,
            account_created_at: verification.account_created_at.iso8601,
            follower_count: verification.follower_count,
            post_count: verification.post_count,
            last_posted_at: verification.last_posted_at.iso8601,
            last_verified_at: verification.last_verified_at.iso8601,
            superseded_at: nil,
            shared_identity_user_count: 1
          }
        ]
      }.as_json)
    end

    it "reports currently_linked from the user's live twitter identity, not the retained verification row" do
      user = create(:user, email: "seller@example.com", twitter_user_id: "12345")
      create(:social_connect_verification, user:, platform: "twitter", uid: "12345", handle: "seller")

      get :social_connections, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["social_connections"].sole).to include("uid" => "12345", "currently_linked" => true)

      user.update!(twitter_user_id: nil)

      get :social_connections, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["social_connections"].sole).to include("uid" => "12345", "currently_linked" => false)
    end

    it "lists a superseded twitter identity after the current one, still counting its shared identity" do
      user = create(:user, email: "seller@example.com", twitter_user_id: "new-uid")
      superseded = create(:social_connect_verification, user:, platform: "twitter", uid: "old-uid", superseded_at: 1.day.ago, last_verified_at: 1.hour.ago)
      create(:social_connect_verification, user:, platform: "twitter", uid: "new-uid", last_verified_at: 2.days.ago)
      create(:social_connect_verification, platform: "twitter", uid: "old-uid")

      # Batched lookup — do not call the per-row shared_identity_user_ids helper.
      expect_any_instance_of(SocialConnectVerification).not_to receive(:shared_identity_user_ids)

      get :social_connections, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      connections = response.parsed_body["social_connections"].map { _1.slice("uid", "currently_linked", "superseded_at", "shared_identity_user_count") }
      expect(connections).to eq([
                                  { "uid" => "new-uid", "currently_linked" => true, "superseded_at" => nil, "shared_identity_user_count" => 0 },
                                  { "uid" => "old-uid", "currently_linked" => false, "superseded_at" => superseded.superseded_at.iso8601, "shared_identity_user_count" => 1 },
                                ])
    end

    it "reports currently_linked false when the user is linked to a different twitter account than the one verified" do
      user = create(:user, email: "seller@example.com", twitter_user_id: "99999")
      create(:social_connect_verification, user:, platform: "twitter", uid: "12345")

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["social_connections"].sole).to include("uid" => "12345", "currently_linked" => false)
    end

    it "reports currently_linked from the user's live youtube identity" do
      user = create(:user, email: "seller@example.com")
      create(:user_youtube_identity, user:, channel_id: "UC123")
      create(:social_connect_verification, user:, platform: "youtube", uid: "UC123", handle: "creator")

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["social_connections"].sole).to include("uid" => "UC123", "currently_linked" => true)

      user.youtube_identity.destroy!

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["social_connections"].sole).to include("uid" => "UC123", "currently_linked" => false)
    end

    it "leaves out Instagram, live or superseded, because reviews may not use it" do
      user = create(:user, email: "seller@example.com")
      create(:user_instagram_identity, user:, instagram_user_id: "17841400000000000")
      create(:social_connect_verification, user:, platform: "instagram", uid: "17841400000000000", handle: "gumroad")
      create(:social_connect_verification, user:, platform: "instagram", uid: "17841400000000001", superseded_at: 1.day.ago)
      create(:social_connect_verification, user:, platform: "twitter", uid: "123")

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["social_connections"].map { _1["platform"] }).to eq(["twitter"])
      expect(response.body).not_to include("17841400000000000")
      expect(Event.where(user_id: user.id, event_name: "social_connect_reviewed").pluck(:parent_referrer)).not_to include("instagram")
    end

    it "reports currently_linked from the user's live TikTok identity" do
      user = create(:user, email: "seller@example.com")
      create(:user_tiktok_identity, user:, tiktok_open_id: "open-123")
      create(:social_connect_verification, user:, platform: "tiktok", uid: "open-123", handle: "gumroad")

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["social_connections"].sole).to include("uid" => "open-123", "currently_linked" => true)

      user.tiktok_identity.destroy!

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["social_connections"].sole).to include("uid" => "open-123", "currently_linked" => false)
    end

    it "returns only the latest dated shadow evidence without evaluating or changing the seller" do
      user = create(:user, email: "seller@example.com")
      verification = create(:social_connect_verification, user:)
      latest = create(:social_score_shadow_evaluation, user:, evaluated_on: Date.new(2026, 9, 2),
                                                       created_at: Time.utc(2026, 9, 3, 12), score: 70, would_have_released: true,
                                                       signals: { "platform" => "twitter", "components" => { "followers" => 25 } })
      create(:social_score_shadow_evaluation, user:, evaluated_on: Date.new(2026, 9, 1), created_at: latest.created_at)
      create(:social_score_shadow_evaluation, evaluated_on: Date.new(2026, 9, 4), score: 85)
      original_attributes = user.attributes
      original_evaluations = SocialScoreShadowEvaluation.order(:id).map(&:attributes)
      expect(SocialScoreShadowEvaluationService).not_to receive(:new)

      get :social_connections, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["latest_shadow_evaluation"]).to eq({
                                                                       "mode" => "historical_shadow",
                                                                       "notice" => "Stored shadow evidence only; not current eligibility or payout authorization.",
                                                                       "evaluated_on" => "2026-09-02",
                                                                       "recorded_at" => "2026-09-03T12:00:00Z",
                                                                       "score" => 70,
                                                                       "unpaid_balance_cents" => latest.unpaid_balance_cents,
                                                                       "would_have_released" => true,
                                                                       "hold_source" => latest.hold_source,
                                                                       "signals" => latest.signals,
                                                                     })
      expect(response.parsed_body["social_connections"].sole["uid"]).to eq(verification.uid)
      expect(user.reload.attributes).to eq(original_attributes)
      expect(SocialScoreShadowEvaluation.order(:id).map(&:attributes)).to eq(original_evaluations)
    end

    it "returns no shadow evidence when the only stored evaluation was scored from Instagram" do
      user = create(:user, email: "seller@example.com")
      create(:social_score_shadow_evaluation, user:, evaluated_on: Date.new(2026, 9, 2), score: 60, would_have_released: true,
                                              signals: { "platform" => "instagram", "handle" => "gumroad", "components" => { "followers" => 25 } })

      expect { get :social_connections, params: { email: user.email } }.not_to change(SocialScoreShadowEvaluation, :count)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["latest_shadow_evaluation"]).to be_nil
      expect(response.body).not_to include("instagram")
    end

    it "returns the newest shadow evidence not scored from Instagram when a later one was" do
      user = create(:user, email: "seller@example.com")
      older = create(:social_score_shadow_evaluation, user:, evaluated_on: Date.new(2026, 9, 1), score: 70,
                                                      signals: { "platform" => "twitter", "handle" => "gumroad" })
      create(:social_score_shadow_evaluation, user:, evaluated_on: Date.new(2026, 8, 31), score: 40, signals: { "platform" => "youtube" })
      create(:social_score_shadow_evaluation, user:, evaluated_on: Date.new(2026, 9, 2), score: 60,
                                              signals: { "platform" => "instagram", "handle" => "gumroad" })

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["latest_shadow_evaluation"]).to include("evaluated_on" => "2026-09-01", "score" => 70, "signals" => older.signals)
      expect(response.body).not_to include("instagram")
    end

    it "returns the latest shadow evidence when it recorded no scored account" do
      user = create(:user, email: "seller@example.com")
      create(:social_score_shadow_evaluation, user:, evaluated_on: Date.new(2026, 9, 2), signals: nil)

      get :social_connections, params: { email: user.email }

      expect(response.parsed_body["latest_shadow_evaluation"]).to include("evaluated_on" => "2026-09-02", "signals" => nil)
    end

    it "returns null without creating an evaluation when only another seller has evidence" do
      user = create(:user, email: "seller@example.com")
      create(:social_score_shadow_evaluation)
      expect(SocialScoreShadowEvaluationService).not_to receive(:new)

      expect { get :social_connections, params: { email: user.email } }.not_to change(SocialScoreShadowEvaluation, :count)

      expect(response.parsed_body).to include("latest_shadow_evaluation" => nil, "social_connections" => [])
    end

    it "returns an empty list for a user with no connections" do
      user = create(:user, email: "seller@example.com")

      get :social_connections, params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, user_id: user.external_id, social_connections: [], latest_shadow_evaluation: nil }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :social_connections, params: { email: "missing@example.com" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end
  end

  describe "GET unpaid_balance" do
    include_examples "admin api authorization required", :get, :unpaid_balance

    let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }
    let(:user) { create(:tos_user, email: "seller@example.com") }
    let(:product) { create(:product, user:) }

    def create_purchase_for_unpaid_balance(seller:, product:, balance:, price_cents:, gumroad_tax_cents: 0, **attributes)
      create(:purchase,
             {
               seller:,
               link: product,
               purchase_success_balance: balance,
               price_cents:,
               gumroad_tax_cents:,
               total_transaction_cents: price_cents + gumroad_tax_cents
             }.merge(attributes))
    end

    it "returns count and total for refundable purchases on unpaid balances" do
      unpaid_balance = create(:balance, user:)
      matching_purchase = create_purchase_for_unpaid_balance(seller: user, product:, balance: unpaid_balance, price_cents: 15_00, gumroad_tax_cents: 2_00)
      create(:refund, purchase: matching_purchase, amount_cents: 5_00, gumroad_tax_cents: 1_00)

      paid_balance = create(:balance, user:)
      paid_balance.mark_processing!
      paid_balance.mark_paid!
      create_purchase_for_unpaid_balance(seller: user, product:, balance: paid_balance, price_cents: 20_00)
      create(:purchase, seller: user, link: product, price_cents: 30_00, purchase_success_balance: nil)
      create_purchase_for_unpaid_balance(seller: user, product:, balance: unpaid_balance, price_cents: 40_00, stripe_refunded: true)
      other_user = create(:tos_user)
      create_purchase_for_unpaid_balance(seller: other_user, product: create(:product, user: other_user), balance: create(:balance, user: other_user), price_cents: 50_00)

      get :unpaid_balance, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        count: 1,
        total: 11_00,
        total_amount_cents: 11_00,
        currency: "usd"
      }.as_json)
    end

    it "returns zero totals when no purchases match the refund worker query" do
      get :unpaid_balance, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        count: 0,
        total: 0,
        total_amount_cents: 0,
        currency: "usd"
      }.as_json)
    end

    it "returns a bad request when user lookup params are missing" do
      get :unpaid_balance

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "does not write an admin audit log" do
      expect do
        get :unpaid_balance, params: { user_id: user.external_id }
      end.not_to change { AdminApiAuditLog.count }
    end

    include_examples "supports user lookup by user_id", :unpaid_balance, method: :get, build_user: -> { create(:tos_user) }
  end

  describe "POST refund_balance" do
    let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }
    let(:user) { create(:tos_user, email: "seller@example.com") }
    let(:balance) { create(:balance, user:) }
    let(:product) { create(:product, user:) }
    let!(:purchase) do
      create(:purchase,
             seller: user,
             link: product,
             purchase_success_balance: balance,
             price_cents: 12_34,
             gumroad_tax_cents: 1_00,
             total_transaction_cents: 13_34)
    end

    include_examples "admin api authorization required", :post, :refund_balance, {
      user_id: "missing",
      expected_email: "seller@example.com",
      expected_purchase_count: 0,
      expected_total_amount_cents: 0
    }

    def refund_balance_params(user, overrides = {})
      summary = RefundUnpaidPurchasesWorker.unpaid_balance_summary_for(user)
      {
        user_id: user.external_id,
        expected_email: user.email,
        expected_purchase_count: summary[:count],
        expected_total_amount_cents: summary[:total_amount_cents]
      }.merge(overrides)
    end

    it "returns 400 when user_id is missing" do
      post :refund_balance, params: {
        expected_email: user.email,
        expected_purchase_count: 1,
        expected_total_amount_cents: 13_34
      }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 400 when expected_email is missing" do
      post :refund_balance, params: refund_balance_params(user).except(:expected_email)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "expected_email is required" }.as_json)
    end

    it "returns 400 when expected_purchase_count is missing" do
      post :refund_balance, params: refund_balance_params(user).except(:expected_purchase_count)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "expected_purchase_count is required" }.as_json)
    end

    it "returns 400 when an expected value is not a non-negative integer" do
      post :refund_balance, params: refund_balance_params(user, expected_total_amount_cents: "12.34")

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "expected_total_amount_cents must be a non-negative integer" }.as_json)
    end

    it "returns 422 when the user is not suspended" do
      user.update!(user_risk_state: "compliant")

      expect do
        post :refund_balance, params: refund_balance_params(user)
      end.not_to change { RefundUnpaidPurchasesWorker.jobs.size }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq({ success: false, message: "User must be suspended to refund unpaid purchases" }.as_json)
    end

    it "returns 409 with current values when the expected count or total is stale" do
      expect do
        post :refund_balance, params: refund_balance_params(user, expected_total_amount_cents: 1)
      end.not_to change { RefundUnpaidPurchasesWorker.jobs.size }

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({
        success: false,
        user_id: user.external_id,
        message: "Expected unpaid balance does not match current unpaid balance",
        current: {
          count: 1,
          total: 13_34,
          total_amount_cents: 13_34,
          currency: "usd"
        }
      }.as_json)
    end

    it "enqueues a refund worker when the expected values match" do
      expect do
        post :refund_balance, params: refund_balance_params(user)
      end.to change { RefundUnpaidPurchasesWorker.jobs.size }.by(1)
        .and change { AdminApiAuditLog.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "queued",
        message: "Refund balance queued",
        count: 1,
        total: 13_34,
        total_amount_cents: 13_34,
        currency: "usd"
      }.as_json)
      expect(RefundUnpaidPurchasesWorker).to have_enqueued_sidekiq_job(user.id, admin_user.id)
      expect(AdminApiAuditLog.last).to have_attributes(
        action: "users.refund_balance",
        actor_user_id: admin_user.id,
        target_type: "User",
        target_id: user.id,
        response_status: 200
      )
    end

    include_examples "requires user_id for user mutation",
                     :refund_balance,
                     extra_params: { expected_email: "seller@example.com", expected_purchase_count: 0, expected_total_amount_cents: 0 }
    include_examples "checks expected_email for user mutation",
                     :refund_balance,
                     build_user: -> { create(:tos_user) },
                     extra_params: { expected_purchase_count: 0, expected_total_amount_cents: 0 }
  end

  describe "GET credits" do
    let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }
    let(:user) { create(:user) }

    include_examples "admin api authorization required", :get, :credits

    def credit_ids
      response.parsed_body["credits"].map { _1["id"] }
    end

    it "returns bad request when neither user_id nor email is provided" do
      get :credits

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "email, user_id, or username is required" }.as_json)
    end

    it "returns not found when the user does not exist" do
      get :credits, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns an empty list with cursor pagination metadata" do
      get :credits, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "success" => true,
        "user_id" => user.external_id,
        "credits" => [],
        "pagination" => { "next" => nil, "limit" => 20 }
      )
    end

    it "looks up soft-deleted users" do
      deleted_user = create(:user, :deleted)

      get :credits, params: { user_id: deleted_user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to eq(deleted_user.external_id)
    end

    it "lists credits newest first with the crediting user, amount, and reason" do
      older = Credit.create_for_credit!(user:, amount_cents: 500, crediting_user: admin_user, reason: "Older goodwill")
      older.update_columns(created_at: 2.hours.ago)
      newer = Credit.create_for_credit!(user:, amount_cents: 1500, crediting_user: admin_user, reason: "Newer goodwill")

      get :credits, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(credit_ids).to eq([newer.id.to_s, older.id.to_s])
      expect(response.parsed_body["credits"].first).to eq(
        "id" => newer.id.to_s,
        "amount_cents" => 1500,
        "reason" => "Newer goodwill",
        "crediting_user_id" => admin_user.external_id,
        "created_at" => newer.created_at.iso8601
      )
    end

    it "surfaces zero-amount and system-generated credits, with a null crediting_user_id for the latter" do
      zero = Credit.create_for_credit!(user:, amount_cents: 0, crediting_user: admin_user, reason: "Engineering script leftover")
      system_credit = Credit.create_for_credit!(user:, amount_cents: 250, crediting_user: admin_user, reason: nil)
      system_credit.update_columns(crediting_user_id: nil)

      get :credits, params: { user_id: user.external_id }

      payloads = response.parsed_body["credits"].index_by { _1["id"] }
      expect(payloads[zero.id.to_s]).to include("amount_cents" => 0, "crediting_user_id" => admin_user.external_id)
      expect(payloads[system_credit.id.to_s]).to include("crediting_user_id" => nil, "reason" => nil)
    end

    it "returns bad request when the cursor is invalid" do
      get :credits, params: { user_id: user.external_id, cursor: "invalid" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "invalid cursor" }.as_json)
    end

    it "preloads crediting users instead of issuing one query per credit" do
      3.times do |index|
        crediting_user = create(:admin_user, name: "Admin #{index}")
        Credit.create_for_credit!(user:, amount_cents: 100, crediting_user:, reason: "Goodwill #{index}")
      end
      select_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s.squish
        next if payload[:name] == "SCHEMA"
        next unless sql.start_with?("SELECT")
        next if sql.include?("`admin_api_tokens`")
        next if sql.include?("`oauth_access_tokens`")

        select_queries << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :credits, params: { user_id: user.external_id }
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["credits"].length).to eq(3)
      expect(select_queries.length).to be <= 4, "expected at most 4 SELECTs but got #{select_queries.length}:\n#{select_queries.join("\n")}"
    end

    include_examples "supports user lookup by user_id", :credits, method: :get
  end

  describe "POST add_credit" do
    let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }
    let(:user) { create(:user) }
    let(:reason) { "Goodwill for reported checkout bug" }

    include_examples "admin api authorization required", :post, :add_credit, { user_id: "missing", amount_cents: "1000", reason: "Goodwill" }

    it "returns 400 when user_id is missing" do
      post :add_credit, params: { email: user.email, amount_cents: "1000", reason: }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 404 when the user does not exist" do
      post :add_credit, params: { user_id: "missing", amount_cents: "1000", reason: }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns 400 when amount_cents is missing" do
      post :add_credit, params: { user_id: user.external_id, reason: }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "amount_cents is required" }.as_json)
    end

    it "returns 400 when amount_cents is not an integer" do
      post :add_credit, params: { user_id: user.external_id, amount_cents: "10.25", reason: }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "amount_cents must be an integer" }.as_json)
    end

    it "returns 400 when amount_cents is zero" do
      post :add_credit, params: { user_id: user.external_id, amount_cents: "0", reason: }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "amount_cents must not be zero" }.as_json)
    end

    it "returns 400 when reason is missing" do
      post :add_credit, params: { user_id: user.external_id, amount_cents: "1000" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "reason is required" }.as_json)
    end

    it "returns 400 when reason is blank" do
      post :add_credit, params: { user_id: user.external_id, amount_cents: "1000", reason: "   " }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "reason is required" }.as_json)
    end

    it "creates a credit with the reason and notifies the user" do
      mail = double(deliver_later: true)
      expect(ContactingCreatorMailer).to receive(:credit_notification).with(user.id, 1000, reason).and_return(mail)

      expect do
        post :add_credit, params: { user_id: user.external_id, amount_cents: "1000", reason: }
      end.to change { Credit.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)

      credit = Credit.last
      expect(credit).to have_attributes(user_id: user.id, amount_cents: 1000, reason:, crediting_user_id: admin_user.id)
      expect(response.parsed_body["credit"]).to include(
        "id" => credit.id.to_s,
        "amount_cents" => 1000,
        "reason" => reason,
        "crediting_user_id" => admin_user.external_id
      )
      expect(user.comments.reload.last.content).to eq("issued $10 credit — #{reason}.")
    end

    it "records an audit log attributed to the actor" do
      actor = create(:admin_user)
      plaintext_token = AdminApiToken.mint!(actor_user_id: actor.id)
      admin_api_token = AdminApiToken.find_by!(actor_user: actor, token_hash: AdminApiToken.hash_token(plaintext_token))
      request.headers["Authorization"] = "Bearer #{plaintext_token}"

      expect do
        post :add_credit, params: { user_id: user.external_id, amount_cents: "1000", reason: }
      end.to change { AdminApiAuditLog.count }.by(1)

      expect(Credit.last.crediting_user_id).to eq(actor.id)
      expect(AdminApiAuditLog.last).to have_attributes(
        action: "users.add_credit",
        actor_user_id: actor.id,
        admin_api_token_id: admin_api_token.id,
        target_type: "User",
        target_id: user.id,
        response_status: 200
      )
    end

    it "claws back credit with a negative amount without emailing the user" do
      expect(ContactingCreatorMailer).not_to receive(:credit_notification)

      expect do
        post :add_credit, params: { user_id: user.external_id, amount_cents: "-500", reason: "Clawback: unspent goodwill" }
      end.to change { Credit.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(Credit.last.amount_cents).to eq(-500)
      expect(response.parsed_body["credit"]["amount_cents"]).to eq(-500)
    end

    include_examples "requires user_id for user mutation", :add_credit, extra_params: { amount_cents: "1000", reason: "Goodwill" }
    include_examples "supports user lookup by user_id", :add_credit, extra_params: { amount_cents: "1000", reason: "Goodwill" }
    include_examples "checks expected_email for user mutation", :add_credit, extra_params: { amount_cents: "1000", reason: "Goodwill" }
  end

  describe "POST reset_password" do
    let(:user) { create(:user) }

    include_examples "admin api authorization required", :post, :reset_password

    it "returns 400 when user_id is missing" do
      post :reset_password

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    include_examples "requires user_id for user mutation", :reset_password

    it "returns 404 when the user does not exist" do
      post :reset_password, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "sends reset password instructions and returns success" do
      expect_any_instance_of(User).to receive(:send_reset_password_instructions)

      post :reset_password, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, user_id: user.external_id, message: "Reset password instructions sent" }.as_json)
    end

    context "with a user lookup helper stubbed" do
      before { allow_any_instance_of(User).to receive(:send_reset_password_instructions) }

      include_examples "supports user lookup by user_id", :reset_password
      include_examples "checks expected_email for user mutation", :reset_password
    end
  end

  describe "POST update_email" do
    let(:user) { create(:user) }
    let(:new_email) { "fresh@example.com" }

    include_examples "admin api authorization required", :post, :update_email

    it "returns 400 when user_id is missing" do
      post :update_email, params: { new_email: new_email }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 400 when new_email is missing" do
      post :update_email, params: { user_id: user.external_id }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "new_email is required" }.as_json)
    end

    it "returns 400 when new_email is malformed" do
      post :update_email, params: { user_id: user.external_id, new_email: "not-an-email" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "Invalid new email format" }.as_json)
    end

    it "returns 404 when user_id does not match a user" do
      post :update_email, params: { user_id: "missing", new_email: new_email }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "updates the email and returns the pending confirmation state" do
      post :update_email, params: { user_id: user.external_id, new_email: new_email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
      expect(response.parsed_body["message"]).to include("Email change pending confirmation")
      expect(response.parsed_body["unconfirmed_email"]).to eq(new_email)
      expect(response.parsed_body["pending_confirmation"]).to be(true)
      expect(user.reload.unconfirmed_email).to eq(new_email)
    end

    it "returns 422 when the new email collides with an existing user" do
      other_user = create(:user)

      post :update_email, params: { user_id: user.external_id, new_email: other_user.email }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
    end

    it "returns 422 when the new email matches the current email" do
      post :update_email, params: { user_id: user.external_id, new_email: user.email }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq({ success: false, message: "New email is the same as the current email" }.as_json)
      expect(user.reload.unconfirmed_email).to be_nil
    end

    it "rejects same-email submissions case-insensitively" do
      post :update_email, params: { user_id: user.external_id, new_email: user.email.upcase }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to eq("New email is the same as the current email")
    end

    it "accepts expected_email when it matches the target user" do
      post :update_email, params: { user_id: user.external_id, expected_email: user.email.upcase, new_email: new_email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(user.reload.unconfirmed_email).to eq(new_email)
    end

    it "returns 400 when only current_email is provided" do
      post :update_email, params: { current_email: user.email, new_email: new_email }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 404 when user_id matches a soft-deleted user" do
      user.mark_deleted!

      post :update_email, params: { user_id: user.external_id, new_email: new_email }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "uses user_id as the lookup key when current_email is also provided" do
      other_user = create(:user)

      post :update_email, params: { user_id: user.external_id, current_email: other_user.email, new_email: new_email }

      expect(response).to have_http_status(:ok)
      expect(user.reload.unconfirmed_email).to eq(new_email)
      expect(other_user.reload.unconfirmed_email).to be_nil
    end

    include_examples "requires user_id for user mutation", :update_email, extra_params: { new_email: "fresh@example.com" }
    include_examples "checks expected_email for user mutation", :update_email, extra_params: { new_email: "fresh@example.com" }
  end

  describe "POST two_factor_authentication" do
    let(:user) { create(:user) }

    include_examples "admin api authorization required", :post, :two_factor_authentication

    it "returns 400 when user_id is missing" do
      post :two_factor_authentication, params: { enabled: true }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 400 when enabled is missing" do
      post :two_factor_authentication, params: { user_id: user.external_id }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "enabled is required" }.as_json)
    end

    it "returns 400 when enabled is an empty string and does not modify the user" do
      user.update!(two_factor_authentication_enabled: true)
      totp_credential = TotpCredential.create!(user: user)

      post :two_factor_authentication, params: { user_id: user.external_id, enabled: "" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "enabled is required" }.as_json)
      expect(user.reload.two_factor_authentication_enabled?).to be(true)
      expect(TotpCredential.where(id: totp_credential.id)).to exist
    end

    it "treats Ruby false as a valid disable request" do
      user.update!(two_factor_authentication_enabled: true)

      post :two_factor_authentication, params: { user_id: user.external_id, enabled: false }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["two_factor_authentication_enabled"]).to be(false)
    end

    it "returns 404 when the user does not exist" do
      post :two_factor_authentication, params: { user_id: "missing", enabled: true }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "enables two-factor authentication" do
      user.update!(two_factor_authentication_enabled: false)

      post :two_factor_authentication, params: { user_id: user.external_id, enabled: true }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "success" => true,
        "user_id" => user.external_id,
        "message" => "Two-factor authentication enabled",
        "two_factor_authentication_enabled" => true
      )
      expect(user.reload.two_factor_authentication_enabled?).to be(true)
    end

    it "disables two-factor authentication and destroys the totp credential" do
      user.update!(two_factor_authentication_enabled: true)
      totp_credential = TotpCredential.create!(user: user)

      post :two_factor_authentication, params: { user_id: user.external_id, enabled: false }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "success" => true,
        "user_id" => user.external_id,
        "message" => "Two-factor authentication disabled",
        "two_factor_authentication_enabled" => false
      )
      expect(user.reload.two_factor_authentication_enabled?).to be(false)
      expect(TotpCredential.where(id: totp_credential.id)).to be_empty
    end

    include_examples "requires user_id for user mutation", :two_factor_authentication, extra_params: { enabled: true }
    include_examples "supports user lookup by user_id", :two_factor_authentication, extra_params: { enabled: true }
    include_examples "checks expected_email for user mutation", :two_factor_authentication, extra_params: { enabled: true }
  end

  describe "POST create_comment" do
    let(:user) { create(:user) }
    let(:idempotency_key) { SecureRandom.uuid }

    include_examples "admin api authorization required", :post, :create_comment

    before { stub_const("GUMROAD_ADMIN_ID", admin_user.id) }

    it "returns 400 when email is missing" do
      post :create_comment, params: { content: "hi", idempotency_key: idempotency_key }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 400 when content is missing" do
      post :create_comment, params: { user_id: user.external_id, idempotency_key: idempotency_key }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "content is required" }.as_json)
    end

    it "returns 400 when idempotency_key is missing" do
      post :create_comment, params: { user_id: user.external_id, content: "hi" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "idempotency_key is required" }.as_json)
    end

    it "returns 404 when the user does not exist" do
      post :create_comment, params: { user_id: "missing", content: "hi", idempotency_key: idempotency_key }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "creates a comment attributed to GUMROAD_ADMIN_ID" do
      expect do
        post :create_comment, params: { user_id: user.external_id, content: "An admin note", idempotency_key: idempotency_key }
      end.to change { user.comments.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
      comment_data = response.parsed_body["comment"]
      expect(comment_data).to include(
        "content" => "An admin note",
        "comment_type" => Comment::COMMENT_TYPE_NOTE,
        "deleted_at" => nil,
        "alive" => true
      )
      expect(comment_data["id"]).to be_present
      expect(user.comments.last.author_id).to eq(admin_user.id)
    end

    it "creates comments and audit rows attributed to a per-actor token" do
      actor = create(:admin_user)
      plaintext_token = AdminApiToken.mint!(actor_user_id: actor.id)
      admin_api_token = AdminApiToken.find_by!(actor_user: actor, token_hash: AdminApiToken.hash_token(plaintext_token))
      request.headers["Authorization"] = "Bearer #{plaintext_token}"

      post :create_comment, params: { user_id: user.external_id, content: "Actor note", idempotency_key: idempotency_key }

      expect(response).to have_http_status(:ok)
      expect(user.comments.last).to have_attributes(
        author_id: actor.id,
        content: "Actor note"
      )
      expect(AdminApiAuditLog.last).to have_attributes(
        action: "users.create_comment",
        actor_user_id: actor.id,
        admin_api_token_id: admin_api_token.id,
        target_type: "User",
        target_id: user.id,
        response_status: 200
      )
    end

    it "returns the existing comment when called twice with the same key and matching content" do
      post :create_comment, params: { user_id: user.external_id, content: "Note", idempotency_key: idempotency_key }
      first_id = response.parsed_body["comment"]["id"]

      expect do
        post :create_comment, params: { user_id: user.external_id, content: "Note", idempotency_key: idempotency_key }
      end.not_to change { user.comments.count }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["comment"]["id"]).to eq(first_id)
    end

    it "returns 409 conflict when the same key is reused with different content" do
      post :create_comment, params: { user_id: user.external_id, content: "First", idempotency_key: idempotency_key }
      expect(response).to have_http_status(:ok)

      post :create_comment, params: { user_id: user.external_id, content: "Different", idempotency_key: idempotency_key }

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({ success: false, message: "Idempotency key already used with different content" }.as_json)
    end

    it "returns 422 when the content fails validation" do
      post :create_comment, params: { user_id: user.external_id, content: "x" * 10_001, idempotency_key: idempotency_key }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
    end

    it "creates a comment on a soft-deleted user" do
      deleted_user = create(:user)
      deleted_user.mark_deleted!

      expect do
        post :create_comment, params: { user_id: deleted_user.external_id, content: "Post-deletion fraud note", idempotency_key: idempotency_key }
      end.to change { deleted_user.comments.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(deleted_user.external_id)
      expect(response.parsed_body["comment"]).to include(
        "content" => "Post-deletion fraud note",
        "comment_type" => Comment::COMMENT_TYPE_NOTE
      )
      expect(deleted_user.comments.last.author_id).to eq(admin_user.id)
    end

    it "keeps idempotency behavior on a soft-deleted user" do
      deleted_user = create(:user)
      deleted_user.mark_deleted!

      post :create_comment, params: { user_id: deleted_user.external_id, content: "Note", idempotency_key: idempotency_key }
      first_id = response.parsed_body["comment"]["id"]

      expect do
        post :create_comment, params: { user_id: deleted_user.external_id, content: "Note", idempotency_key: idempotency_key }
      end.not_to change { deleted_user.comments.count }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["comment"]["id"]).to eq(first_id)
    end

    it "still checks expected_email against a soft-deleted user's current email" do
      deleted_user = create(:user, email: "deleted-seller@example.com")
      deleted_user.mark_deleted!

      post :create_comment, params: { user_id: deleted_user.external_id, expected_email: "someone-else@example.com", content: "Note", idempotency_key: idempotency_key }

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({ success: false, message: "expected_email does not match the user's current email" }.as_json)
    end

    include_examples "requires user_id for user mutation", :create_comment, extra_params: { content: "via user_id", idempotency_key: SecureRandom.uuid }
    include_examples "supports user lookup by user_id", :create_comment, extra_params: { content: "via user_id", idempotency_key: SecureRandom.uuid }
    include_examples "checks expected_email for user mutation", :create_comment, extra_params: { content: "via user_id", idempotency_key: SecureRandom.uuid }
  end

  describe "POST mark_compliant" do
    let(:user) { create(:user, user_risk_state: "suspended_for_fraud", email: "seller@example.com") }

    include_examples "admin api authorization required", :post, :mark_compliant

    it "returns 400 when email is missing" do
      post :mark_compliant

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 404 when the user does not exist" do
      post :mark_compliant, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns 404 for a soft-deleted user (write lookups stay alive-only)" do
      user.mark_deleted!

      post :mark_compliant, params: { user_id: user.external_id }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
      expect(user.reload).to be_suspended_for_fraud
    end

    it "marks the user compliant and creates separate audit and note comments attributed to GUMROAD_ADMIN_ID" do
      expect do
        post :mark_compliant, params: { user_id: user.external_id, note: "Cleared after review", clear_suspension: "true" }
      end.to change { user.comments.reload.count }.by(2)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "marked_compliant",
        message: "User marked compliant"
      }.as_json)
      expect(user.reload).to be_compliant

      audit_comment = user.comments.find_by!(comment_type: Comment::COMMENT_TYPE_COMPLIANT)
      expect(audit_comment).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_COMPLIANT
      )
      expect(audit_comment.content).to include("Marked compliant by")

      note = user.comments.find_by!(comment_type: Comment::COMMENT_TYPE_NOTE)
      expect(note).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_NOTE,
        content: "Cleared after review"
      )
    end

    it "returns 422 without marking the user compliant when the note is invalid" do
      expect do
        post :mark_compliant, params: { user_id: user.external_id, note: "x" * 10_001, clear_suspension: "true" }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(response.parsed_body["message"]).to include("Content is too long")
      expect(user.reload).to be_suspended_for_fraud
    end

    it "keeps the existing sibling-account compliant side effect" do
      payment_address = "shared@example.com"
      user.update!(payment_address:)
      sibling = create(:user, payment_address:)
      # Suspend it the way the cascade actually does, so the release side can tell this
      # suspension came from the cascade rather than from a decision about this account.
      sibling.suspend_for_fraud!(author_name: "suspend_sellers_other_accounts", content: "cascade")

      post :mark_compliant, params: { user_id: user.external_id, clear_suspension: "true" }

      expect(response).to have_http_status(:ok)
      expect(user.reload).to be_compliant
      expect(sibling.reload).to be_compliant
      expect(sibling.comments.last).to have_attributes(
        author_name: "enable_sellers_other_accounts",
        comment_type: Comment::COMMENT_TYPE_COMPLIANT
      )
      expect(sibling.comments.last.content).to include("payment address #{payment_address} is now unblocked")
    end

    it "returns success without creating another comment when the user is already compliant" do
      user.update!(user_risk_state: "compliant")

      expect do
        post :mark_compliant, params: { user_id: user.external_id, note: "Retry" }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "already_compliant",
        message: "User is already compliant"
      }.as_json)
    end

    include_examples "requires user_id for user mutation", :mark_compliant
    include_examples "supports user lookup by user_id", :mark_compliant, build_user: -> { create(:user, user_risk_state: "flagged_for_fraud") }
    include_examples "checks expected_email for user mutation", :mark_compliant, build_user: -> { create(:user, user_risk_state: "flagged_for_fraud") }

    context "when the user is suspended" do
      it "refuses to lift the suspension unless clear_suspension is passed" do
        expect do
          post :mark_compliant, params: { user_id: user.external_id, note: "First-payout review passed" }
        end.not_to change { user.comments.reload.count }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["message"]).to eq("User is suspended_for_fraud; pass clear_suspension=true to lift the suspension as well")
        expect(user.reload).to be_suspended_for_fraud
      end

      it "lifts the suspension when clear_suspension is passed" do
        post :mark_compliant, params: { user_id: user.external_id, clear_suspension: "true" }

        expect(response).to have_http_status(:ok)
        expect(user.reload).to be_compliant
      end

      it "returns 409 when the account becomes suspended after the request's own check" do
        # The precheck above reads the copy of the user loaded at the start of the request.
        # Simulate another lane suspending the account after that point: the locked re-read
        # inside the transition has to catch it, which only works if the controller forwards
        # the caller's real intent rather than a hardcoded true.
        unsuspended = create(:user, user_risk_state: "flagged_for_fraud")
        allow_any_instance_of(User).to receive(:suspended?).and_return(false)
        User.where(id: unsuspended.id).update_all(user_risk_state: "suspended_for_tos_violation")

        post :mark_compliant, params: { user_id: unsuspended.external_id }

        expect(response).to have_http_status(:conflict)
        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["message"]).to include("refusing to clear suspended_for_tos_violation")
        expect(unsuspended.reload).to be_suspended_for_tos_violation
      end
    end

    context "when the user's payouts are paused by an admin" do
      let(:probated_user) { create(:user, user_risk_state: "on_probation", refunds_disabled: true) }

      it "leaves the payout pause in place" do
        probated_user.update!(payouts_paused_internally: true, payouts_paused_by: admin_user.id)

        post :mark_compliant, params: { user_id: probated_user.external_id }

        expect(response).to have_http_status(:ok)
        probated_user.reload
        expect(probated_user).to be_compliant
        expect(probated_user.payouts_paused_internally?).to be(true)
        expect(probated_user.payouts_paused_by).to eq(admin_user.id)
      end

      it "leaves a payout pause written after the request loaded the user in place" do
        paused = false
        allow_any_instance_of(User).to receive(:suspended?).and_wrap_original do |original, *args|
          unless paused
            paused = true
            User.find(probated_user.id).update!(payouts_paused_internally: true, payouts_paused_by: admin_user.id)
          end
          original.call(*args)
        end

        post :mark_compliant, params: { user_id: probated_user.external_id }

        expect(response).to have_http_status(:ok)
        expect(paused).to be(true)
        probated_user.reload
        expect(probated_user).to be_compliant
        expect(probated_user.refunds_disabled?).to be(false)
        expect(probated_user.payouts_paused_internally?).to be(true)
        expect(probated_user.payouts_paused_by).to eq(admin_user.id)
      end
    end
  end

  describe "POST suspend_for_fraud" do
    let(:user) { create(:compliant_user, email: "seller@example.com") }

    include_examples "admin api authorization required", :post, :suspend_for_fraud

    it "returns 400 when email is missing" do
      post :suspend_for_fraud

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 404 when the user does not exist" do
      post :suspend_for_fraud, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "suspends the user for fraud and creates an audit comment attributed to GUMROAD_ADMIN_ID" do
      expect do
        post :suspend_for_fraud, params: { user_id: user.external_id }
      end.to change { user.comments.reload.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "suspended_for_fraud",
        message: "User suspended for fraud"
      }.as_json)
      expect(user.reload).to be_suspended_for_fraud

      comment = user.comments.last
      expect(comment).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_SUSPENDED
      )
      expect(comment.content).to include("Suspended for fraud")
    end

    it "creates an extra suspension note when one is provided" do
      expect do
        post :suspend_for_fraud, params: { user_id: user.external_id, suspension_note: "Chargeback risk confirmed" }
      end.to change { user.comments.reload.count }.by(2)

      expect(response).to have_http_status(:ok)
      note = user.comments.find_by!(comment_type: Comment::COMMENT_TYPE_SUSPENSION_NOTE)
      expect(note).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_SUSPENSION_NOTE,
        content: "Chargeback risk confirmed"
      )
    end

    it "returns 422 without suspending the user when the suspension note is invalid" do
      expect do
        post :suspend_for_fraud, params: { user_id: user.external_id, suspension_note: "x" * 10_001 }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(response.parsed_body["message"]).to include("Content is too long")
      expect(user.reload).to be_compliant
    end

    it "returns success without creating another comment when the user is already suspended" do
      user.update!(user_risk_state: "suspended_for_fraud")

      expect do
        post :suspend_for_fraud, params: { user_id: user.external_id, suspension_note: "Retry" }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "already_suspended",
        message: "User is already suspended for fraud"
      }.as_json)
    end

    it "returns 422 when the user is suspended for a different reason" do
      user.update!(user_risk_state: "suspended_for_tos_violation")

      expect do
        post :suspend_for_fraud, params: { user_id: user.external_id }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(user.reload).to be_suspended_for_tos_violation
    end

    it "returns 422 when the state machine rejects the suspension" do
      user.update!(verified: true)

      post :suspend_for_fraud, params: { user_id: user.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(user.reload).to be_compliant
    end

    include_examples "requires user_id for user mutation", :suspend_for_fraud
    include_examples "supports user lookup by user_id", :suspend_for_fraud, build_user: -> { create(:compliant_user) }
    include_examples "checks expected_email for user mutation", :suspend_for_fraud, build_user: -> { create(:compliant_user) }
  end

  describe "POST refund_all_for_fraud" do
    let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }
    let(:user) { create(:compliant_user, email: "seller@example.com", user_risk_state: "suspended_for_fraud") }
    let(:product) { create(:product, user:) }

    def create_refundable_purchase(overrides = {})
      create(:purchase, { seller: user, link: product, stripe_transaction_id: "ch_test", stripe_refunded: false }.merge(overrides))
    end

    def refund_all_params(target = user, overrides = {})
      {
        user_id: target.external_id,
        expected_email: target.email,
        expected_purchase_count: RefundAllForFraudWorker.refundable_purchases_for(target).count
      }.merge(overrides)
    end

    include_examples "admin api authorization required", :post, :refund_all_for_fraud, {
      user_id: "missing",
      expected_email: "seller@example.com",
      expected_purchase_count: 0
    }

    it "returns 400 when user_id is missing" do
      post :refund_all_for_fraud, params: { expected_email: user.email, expected_purchase_count: 0 }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 400 when expected_email is missing" do
      post :refund_all_for_fraud, params: refund_all_params.except(:expected_email)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "expected_email is required" }.as_json)
    end

    it "returns 400 when expected_purchase_count is missing" do
      post :refund_all_for_fraud, params: refund_all_params.except(:expected_purchase_count)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "expected_purchase_count is required" }.as_json)
    end

    it "returns 400 when expected_purchase_count is not a non-negative integer" do
      post :refund_all_for_fraud, params: refund_all_params(user, expected_purchase_count: "1.5")

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "expected_purchase_count must be a non-negative integer" }.as_json)
    end

    it "returns 404 when the user does not exist" do
      post :refund_all_for_fraud, params: { user_id: "missing", expected_email: "x@example.com", expected_purchase_count: 0 }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns 422 without enqueuing anything when the seller is not suspended" do
      compliant_seller = create(:compliant_user)

      expect do
        post :refund_all_for_fraud, params: refund_all_params(compliant_seller)
      end.not_to change { RefundAllForFraudWorker.jobs.size }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq({ success: false, message: "User must be suspended to refund all purchases for fraud" }.as_json)
    end

    it "rejects a flagged (not suspended) seller" do
      flagged_seller = create(:compliant_user, user_risk_state: "flagged_for_tos_violation")

      expect do
        post :refund_all_for_fraud, params: refund_all_params(flagged_seller)
      end.not_to change { RefundAllForFraudWorker.jobs.size }

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "ignores the removed force param entirely" do
      compliant_seller = create(:compliant_user)

      expect do
        post :refund_all_for_fraud, params: refund_all_params(compliant_seller, force: "true")
      end.not_to change { RefundAllForFraudWorker.jobs.size }

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "returns 409 with the current count when expected_purchase_count is stale" do
      create_refundable_purchase
      create_refundable_purchase

      expect do
        post :refund_all_for_fraud, params: refund_all_params(user, expected_purchase_count: 1)
      end.not_to change { RefundAllForFraudWorker.jobs.size }

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({
        success: false,
        user_id: user.external_id,
        message: "Expected purchase count does not match the current number of refundable purchases",
        current: { purchases_to_refund: 2 }
      }.as_json)
    end

    it "returns 409 when expected_email does not match" do
      post :refund_all_for_fraud, params: refund_all_params(user, expected_email: "other@example.com")

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({ success: false, message: "expected_email does not match the user's current email" }.as_json)
    end

    it "returns 409 when a bulk refund run is already queued (uniqueness lock)" do
      create_refundable_purchase
      allow(RefundAllForFraudWorker).to receive(:perform_async).and_return(nil)

      post :refund_all_for_fraud, params: refund_all_params

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({
        success: false,
        user_id: user.external_id,
        message: "Refund all for fraud is already queued or running",
        current: { purchases_to_refund: 1 }
      }.as_json)
    end

    it "counts only refundable purchases: excludes refunded and charged-back, includes chargeback-reversed" do
      create_refundable_purchase
      create_refundable_purchase(stripe_refunded: true)
      charged_back = create_refundable_purchase
      charged_back.update_columns(chargeback_date: 1.day.ago)
      reversed = create_refundable_purchase
      reversed.update_columns(chargeback_date: 1.day.ago, flags: reversed.flags | Purchase.flag_mapping["flags"][:chargeback_reversed])
      create(:failed_purchase, seller: user, link: product)

      post :refund_all_for_fraud, params: refund_all_params(user, expected_purchase_count: 2)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("status" => "queued", "purchases_to_refund" => 2)
    end

    it "queues the bulk refund without buyer blocking by default" do
      create_refundable_purchase

      expect do
        post :refund_all_for_fraud, params: refund_all_params
      end.to change { RefundAllForFraudWorker.jobs.size }.by(1)
        .and change { AdminApiAuditLog.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "queued",
        message: "Refund all for fraud queued",
        purchases_to_refund: 1,
        block_buyers: false
      }.as_json)
      expect(RefundAllForFraudWorker).to have_enqueued_sidekiq_job(user.id, admin_user.id, false)
    end

    it "queues with buyer blocking when block_buyers is true" do
      create_refundable_purchase

      post :refund_all_for_fraud, params: refund_all_params(user, block_buyers: "true")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("status" => "queued", "block_buyers" => true)
      expect(RefundAllForFraudWorker).to have_enqueued_sidekiq_job(user.id, admin_user.id, true)
    end

    it "treats non-true block_buyers values (including \"no\") as false" do
      post :refund_all_for_fraud, params: refund_all_params(user, block_buyers: "no")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("block_buyers" => false)
      expect(RefundAllForFraudWorker).to have_enqueued_sidekiq_job(user.id, admin_user.id, false)
    end

    it "records the admin API audit log with block_buyers in the params snapshot" do
      expect do
        post :refund_all_for_fraud, params: refund_all_params(user, block_buyers: "true")
      end.to change { AdminApiAuditLog.count }.by(1)

      expect(response).to have_http_status(:ok)
      audit_log = AdminApiAuditLog.last
      expect(audit_log).to have_attributes(
        action: "users.refund_all_for_fraud",
        target_type: "User",
        target_id: user.id,
        response_status: 200
      )
      expect(audit_log.params_snapshot).to include(
        "block_buyers" => "true",
        "expected_email" => "[REDACTED]",
        "expected_purchase_count" => "0"
      )
    end

    include_examples "requires user_id for user mutation",
                     :refund_all_for_fraud,
                     extra_params: { expected_email: "seller@example.com", expected_purchase_count: 0 }
    include_examples "checks expected_email for user mutation",
                     :refund_all_for_fraud,
                     build_user: -> { create(:compliant_user, user_risk_state: "suspended_for_fraud") },
                     extra_params: { expected_purchase_count: 0 }
  end

  describe "POST suspend_for_tos_violation" do
    let(:user) { create(:compliant_user, email: "seller@example.com") }

    include_examples "admin api authorization required", :post, :suspend_for_tos_violation

    it "returns 400 when user_id is missing" do
      post :suspend_for_tos_violation

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 404 when the user does not exist" do
      post :suspend_for_tos_violation, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "suspends the user for a policy violation and creates an audit comment attributed to the admin actor" do
      expect do
        post :suspend_for_tos_violation, params: { user_id: user.external_id }
      end.to change { user.comments.reload.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "suspended_for_tos_violation",
        message: "User suspended for a policy violation"
      }.as_json)
      expect(user.reload).to be_suspended_for_tos_violation
      expect(user).not_to be_suspended_for_fraud

      comment = user.comments.last
      expect(comment).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_SUSPENDED
      )
      expect(comment.content).to include("Suspended for a policy violation")
    end

    it "records the admin API audit log with the TOS suspension action key" do
      expect do
        post :suspend_for_tos_violation, params: { user_id: user.external_id }
      end.to change { AdminApiAuditLog.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(AdminApiAuditLog.last).to have_attributes(
        action: "users.suspend_for_tos_violation",
        actor_user_id: admin_user.id,
        target_type: "User",
        target_id: user.id,
        response_status: 200
      )
    end

    it "creates an extra suspension note when one is provided" do
      expect do
        post :suspend_for_tos_violation, params: { user_id: user.external_id, suspension_note: "DMCA takedown notice confirmed" }
      end.to change { user.comments.reload.count }.by(2)

      expect(response).to have_http_status(:ok)
      note = user.comments.find_by!(comment_type: Comment::COMMENT_TYPE_SUSPENSION_NOTE)
      expect(note).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_SUSPENSION_NOTE,
        content: "DMCA takedown notice confirmed"
      )
    end

    it "returns 422 without suspending the user when the note is invalid" do
      expect do
        post :suspend_for_tos_violation, params: { user_id: user.external_id, suspension_note: "x" * 10_001 }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(response.parsed_body["message"]).to include("Content is too long")
      expect(user.reload).to be_compliant
    end

    it "returns success without creating another comment when the user is already suspended for a policy violation" do
      user.update!(user_risk_state: "suspended_for_tos_violation")

      expect do
        post :suspend_for_tos_violation, params: { user_id: user.external_id, suspension_note: "Retry" }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        status: "already_suspended",
        message: "User is already suspended for a policy violation"
      }.as_json)
    end

    it "returns 422 when the user is suspended for fraud" do
      user.update!(user_risk_state: "suspended_for_fraud")

      expect do
        post :suspend_for_tos_violation, params: { user_id: user.external_id }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(user.reload).to be_suspended_for_fraud
    end

    it "returns 422 when the state machine rejects the suspension" do
      user.update!(verified: true)

      post :suspend_for_tos_violation, params: { user_id: user.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(user.reload).to be_compliant
    end

    include_examples "requires user_id for user mutation", :suspend_for_tos_violation
    include_examples "supports user lookup by user_id", :suspend_for_tos_violation, build_user: -> { create(:compliant_user) }
    include_examples "checks expected_email for user mutation", :suspend_for_tos_violation, build_user: -> { create(:compliant_user) }
  end

  describe "POST flag_for_tos_violation" do
    let(:user) { create(:compliant_user, email: "seller@example.com") }
    let(:product) { create(:product, user:, name: "Policy problem guide") }

    include_examples "admin api authorization required", :post, :flag_for_tos_violation, { product_id: "missing" }

    it "returns 400 when user_id is missing" do
      post :flag_for_tos_violation, params: { product_id: product.external_id }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: user_id_required_message }.as_json)
    end

    it "returns 400 when product_id is missing" do
      post :flag_for_tos_violation, params: { user_id: user.external_id }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq({ success: false, message: "product_id is required" }.as_json)
    end

    it "returns 404 when the user does not exist" do
      post :flag_for_tos_violation, params: { user_id: "missing", product_id: product.external_id }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "User not found" }.as_json)
    end

    it "returns 404 when the product does not exist" do
      post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: "missing" }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq({ success: false, message: "Product not found" }.as_json)
    end

    it "returns 404 when the product is not alive" do
      deleted_product = create(:product, user:)
      deleted_product.mark_deleted!
      banned_product = create(:product, user:, banned_at: 1.day.ago)
      purchase_disabled_product = create(:product, user:, purchase_disabled_at: 1.day.ago)

      [deleted_product, banned_product, purchase_disabled_product].each do |inactive_product|
        post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: inactive_product.external_id }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body).to eq({ success: false, message: "Product not found" }.as_json)
        expect(user.reload).to be_compliant
      end
    end

    it "returns 422 without flagging the user when the product belongs to another user" do
      other_product = create(:product)

      expect do
        post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: other_product.external_id }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq({ success: false, message: "Product does not belong to user" }.as_json)
      expect(user.reload).to be_compliant
    end

    it "flags the user for a policy violation and creates user and product comments attributed to the admin actor" do
      expect do
        post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: product.external_id }
      end.to change { user.comments.reload.count }.by(1)
        .and change { product.comments.reload.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        product_id: product.external_id,
        status: "flagged_for_tos_violation",
        product_status: "deleted",
        message: "User flagged for a policy violation; product taken down"
      }.as_json)
      expect(user.reload).to be_flagged_for_tos_violation
      expect(product.reload.deleted_at).to be_present

      user_comment = user.comments.last
      expect(user_comment).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_FLAGGED,
        content: include("Flagged for a policy violation")
      )
      expect(user_comment.content).to include("Policy problem guide")
      expect(user_comment.content).to include("by #{admin_user.name_or_username}")

      product_comment = product.comments.last
      expect(product_comment).to have_attributes(
        author_id: admin_user.id,
        comment_type: "flagged",
        content: user_comment.content
      )
    end

    it "unpublishes rather than deletes a membership so existing members keep access" do
      membership = create(:membership_product, user:)

      post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: membership.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["product_status"]).to eq("unpublished")
      membership.reload
      # Unpublished, not deleted: the row survives so existing members keep access.
      expect(membership.deleted_at).to be_nil
      expect(membership.purchase_disabled_at).to be_present
      expect(membership.is_unpublished_by_admin?).to be(true)
    end

    it "does not let a seller republish an admin-taken-down membership" do
      membership = create(:membership_product, user:)

      post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: membership.external_id }

      membership.reload
      expect do
        membership.publish!
      end.to raise_error(Link::LinkInvalid, "This product was unpublished by Gumroad and cannot be republished by the seller.")
      expect(membership.reload.purchase_disabled_at).to be_present
      expect(membership.deleted_at).to be_nil
      expect(membership.is_unpublished_by_admin?).to be(true)
    end

    it "does not let a seller clear an admin takedown by unpublishing first" do
      membership = create(:membership_product, user:)

      post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: membership.external_id }

      membership.reload.unpublish!
      expect(membership.reload.is_unpublished_by_admin?).to be(true)
      expect do
        membership.publish!
      end.to raise_error(Link::LinkInvalid, "This product was unpublished by Gumroad and cannot be republished by the seller.")
      expect(membership.reload.purchase_disabled_at).to be_present
    end

    it "leaves the seller unflagged when the product takedown fails" do
      allow_any_instance_of(Link).to receive(:take_down_for_tos_violation!).and_raise(ActiveRecord::RecordInvalid)

      expect do
        expect do
          post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: product.external_id }
        end.to raise_error(ActiveRecord::RecordInvalid)
      end.to not_change { user.reload.user_risk_state }
        .and not_change { user.comments.reload.count }

      expect(product.reload.deleted_at).to be_nil
    end

    it "records the admin API audit log with the TOS flag action key" do
      expect do
        post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: product.external_id }
      end.to change { AdminApiAuditLog.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(AdminApiAuditLog.last).to have_attributes(
        action: "users.flag_for_tos_violation",
        actor_user_id: admin_user.id,
        target_type: "User",
        target_id: user.id,
        response_status: 200
      )
    end

    it "still takes the product down when the user is already flagged for a policy violation" do
      user.flag_for_tos_violation!(author_id: admin_user.id, product_id: create(:product, user:).id)
      second_product = create(:product, user:)

      expect do
        post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: second_product.external_id }
      end.to change { second_product.comments.reload.count }.by(1)
        .and not_change { user.comments.reload.count }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({
        success: true,
        user_id: user.external_id,
        product_id: second_product.external_id,
        status: "already_flagged",
        product_status: "deleted",
        message: "User was already flagged for a policy violation; product taken down"
      }.as_json)
      expect(second_product.reload.deleted_at).to be_present

      expect(second_product.comments.last).to have_attributes(
        author_id: admin_user.id,
        comment_type: Comment::COMMENT_TYPE_FLAGGED,
        content: include(second_product.name)
      )
    end

    it "returns 422 when the state machine rejects the flag" do
      user.update!(verified: true)

      post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: product.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(user.reload).to be_compliant
    end

    it "takes down both listings when two reports race on an initially unflagged seller" do
      second_product = create(:product, user:)

      # Replays the race deterministically: the winning report commits while this request
      # waits on the row lock, so the stub plays the winner at exactly that boundary.
      # Reading the flag before the lock again would send this request down the flag
      # branch, raise InvalidTransition, and leave second_product live behind a 422.
      winner_done = false
      expect_any_instance_of(User).to receive(:lock!) do |seller|
        unless winner_done
          winner_done = true
          User.find(seller.id).flag_for_tos_violation!(author_id: admin_user.id, product_id: product.id)
          product.reload.take_down_for_tos_violation!
        end
        seller.reload
      end

      post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: second_product.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["status"]).to eq("already_flagged")
      expect(user.reload).to be_flagged_for_tos_violation
      expect(product.reload.deleted_at).to be_present
      expect(second_product.reload.deleted_at).to be_present
    end

    it "returns 422 when the state machine rejects the flag, without the lock swallowing it" do
      user.update!(verified: true)

      post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: product.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["success"]).to be(false)
      expect(user.reload).to be_compliant
    end

    it "rejects mismatched expected_email without mutating the user" do
      expect do
        post :flag_for_tos_violation, params: { user_id: user.external_id, product_id: product.external_id, expected_email: "other@example.com" }
      end.not_to change { user.comments.reload.count }

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq({ success: false, message: "expected_email does not match the user's current email" }.as_json)
      expect(user.reload).to be_compliant
    end

    include_examples "requires user_id for user mutation", :flag_for_tos_violation, extra_params: { product_id: "missing" }
  end

  describe "POST watch" do
    let(:user) { create(:user) }

    include_examples "admin api authorization required", :post, :watch

    it "returns bad request when user_id is missing" do
      post :watch, params: { revenue_threshold: "200" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq(user_id_required_message)
    end

    it "returns bad request when revenue_threshold is missing" do
      post :watch, params: { user_id: user.external_id }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq("revenue_threshold is required")
    end

    it "returns bad request when revenue_threshold is not positive" do
      post :watch, params: { user_id: user.external_id, revenue_threshold: "0" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq("revenue_threshold must be a positive number")
    end

    it "returns bad request when revenue_threshold is non-finite" do
      ["Infinity", "-Infinity", "NaN"].each do |revenue_threshold|
        post :watch, params: { user_id: user.external_id, revenue_threshold: }

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["message"]).to eq("revenue_threshold must be a positive number")
      end
    end

    it "returns not found when user does not exist" do
      post :watch, params: { user_id: "missing", revenue_threshold: "200" }

      expect(response).to have_http_status(:not_found)
    end

    it "creates a watched user record" do
      expect do
        post :watch, params: { user_id: user.external_id, revenue_threshold: "200", notes: "Risk review: monitoring" }
      end.to change { WatchedUser.count }.by(1)

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["success"]).to be(true)
      expect(body["user_id"]).to eq(user.external_id)
      expect(body["message"]).to eq("User added to watchlist")
      expect(body["watched_user"]["revenue_threshold_cents"]).to eq(20_000)
      expect(body["watched_user"]["notes"]).to eq("Risk review: monitoring")
    end

    it "returns 422 when user is already being watched" do
      create(:watched_user, user: user)

      post :watch, params: { user_id: user.external_id, revenue_threshold: "500" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to eq("User is already being watched")
    end

    include_examples "requires user_id for user mutation", :watch, extra_params: { revenue_threshold: "200" }
    include_examples "supports user lookup by user_id", :watch, extra_params: { revenue_threshold: "200" }
    include_examples "checks expected_email for user mutation", :watch, extra_params: { revenue_threshold: "200" }
  end

  describe "POST unwatch" do
    let(:user) { create(:user) }

    include_examples "admin api authorization required", :post, :unwatch

    it "returns bad request when user_id is missing" do
      post :unwatch

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq(user_id_required_message)
    end

    it "returns not found when user does not exist" do
      post :unwatch, params: { user_id: "missing" }

      expect(response).to have_http_status(:not_found)
    end

    it "removes the user from the watchlist" do
      watched_user = create(:watched_user, user: user)

      post :unwatch, params: { user_id: user.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
      expect(watched_user.reload.deleted_at).not_to be_nil
    end

    it "returns 422 when user is not being watched" do
      post :unwatch, params: { user_id: user.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to eq("User is not currently being watched")
    end

    include_examples "requires user_id for user mutation", :unwatch
    include_examples "supports user lookup by user_id", :unwatch, build_user: -> { user = create(:user); create(:watched_user, user:); user }
    include_examples "checks expected_email for user mutation", :unwatch, build_user: -> { user = create(:user); create(:watched_user, user:); user }
  end

  describe "POST restore_bank_payout_rail" do
    let(:user) { create(:named_user) }
    let(:merchant_account) { create(:merchant_account, user:, country: "IN") }

    def strip_bank_rail!(user)
      merchant_account = user.merchant_accounts.stripe.alive.first || create(:merchant_account, user:, country: "IN")
      create(:user_compliance_info, user:, country: "India") if user.alive_user_compliance_info.nil?
      create(:indian_bank_account, user:, stripe_connect_account_id: merchant_account.charge_processor_merchant_id)
      params = ActionController::Parameters.new(payment_address: "paypal@example.com", confirm_bank_rail_loss: "true")
      expect(UpdatePayoutMethod.new(user_params: params, seller: user.reload).process).to eq(success: true)
      allow(Stripe::Account).to receive(:retrieve).with(merchant_account.charge_processor_merchant_id)
        .and_return(Stripe::Account.construct_from(id: merchant_account.charge_processor_merchant_id, country: "IN", payouts_enabled: true))
      user.reload
    end

    include_examples "admin api authorization required", :post, :restore_bank_payout_rail

    it "returns bad request when user_id is missing" do
      post :restore_bank_payout_rail

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq(user_id_required_message)
    end

    it "restores the bank rail, clears the PayPal address and records the note" do
      merchant_account
      strip_bank_rail!(user)
      expect(user.active_bank_account).to be_nil

      expect do
        post :restore_bank_payout_rail, params: { user_id: user.external_id, note: "Restored per support ticket" }
      end.to change { user.comments.reload.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("success" => true, "status" => "bank_payout_rail_restored", "merchant_account_id" => merchant_account.charge_processor_merchant_id)
      user.reload
      expect(user.active_bank_account).to be_present
      expect(user.stripe_account).to eq(merchant_account)
      expect(user.payment_address).to be_blank
    end

    it "returns 422 without restoring a rail from a different country" do
      merchant_account
      strip_bank_rail!(user)
      merchant_account.update!(country: "US")

      post :restore_bank_payout_rail, params: { user_id: user.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to eq("The removed bank rail does not match the seller's current country")
      expect(user.reload.active_bank_account).to be_nil
      expect(merchant_account.reload).to be_deleted
      expect(user.payment_address).to eq("paypal@example.com")
    end

    it "returns 422 without restoring a rail a Google or Apple takeover retired" do
      merchant_account
      strip_bank_rail!(user)
      merchant_account.reload.mark_retired_by_adoption!

      post :restore_bank_payout_rail, params: { user_id: user.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to eq("The bank rail was removed when a Google or Apple sign-in took over the account, so it cannot be restored")
      expect(user.reload.active_bank_account).to be_nil
      expect(merchant_account.reload).to be_deleted
    end

    it "returns 422 when the user still has an active bank account" do
      create(:user_compliance_info, user:, country: "India")
      create(:indian_bank_account, user:)

      post :restore_bank_payout_rail, params: { user_id: user.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to eq("User already has an active bank account")
    end

    it "returns 422 for an invalid note without restoring anything" do
      merchant_account
      strip_bank_rail!(user)

      post :restore_bank_payout_rail, params: { user_id: user.external_id, note: "x" * 10_001 }

      expect(response).to have_http_status(:unprocessable_entity)
      user.reload
      expect(user.active_bank_account).to be_nil
      expect(user.payment_address).to eq("paypal@example.com")
    end

    include_examples "requires user_id for user mutation", :restore_bank_payout_rail
    include_examples "supports user lookup by user_id", :restore_bank_payout_rail, build_user: -> { user = create(:named_user); strip_bank_rail!(user) }
    include_examples "checks expected_email for user mutation", :restore_bank_payout_rail, build_user: -> { user = create(:named_user); strip_bank_rail!(user) }
  end

  describe "POST update_watch" do
    let(:user) { create(:user) }

    include_examples "admin api authorization required", :post, :update_watch

    it "returns bad request when user_id is missing" do
      post :update_watch, params: { revenue_threshold: "200" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq(user_id_required_message)
    end

    it "returns bad request when revenue_threshold is missing" do
      post :update_watch, params: { user_id: user.external_id }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq("revenue_threshold is required")
    end

    it "returns bad request when revenue_threshold is not positive" do
      create(:watched_user, user:)

      post :update_watch, params: { user_id: user.external_id, revenue_threshold: "0" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["message"]).to eq("revenue_threshold must be a positive number")
    end

    it "returns not found when user does not exist" do
      post :update_watch, params: { user_id: "missing", revenue_threshold: "200" }

      expect(response).to have_http_status(:not_found)
    end

    it "returns 422 when user is not being watched" do
      post :update_watch, params: { user_id: user.external_id, revenue_threshold: "200" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to eq("User is not currently being watched")
    end

    it "updates the active watched user" do
      watched_user = create(:watched_user, user:, revenue_threshold_cents: 20_000, notes: "Old notes")

      expect do
        post :update_watch, params: { user_id: user.external_id, revenue_threshold: "500", notes: "New notes" }
      end.not_to change { WatchedUser.count }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["user_id"]).to eq(user.external_id)
      expect(response.parsed_body["message"]).to eq("Watchlist updated")
      expect(response.parsed_body["watched_user"]["revenue_threshold_cents"]).to eq(50_000)
      expect(response.parsed_body["watched_user"]["notes"]).to eq("New notes")
      expect(watched_user.reload).to have_attributes(revenue_threshold_cents: 50_000, notes: "New notes")
    end

    it "preserves notes when notes is omitted" do
      watched_user = create(:watched_user, user:, notes: "Keep this")

      post :update_watch, params: { user_id: user.external_id, revenue_threshold: "300" }

      expect(response).to have_http_status(:ok)
      expect(watched_user.reload.notes).to eq("Keep this")
    end

    it "clears notes when notes is blank" do
      watched_user = create(:watched_user, user:, notes: "Clear this")

      post :update_watch, params: { user_id: user.external_id, revenue_threshold: "300", notes: "" }

      expect(response).to have_http_status(:ok)
      expect(watched_user.reload.notes).to be_nil
    end

    include_examples "requires user_id for user mutation", :update_watch, extra_params: { revenue_threshold: "200" }
    include_examples "supports user lookup by user_id", :update_watch,
                     build_user: -> { user = create(:user); create(:watched_user, user:); user },
                     extra_params: { revenue_threshold: "200" }
    include_examples "checks expected_email for user mutation", :update_watch,
                     build_user: -> { user = create(:user); create(:watched_user, user:); user },
                     extra_params: { revenue_threshold: "200" }
  end
end
