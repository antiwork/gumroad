# frozen_string_literal: true

require "spec_helper"

describe User::OmniauthCallbacksController do
  ACCOUNT_DELETION_ERROR_MSG = User::DELETED_ACCOUNT_LOGIN_ERROR

  before do
    request.env["devise.mapping"] = Devise.mappings[:user]
  end

  def fetch_json(service)
    JSON.parse(File.open("#{Rails.root}/spec/support/fixtures/#{service}_omniauth.json").read)
  end

  def safe_redirect_path(path, allow_subdomain_host: true)
    SafeRedirectPathService.new(path, request, allow_subdomain_host:).process
  end

  describe "#stripe_connect", :vcr do
    let(:stripe_uid) { "acct_1SOb0DEwFhlcVS6d" }
    let(:stripe_auth) do
      OmniAuth::AuthHash.new(
        uid: stripe_uid,
        credentials: { token: "tok" },
        info: { email: "stripe.connect@gum.co", stripe_publishable_key: "pk_key" },
        extra: { extra_info: { country: "SG" }, raw_info: { country: "SG" } }
      )
    end

    before do
      request.env["omniauth.auth"] = stripe_auth
    end

    shared_examples "stripe connect user creation" do
      it "creates user if none exists" do
        expect { post :stripe_connect }.to change { User.count }.by(1)

        user = User.last
        expect(user.email).to eq("stripe.connect@gum.co")
        expect(user.confirmed?).to be true
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to safe_redirect_path(oauth_completions_stripe_path)
      end

      it "signs in directly when user has no email" do
        request.env["omniauth.auth"]["info"].delete "email"
        request.env["omniauth.auth"]["extra"]["raw_info"].delete "email"

        expect { post :stripe_connect }.to change { User.count }.by(1)

        user = User.last
        expect(user.email).to be_nil
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to safe_redirect_path(oauth_completions_stripe_path)
      end

      it "signs in directly when user has email" do
        post :stripe_connect

        user = User.last
        expect(user.email).to eq("stripe.connect@gum.co")
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to safe_redirect_path(oauth_completions_stripe_path)
      end

      it "does not sign in an existing user that only shares the Stripe account email" do
        create(:user, email: "stripe.connect@gum.co")

        expect { post :stripe_connect }.not_to change { User.count }

        expect(controller.user_signed_in?).to be false
        expect(session[:stripe_connect_data]).to be_nil
        expect(flash[:alert]).to eq "An account already exists with this email."
        expect(response).to redirect_to safe_redirect_path(request.env["omniauth.params"]["referer"])
      end
    end

    context "when referer is payments settings" do
      before do
        request.env["omniauth.params"] = { "referer" => settings_payments_path }
      end

      it "throws error if stripe account is from an unsupported country" do
        request.env["omniauth.auth"]["uid"] = "acct_1SOk0BEsYunTuUHD"
        user = create(:user)
        allow(controller).to receive(:current_user).and_return(user)

        post :stripe_connect

        expect(user.reload.stripe_connect_account).to be(nil)
        expect(flash[:alert]).to eq "Sorry, Stripe Connect is not supported in Malaysia yet."
        expect(response).to redirect_to settings_payments_url
      end

      it "does not start a connect flow if the seller already has a Stripe account" do
        user = create(:user)
        stripe_connect_account = create(:merchant_account_stripe_connect, user:, charge_processor_merchant_id: "acct_1SOb0DEwFhlcVS6d")
        allow(controller).to receive(:current_user).and_return(user)

        expect { post :stripe_connect }.not_to change { MerchantAccount.count }

        expect(user.reload.stripe_connect_account).to eq(stripe_connect_account)
        expect(flash[:alert]).to eq "This seller already has another Stripe account connected with Gumroad."
        expect(response).to redirect_to settings_payments_url
      end

      it "starts a connect flow for the seller when the team admin has a Stripe account" do
        seller = create(:user)
        team_admin = create(:user)
        create(:merchant_account_stripe_connect, user: team_admin)
        create(:team_membership, user: team_admin, seller:, role: TeamMembership::ROLE_ADMIN)
        cookies.encrypted[:current_seller_id] = seller.id
        sign_in team_admin
        expect(Stripe::Account).to receive(:retrieve).with(stripe_uid).and_return(
          Stripe::Account.construct_from(id: stripe_uid, country: "US")
        )

        post :stripe_connect

        expect(flash[:alert]).to be_nil
        expect(session[:stripe_connect_data]).to eq(
          "auth_uid" => stripe_uid,
          "referer" => settings_payments_path,
          "signup" => false
        )
        expect(response).to redirect_to safe_redirect_path(oauth_completions_stripe_path)
      end
    end

    context "when referer is login" do
      let(:referer) { "login" }
      before { request.env["omniauth.params"] = { "referer" => login_path } }

      include_examples "stripe connect user creation"

      it "allows admin user to log in" do
        admin = create(:admin_user)
        create(:merchant_account_stripe_connect, user: admin, charge_processor_merchant_id: stripe_uid)

        post :stripe_connect

        expect(flash[:alert]).to be_nil
      end

      it "does not allow user to login if the account is deleted" do
        create(:merchant_account_stripe_connect, user: create(:user, deleted_at: Time.current), charge_processor_merchant_id: stripe_uid)

        post :stripe_connect

        expect(flash[:alert]).to eq ACCOUNT_DELETION_ERROR_MSG
        expect(response).to redirect_to login_url
      end
    end

    context "when referer is signup" do
      let(:referer) { "signup" }
      before { request.env["omniauth.params"] = { "referer" => signup_path } }

      include_examples "stripe connect user creation"

      it "associates past purchases with the same email to the new user" do
        email = request.env["omniauth.auth"]["info"]["email"]
        purchase1 = create(:purchase, email:)
        purchase2 = create(:purchase, email:)
        expect(purchase1.purchaser_id).to be_nil
        expect(purchase2.purchaser_id).to be_nil

        post :stripe_connect

        user = User.last
        expect(user.email).to eq("stripe.connect@gum.co")
        expect(purchase1.reload.purchaser_id).to eq(user.id)
        expect(purchase2.reload.purchaser_id).to eq(user.id)
        expect(response).to redirect_to safe_redirect_path(oauth_completions_stripe_path)
      end
    end

    context "when disable_stripe_signup feature flag is active" do
      before do
        Feature.activate(:disable_stripe_signup)
        request.env["omniauth.params"] = { "referer" => signup_path }
      end

      after { Feature.deactivate(:disable_stripe_signup) }

      it "does not allow new users to sign up via Stripe" do
        expect { post :stripe_connect }.not_to change { User.count }

        expect(flash[:alert]).to eq "Sorry, we could not find an account associated with that Stripe account."
        expect(response).to redirect_to signup_url
      end

      it "allows existing users with Stripe account to log in" do
        user = create(:user, email: "stripe.connect@gum.co")
        create(:merchant_account_stripe_connect, user:, charge_processor_merchant_id: stripe_uid)

        expect { post :stripe_connect }.not_to change { User.count }

        expect(response).to redirect_to safe_redirect_path(oauth_completions_stripe_path)
      end

      it "does not log in existing users with matching email (without Stripe connected)" do
        create(:user, email: "stripe.connect@gum.co")

        expect { post :stripe_connect }.not_to change { User.count }

        expect(controller.user_signed_in?).to be false
        expect(response).to redirect_to signup_url
      end

      it "allows existing users without email to log in" do
        user = create(:user)
        user.update_column(:email, nil)
        create(:merchant_account_stripe_connect, user:, charge_processor_merchant_id: stripe_uid)

        expect { post :stripe_connect }.not_to change { User.count }

        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to safe_redirect_path(oauth_completions_stripe_path)
      end
    end
  end

  describe "#apple" do
    before do
      OmniAuth.config.mock_auth[:apple] = OmniAuth::AuthHash.new fetch_json("apple")
      request.env["omniauth.auth"] = fetch_json("apple")
      request.env["omniauth.params"] = { "state" => true }
    end

    it "creates user if none exists" do
      expect do
        post :apple
      end.to change { User.count }.by(1)

      user = User.last
      expect(user.name).to eq "Jane Appleseed"
      expect(user.email).to eq "apple-user@example.com"
      expect(user.user_external_authentications.find_by(provider: "apple")&.uid).to eq "001234.abcdef1234567890abcdef1234567890.1234"
      expect(user.global_affiliate).to be_present
    end

    it "signs in when Apple posts user as a JSON string" do
      # First-time Sign In sends `user` as JSON. The pwned-password hook must not call String#fetch on it.
      expect do
        post :apple, params: { user: '{"name":{"firstName":"Jane","lastName":"Appleseed"},"email":"apple-user@example.com"}' }
      end.to change { User.count }.by(1)

      expect(controller.user_signed_in?).to be true
    end

    it "associates past purchases with the same email to the new user" do
      email = request.env["omniauth.auth"]["info"]["email"]
      purchase1 = create(:purchase, email:)
      purchase2 = create(:purchase, email:)
      expect(purchase1.purchaser_id).to be_nil
      expect(purchase2.purchaser_id).to be_nil

      post :apple

      user = User.last
      expect(purchase1.reload.purchaser_id).to eq(user.id)
      expect(purchase2.reload.purchaser_id).to eq(user.id)
    end

    context "when user is admin" do
      it "allows admin user to log in with Apple" do
        admin = create(:admin_user)
        allow(User).to receive(:find_or_create_for_apple_oauth).and_return(admin)

        post :apple

        expect(flash[:alert]).to be_nil
      end
    end

    context "when user is marked as deleted" do
      let!(:user) { create(:user, deleted_at: Time.current) }

      before do
        UserExternalAuthentication.create!(user:, provider: "apple", uid: "001234.abcdef1234567890abcdef1234567890.1234")
      end

      it "does not allow user to login" do
        post :apple

        expect(flash[:alert]).to eq ACCOUNT_DELETION_ERROR_MSG
        expect(response).to redirect_to login_path
      end
    end

    context "when user has 2FA" do
      let!(:user) do
        u = create(:user, email: "apple-user@example.com", two_factor_authentication_enabled: true)
        UserExternalAuthentication.create!(user: u, provider: "apple", uid: "001234.abcdef1234567890abcdef1234567890.1234")
        u
      end

      it "signs in the user without 2FA" do
        post :apple
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to dashboard_path
      end

      it "keeps referral intact" do
        post :apple, params: { referer: balance_path }
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to balance_path
      end
    end

    context "linking account" do
      it "links apple account to existing account" do
        user = create(:user, email: "apple-user@example.com")

        allow(controller).to receive(:current_user).and_return(user)

        post :apple

        user.reload

        expect(user.name).to eq "Jane Appleseed"
        expect(user.email).to eq "apple-user@example.com"
        expect(user.user_external_authentications.find_by(provider: "apple")&.uid).to eq "001234.abcdef1234567890abcdef1234567890.1234"
      end
    end

    context "when user is not created" do
      shared_examples "redirects to signup with error message" do
        it "redirects to the signup page with an error flash message" do
          post :apple

          expect(flash[:alert]).to eq "Sorry, something went wrong. Please try again."
          expect(response).to redirect_to signup_path
        end
      end

      context "when the user is not persisted" do
        before { allow(User).to receive(:find_or_create_for_apple_oauth).and_return(User.new) }

        include_examples "redirects to signup with error message"
      end

      context "when there's an error creating the user" do
        before { allow(User).to receive(:find_or_create_for_apple_oauth).and_return(nil) }

        include_examples "redirects to signup with error message"
      end
    end
  end

  describe "#twitter" do
    before do
      OmniAuth.config.mock_auth[:twitter] = OmniAuth::AuthHash.new fetch_json("twitter")
      request.env["omniauth.auth"] = fetch_json("twitter")
      request.env["omniauth.params"] = { "state" => true }
    end

    it "creates user if none exists", :vcr do
      expect do
        post :twitter
      end.to change { User.count }.by(1)

      user = User.last
      expect(user.name).to match "Sidharth Shanker"
      expect(user.email).to eq nil
      expect(user.global_affiliate).to be_present
    end

    context "when user is admin" do
      it "does not allow user to login" do
        allow(User).to receive(:new).and_return(create(:admin_user))

        post :twitter

        expect(flash[:alert]).to eq "You're an admin, you can't login with Twitter."
        expect(response).to redirect_to login_path
      end
    end

    context "when user is marked as deleted" do
      let!(:user) { create(:user, twitter_user_id: "279418691", deleted_at: Time.current) }

      it "does not allow user to login" do
        post :twitter

        expect(flash[:alert]).to eq ACCOUNT_DELETION_ERROR_MSG
        expect(response).to redirect_to login_path
      end
    end

    context "when user has 2FA" do
      let!(:user) { create(:user, twitter_user_id: "279418691", email: "sps2133@example.com", two_factor_authentication_enabled: true) }

      it "does not allow user to login with Twitter only" do
        post :twitter
        expect(response).to redirect_to CGI.unescape(two_factor_authentication_path(next: dashboard_path))
      end

      it "keeps referral intact" do
        post :twitter, params: { referer: balance_path }
        expect(response).to redirect_to CGI.unescape(two_factor_authentication_path(next: balance_path))
      end
    end

    describe "linking account" do
      it "links twitter account to existing account", :vcr do
        @user = create(:user, name: "Tim Lupton", bio: "A regular guy")
        request.env["omniauth.params"] = { "state" => "link_twitter_account" }
        OmniAuth.config.mock_auth[:twitter] = OmniAuth::AuthHash.new fetch_json("twitter")
        request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:twitter]
        allow(controller).to receive(:current_user).and_return(@user)
        post :twitter
        @user.reload
        expect(@user.name).to eq "Tim Lupton"
        expect(@user.bio).to eq "A regular guy"
        expect(@user.twitter_oauth_token).to_not be(nil)
        expect(@user.twitter_oauth_secret).to_not be(nil)
        expect(@user.twitter_handle).to_not be(nil)
      end

      it "clears a recorded read-only X reason so the seller can post after reconnecting", :vcr do
        user = create(:user)
        action = create(:marketing_action, user:)
        action.update!(error_code: Marketing::Action::X_WRITE_PERMISSION_MISSING)
        other = create(:marketing_action)
        other.update!(error_code: Marketing::Action::X_WRITE_PERMISSION_MISSING)
        request.env["omniauth.params"] = { "state" => "link_twitter_account" }
        OmniAuth.config.mock_auth[:twitter] = OmniAuth::AuthHash.new fetch_json("twitter")
        request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:twitter]
        allow(controller).to receive(:current_user).and_return(user)

        post :twitter

        expect(action.reload.error_code).to be_nil
        expect(action).not_to be_terminal
        expect(other.reload.error_code).to eq(Marketing::Action::X_WRITE_PERMISSION_MISSING)
      end

      it "updates the Twitter OAuth credentials on account creation", :vcr do
        user = create(:user)
        allow(User).to receive(:new).and_return(user)

        OmniAuth.config.mock_auth[:twitter] = OmniAuth::AuthHash.new fetch_json("twitter")
        request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:twitter]

        post :twitter

        user.reload
        expect(user.twitter_oauth_token).to be_present
        expect(user.twitter_oauth_secret).to be_present
      end

      ["link_twitter_account", "async_link_twitter_account"].each do |state|
        it "redirects to login when no user is signed in and state is #{state}" do
          request.env["omniauth.params"] = { "state" => state }
          OmniAuth.config.mock_auth[:twitter] = OmniAuth::AuthHash.new fetch_json("twitter")
          request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:twitter]
          allow(controller).to receive(:current_user).and_return(nil)

          post :twitter

          expect(response).to redirect_to login_path
          expect(flash[:alert]).to eq "You need to be logged in to link your X account."
        end
      end
    end

    describe "has no 2FA email" do
      before do
        user = create(:user)
        allow(User).to receive(:new).and_return(user)
        user.email = nil
        user.save!(validate: false)
      end

      it "redirects to the settings page and ignores referrer", :vcr do
        post :twitter, params: { referer: balance_path }

        expect(flash[:warning]).to eq "Please enter an email address!"
        expect(response).to redirect_to settings_main_path
      end
    end

    context "when the user has unconfirmed email" do
      before do
        user = create(:user)
        allow(User).to receive(:new).and_return(user)
        user.email = nil
        user.unconfirmed_email = "test@gumroad.com"
        user.save!(validate: false)
      end

      it "redirects to the settings page with the correct warning flash message", :vcr do
        post :twitter

        expect(flash[:warning]).to eq "Please confirm your email address"
        expect(response).to redirect_to settings_main_path
      end
    end

    context "when user is not created" do
      before do
        allow(User).to receive(:find_or_create_for_twitter_oauth!).and_return(User.new)
      end

      it "redirects to the signup page with an error flash message" do
        post :twitter

        expect(flash[:alert]).to eq "Sorry, something went wrong. Please try again."
        expect(response).to redirect_to signup_path
      end
    end
  end

  describe "#google_oauth2" do
    before do
      OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new fetch_json("google")
      request.env["omniauth.auth"] = fetch_json("google")
      request.env["omniauth.params"] = { "state" => true }
    end

    it "creates user if none exists", :vcr do
      expect do
        post :google_oauth2
      end.to change { User.count }.by(1)

      user = User.last
      expect(user.name).to match "Paulius Dragunas"
      expect(user.global_affiliate).to be_present
    end

    context "when user is admin" do
      it "allows admin user to log in with Google" do
        admin = create(:admin_user)
        allow(User).to receive(:find_or_create_for_google_oauth2).and_return(admin)

        post :google_oauth2

        expect(flash[:alert]).to be_nil
      end
    end

    context "when user is marked as deleted" do
      let!(:user) { create(:user, google_uid: "101656774483284362141", email: "pdragunas@example.com", deleted_at: Time.current) }

      it "does not allow user to login" do
        expect { post :google_oauth2 }.not_to change(User, :count)

        expect(flash[:alert]).to eq ACCOUNT_DELETION_ERROR_MSG
        expect(response).to redirect_to login_path
        expect(controller.user_signed_in?).to be false
      end
    end

    context "when a deleted husk keeps the Google uid on a placeholder email" do
      let(:google_uid) { "101656774483284362141" }
      let(:google_email) { "pdragunas@example.com" }
      let!(:husk) { create(:user) }

      before do
        husk.update_columns(
          google_uid:,
          email: "released-#{google_uid}@deleted.invalid",
          deleted_at: Time.current
        )
        allow_any_instance_of(User).to receive(:google_picture_url).and_return(nil)
      end

      it "signs in the live user and leaves both Google uids unchanged" do
        live_user = create(:user, google_uid: "live-google-uid", email: google_email)
        husk_email = husk.reload.email
        husk_deleted_at = husk.deleted_at

        expect { post :google_oauth2 }.not_to change(User, :count)

        expect(controller.user_signed_in?).to be true
        expect(controller.current_user).to eq(live_user)
        expect(flash[:alert]).not_to eq ACCOUNT_DELETION_ERROR_MSG
        expect(live_user.reload.google_uid).to eq("live-google-uid")
        expect(husk.reload.google_uid).to eq(google_uid)
        expect(husk.email).to eq(husk_email)
        expect(husk.deleted_at).to be_within(1.second).of(husk_deleted_at)
      end

      it "refuses login and does not create an account when no live user has the Google email" do
        husk_email = husk.reload.email

        expect { post :google_oauth2 }.not_to change(User, :count)

        expect(flash[:alert]).to eq ACCOUNT_DELETION_ERROR_MSG
        expect(response).to redirect_to login_path
        expect(controller.user_signed_in?).to be false
        expect(husk.reload.google_uid).to eq(google_uid)
        expect(husk.email).to eq(husk_email)
        expect(husk).to be_deleted
      end
    end

    context "when the Google identity is parked on a deleted account whose address moved to a live account with its own identity" do
      let(:google_auth) { fetch_json("google").tap { |auth| auth["info"]["image"] = nil } }
      let!(:deleted_user) { create(:user, google_uid: "101656774483284362141", email: "pdragunas-freed-1@deleted.invalid", deleted_at: Time.current) }
      let!(:live_user) { create(:user, email: "pdragunas@example.com", google_uid: "202020202020") }

      before { request.env["omniauth.auth"] = google_auth }

      it "signs in the live account and keeps both identities", :aggregate_failures do
        expect { post :google_oauth2 }.not_to change { User.count }

        expect(flash[:alert]).to be_nil
        expect(controller.current_user).to eq(live_user)
        expect(response).to redirect_to dashboard_path
        expect(live_user.reload.google_uid).to eq("202020202020")
        expect(deleted_user.reload.google_uid).to eq("101656774483284362141")
        expect(deleted_user.email).to eq("pdragunas-freed-1@deleted.invalid")
      end

      it "keeps signing in the live account without applying its pending email change", :aggregate_failures do
        live_user.update!(email: "pdragunas-pending@example.com")
        expect(live_user.reload.unconfirmed_email).to eq("pdragunas-pending@example.com")

        post :google_oauth2
        expect(controller.current_user).to eq(live_user)

        sign_out :user
        request.env["omniauth.auth"] = google_auth
        post :google_oauth2

        expect(flash[:alert]).to be_nil
        expect(controller.current_user).to eq(live_user)
        expect(live_user.reload.email).to eq("pdragunas@example.com")
        expect(live_user.unconfirmed_email).to eq("pdragunas-pending@example.com")
        expect(live_user.google_uid).to eq("202020202020")
        expect(deleted_user.reload.google_uid).to eq("101656774483284362141")
      end
    end

    context "when user has 2FA" do
      let!(:user) { create(:user, google_uid: "101656774483284362141", email: "pdragunas@example.com", two_factor_authentication_enabled: true) }

      it "signs in the user without 2FA" do
        post :google_oauth2
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to dashboard_path
      end

      it "keeps referral intact" do
        request.env["omniauth.origin"] = balance_path
        post :google_oauth2
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to balance_path
      end

      it "sanitizes external domain in referral to a relative path" do
        request.env["omniauth.origin"] = "https://evil.com/phishing"
        post :google_oauth2
        expect(controller.user_signed_in?).to be true
        expect(response).to redirect_to "/phishing"
      end
    end

    context "linking account" do
      it "links google account to existing account", :vcr do
        user = create(:user, email: "pdragunas@example.com")

        OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new fetch_json("google")
        request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:google_oauth2]
        allow(controller).to receive(:current_user).and_return(user)

        post :google_oauth2

        user.reload

        expect(user.name).to eq "Paulius Dragunas"
        expect(user.email).to eq "pdragunas@example.com"
        expect(user.google_uid).to eq "101656774483284362141"
      end
    end

    context "when user is not created" do
      shared_examples "redirects to signup with error message" do
        it "redirects to the signup page with an error flash message" do
          post :google_oauth2

          expect(flash[:alert]).to eq "Sorry, something went wrong. Please try again."
          expect(response).to redirect_to signup_path
        end
      end

      context "when the user is not persisted" do
        before { allow(User).to receive(:find_or_create_for_google_oauth2).and_return(User.new) }

        include_examples "redirects to signup with error message"
      end

      context "when there's an error creating the user" do
        before { allow(User).to receive(:find_or_create_for_google_oauth2).and_return(nil) }

        include_examples "redirects to signup with error message"
      end
    end
  end

  describe "#youtube" do
    let(:user) { create(:user) }
    let(:channel) do
      {
        "id" => "UC_x5XG1OV2P6uZZ5FSM9Ttw",
        "handle" => "googledevelopers",
        "published_at" => "2007-08-23T00:34:43Z",
        "subscriber_count" => "2400000",
        "video_count" => "5800",
        "last_posted_at" => Time.iso8601("2026-08-01T12:00:00Z"),
      }
    end

    before do
      OmniAuth.config.mock_auth[:youtube] = OmniAuth::AuthHash.new fetch_json("google").merge("provider" => "youtube")
      request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:youtube]
    end

    it "records the YouTube channel on a signed-in user" do
      Feature.activate_user(:youtube_connect, user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      allow(YoutubeChannelFetcher).to receive(:new).and_return(instance_double(YoutubeChannelFetcher, fetch: channel))

      post :youtube

      expect(response).to redirect_to settings_social_connections_path
      identity = user.reload.youtube_identity
      expect(identity.channel_id).to eq("UC_x5XG1OV2P6uZZ5FSM9Ttw")
      expect(identity.handle).to eq("googledevelopers")
      expect(user.social_connect_verifications.find_by!(platform: "youtube").uid).to eq("UC_x5XG1OV2P6uZZ5FSM9Ttw")
    end

    it "redirects to login when no user is signed in" do
      allow(controller).to receive(:logged_in_user).and_return(nil)

      post :youtube

      expect(response).to redirect_to login_path
      expect(flash[:alert]).to eq "You need to be logged in to link your YouTube account."
    end

    it "does not create a user from a YouTube connect" do
      Feature.activate_user(:youtube_connect, user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      allow(YoutubeChannelFetcher).to receive(:new).and_return(instance_double(YoutubeChannelFetcher, fetch: channel))

      expect { post :youtube }.not_to change { User.count }
    end

    it "does not connect when the youtube_connect flag is off" do
      allow(controller).to receive(:logged_in_user).and_return(user)
      fetcher = instance_double(YoutubeChannelFetcher)
      allow(YoutubeChannelFetcher).to receive(:new).and_return(fetcher)

      post :youtube

      expect(YoutubeChannelFetcher).not_to have_received(:new)
      expect(user.reload.youtube_identity).to be_nil
      expect(flash[:alert]).to eq "YouTube connect is not available."
      expect(response).to redirect_to settings_social_connections_path
    end

    it "does not 500 when the channel fetch raises" do
      Feature.activate_user(:youtube_connect, user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      fetcher = instance_double(YoutubeChannelFetcher)
      allow(YoutubeChannelFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:fetch).and_raise(Errno::ECONNRESET)

      post :youtube

      expect(response).to redirect_to settings_social_connections_path
      expect(flash[:alert]).to eq "Couldn't read a YouTube channel for that Google account."
      expect(user.reload.youtube_identity).to be_nil
    end
  end

  describe "#instagram" do
    let(:user) { create(:user) }
    let(:profile) do
      {
        "user_id" => "17841400000000000",
        "username" => "gumroad",
        "followers_count" => 250_000,
        "media_count" => 1_200,
        "last_posted_at" => "2026-09-01T12:00:00Z",
      }
    end

    before do
      OmniAuth.config.mock_auth[:instagram] = OmniAuth::AuthHash.new(
        provider: "instagram",
        uid: profile["user_id"],
        credentials: { token: "instagram-token" },
      )
      request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:instagram]
    end

    it "records the Instagram account on a signed-in user" do
      Feature.activate_user(:instagram_connect, user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      allow(InstagramProfileFetcher).to receive(:new).and_return(instance_double(InstagramProfileFetcher, fetch: profile))

      post :instagram

      expect(response).to redirect_to settings_social_connections_path
      identity = user.reload.instagram_identity
      expect(identity.instagram_user_id).to eq("17841400000000000")
      expect(identity.handle).to eq("gumroad")
      expect(user.social_connect_verifications.find_by!(platform: "instagram")).to have_attributes(
        uid: "17841400000000000",
        handle: "gumroad",
      )
    end

    it "stores the id the login returned so Meta's callbacks can match it" do
      Feature.activate_user(:instagram_connect, user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      allow(InstagramProfileFetcher).to receive(:new).and_return(instance_double(InstagramProfileFetcher, fetch: profile))
      request.env["omniauth.auth"] = OmniAuth::AuthHash.new(
        provider: "instagram", uid: "app-scoped-1", credentials: { token: "instagram-token" },
      )

      post :instagram

      identity = user.reload.instagram_identity
      expect(identity).to have_attributes(instagram_user_id: "17841400000000000", app_scoped_user_id: "app-scoped-1")
      expect(user.social_connect_verifications.find_by!(platform: "instagram").app_scoped_uid).to eq("app-scoped-1")
    end

    describe "the publishing token" do
      before do
        stub_const("INSTAGRAM_LOGIN_CONFIG_ID", "login-config")
        stub_const("INSTAGRAM_PUBLISH_CONFIG_ID", "publish-config")
        Feature.activate_user(:instagram_connect, user)
        allow(controller).to receive(:logged_in_user).and_return(user)
        allow(InstagramProfileFetcher).to receive(:new).and_return(instance_double(InstagramProfileFetcher, fetch: profile))
      end

      def connect_through(config_id)
        request.env["omniauth.auth"] = OmniAuth::AuthHash.new(
          provider: "instagram", uid: "system-user-1", credentials: { token: "instagram-token" },
          extra: { config_id: },
        )
      end

      it "keeps the token, which never expires, when the seller connected through the publishing configuration" do
        Feature.activate_user(:marketing_instagram_posting, user)
        connect_through("publish-config")

        post :instagram

        identity = user.reload.instagram_identity
        expect(identity.access_token).to eq("instagram-token")
        expect(identity.access_token_expires_at).to be_nil
        expect(identity.can_publish?).to eq(true)
      end

      it "clears the reconnect reason only when the new connection can publish" do
        Feature.activate_user(:marketing_instagram_posting, user)
        action = create(:marketing_action, user:, channel: "instagram", error_code: Marketing::Action::INSTAGRAM_PUBLISH_PERMISSION_MISSING)

        connect_through("login-config")
        post :instagram
        expect(action.reload.error_code).to eq(Marketing::Action::INSTAGRAM_PUBLISH_PERMISSION_MISSING)

        connect_through("publish-config")
        post :instagram
        expect(action.reload.error_code).to be_nil
      end

      it "keeps no token when the seller connected through the profile-only configuration" do
        Feature.activate_user(:marketing_instagram_posting, user)
        connect_through("login-config")

        post :instagram

        expect(user.reload.instagram_identity.can_publish?).to eq(false)
      end

      it "keeps no token while posting is not enabled for the seller" do
        connect_through("publish-config")

        post :instagram

        expect(user.reload.instagram_identity.encrypted_access_token).to be_nil
      end

      it "drops an earlier token when a reconnect comes back without publishing" do
        create(:user_instagram_identity, user:, access_token: "old", access_token_expires_at: 30.days.from_now)
        Feature.activate_user(:marketing_instagram_posting, user)
        connect_through("login-config")

        post :instagram

        identity = user.reload.instagram_identity
        expect(identity.encrypted_access_token).to be_nil
        expect(identity.access_token_expires_at).to be_nil
      end
    end

    it "redirects to login when no user is signed in" do
      allow(controller).to receive(:logged_in_user).and_return(nil)

      post :instagram

      expect(response).to redirect_to login_path
      expect(flash[:alert]).to eq "You need to be logged in to link your Instagram account."
    end

    it "does not connect when the instagram_connect flag is off" do
      allow(controller).to receive(:logged_in_user).and_return(user)

      post :instagram

      expect(user.social_connect_verifications.find_by(platform: "instagram")).to be_nil
      expect(user.reload.instagram_identity).to be_nil
      expect(flash[:alert]).to eq "Instagram connect is not available."
      expect(response).to redirect_to settings_social_connections_path
    end
  end

  describe "#tiktok" do
    let(:user) { create(:user) }
    let(:profile) do
      {
        "open_id" => "open-123",
        "username" => "gumroad",
        "follower_count" => 250_000,
        "video_count" => 1_200,
      }
    end

    before do
      OmniAuth.config.mock_auth[:tiktok] = OmniAuth::AuthHash.new(
        provider: "tiktok",
        uid: profile["open_id"],
        credentials: { token: "tiktok-token" },
      )
      request.env["omniauth.auth"] = OmniAuth.config.mock_auth[:tiktok]
    end

    it "records the TikTok account on a signed-in user" do
      Feature.activate_user(:tiktok_connect, user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      allow(TiktokProfileFetcher).to receive(:new).and_return(instance_double(TiktokProfileFetcher, fetch: profile))

      post :tiktok

      expect(response).to redirect_to settings_social_connections_path
      identity = user.reload.tiktok_identity
      expect(identity.tiktok_open_id).to eq("open-123")
      expect(identity.handle).to eq("gumroad")
      expect(user.social_connect_verifications.find_by!(platform: "tiktok")).to have_attributes(
        uid: "open-123",
        handle: "gumroad",
        account_created_at: nil,
        last_posted_at: nil,
      )
    end

    it "redirects to login when no user is signed in" do
      allow(controller).to receive(:logged_in_user).and_return(nil)

      post :tiktok

      expect(response).to redirect_to login_path
      expect(flash[:alert]).to eq "You need to be logged in to link your TikTok account."
    end

    it "does not connect when the tiktok_connect flag is off" do
      allow(controller).to receive(:logged_in_user).and_return(user)

      post :tiktok

      expect(user.social_connect_verifications.find_by(platform: "tiktok")).to be_nil
      expect(user.reload.tiktok_identity).to be_nil
      expect(flash[:alert]).to eq "TikTok connect is not available."
      expect(response).to redirect_to settings_social_connections_path
    end
  end

  describe "#failure" do
    it "redirects YouTube OAuth failures to profile instead of payments settings" do
      user = create(:user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      request.env["omniauth.error.strategy"] = instance_double(OmniAuth::Strategies::Youtube, name: "youtube")

      get :failure, params: { error: "access_denied" }

      expect(response).to redirect_to settings_social_connections_path
      expect(flash[:alert]).to eq "Couldn't connect YouTube. Please try again."
      expect(Event.last).to have_attributes(
        event_name: "social_connect_failed",
        parent_referrer: "youtube",
        referrer: "access_denied",
        user_id: user.id,
      )
    end

    it "redirects Instagram OAuth failures to profile" do
      user = create(:user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      request.env["omniauth.error.strategy"] = instance_double(OmniAuth::Strategies::Instagram, name: "instagram")

      get :failure, params: { error: "access_denied" }

      expect(response).to redirect_to settings_social_connections_path
      expect(flash[:alert]).to eq "Couldn't connect Instagram. Please try again."
    end

    it "redirects TikTok OAuth failures to Social connections" do
      user = create(:user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      request.env["omniauth.error.strategy"] = instance_double(OmniAuth::Strategies::Tiktok, name: "tiktok")

      get :failure, params: { error: "access_denied" }

      expect(response).to redirect_to settings_social_connections_path
      expect(flash[:alert]).to eq "Couldn't connect TikTok. Please try again."
    end

    it "sanitizes user-controlled OAuth error strings before writing Event.referrer" do
      user = create(:user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      request.env["omniauth.error.strategy"] = instance_double(OmniAuth::Strategies::Youtube, name: "youtube")

      get :failure, params: { error: "access_denied<script>alert(1)</script>/../../../etc/passwd" }

      expect(Event.last.referrer).to eq("access_deniedscriptalert1script......etcpasswd")
    end

    it "returns a cancelled X connection from Settings to Social connections" do
      user = create(:user)
      allow(controller).to receive(:logged_in_user).and_return(user)
      request.env["omniauth.error.strategy"] = instance_double(OmniAuth::Strategies::Twitter, name: "twitter")
      request.env["omniauth.params"] = { "state" => "link_twitter_account" }

      get :failure, params: { error: "access_denied" }

      expect(response).to redirect_to settings_social_connections_path
      expect(flash[:alert]).to eq "Couldn't connect X. Please try again."
    end

    it "redirects a request with no OAuth strategy to login" do
      get :failure

      expect(response).to redirect_to login_path
    end
  end
end
