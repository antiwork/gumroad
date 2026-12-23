# frozen_string_literal: true

require "spec_helper"
require "shared_examples/merge_guest_cart_with_user_cart"
require "inertia_rails/rspec"

describe LoginsController, type: :controller, inertia: true do
  render_views

  before :each do
    request.env["devise.mapping"] = Devise.mappings[:user]
  end

  describe "GET 'new'" do
    it "renders successfully" do
      get :new

      expect(response).to be_successful
      expect(inertia.component).to eq("Logins/New")
      expect(inertia.props[:current_user]).to be_nil
      expect(inertia.props[:title]).to eq("Log in to Gumroad")
      expect(inertia.props[:email]).to be_nil
      expect(inertia.props[:application_name]).to be_nil
    end

    it "pins the login canonical to DOMAIN when requested on another valid host" do
      @request.host = "127.0.0.1"

      get :new

      expect(controller.send(:meta_tags)["canonical"][:href]).to eq("#{PROTOCOL}://#{DOMAIN}/login")
    end

    it "embeds passkey login options and stores the challenge in the session" do
      get :new

      options = inertia.props[:passkey_login_options].with_indifferent_access
      expect(options[:challenge]).to be_present
      expect(options[:rpId]).to eq(WebAuthn.configuration.rp_id)
      expect(session[:webauthn_authentication_challenge]).to eq(options[:challenge])
    end

    context "with an email in the query parameters" do
      it "renders successfully" do
        get :new, params: { email: "test@example.com" }

        expect(response).to be_successful
        expect(inertia.component).to eq("Logins/New")
        expect(inertia.props[:email]).to eq("test@example.com")
      end
    end

    context "with an email in the next parameter" do
      it "renders successfully" do
        get :new, params: { next: settings_team_invitations_path(email: "test@example.com", format: :json) }

        expect(response).to be_successful
        expect(inertia.component).to eq("Logins/New")
        expect(inertia.props[:email]).to eq("test@example.com")
      end
    end

    it "redirects with the 'next' value from the referrer if not supplied in the params" do
      @request.env["HTTP_REFERER"] = products_path
      get :new

      expect(response).to redirect_to(login_path(next: products_path))
    end

    it "does not redirect with the 'next' value from the referrer if it equals to the root route" do
      @request.env["HTTP_REFERER"] = root_path
      get :new

      expect(response).to be_successful
    end

    describe "OAuth login" do
      before do
        @oauth_application = create(:oauth_application_valid)
        @next_url = oauth_authorization_path(client_id: @oauth_application.uid, redirect_uri: @oauth_application.redirect_uri, scope: "edit_products")
      end

      it "renders successfully" do
        get :new, params: { next: @next_url }
        expect(response).to be_successful
        expect(inertia.component).to eq("Logins/New")
        expect(inertia.props[:application_name]).to eq(@oauth_application.name)
        expect(inertia.props[:application_icon_url]).to eq(ActionController::Base.helpers.image_path("gumroad_app.png"))
      end

      it "responds with bad request if format is json" do
        get :new, params: { next: @next_url }, format: :json
        expect(response).to be_a_bad_request
      end

      it "sets the application" do
        get :new, params: { next: @next_url }

        expect(assigns[:application]).to eq @oauth_application
      end

      it "sets noindex header when next param starts with /oauth/authorize" do
        get :new, params: { next: "/oauth/authorize?client_id=123" }
        expect(response.headers["X-Robots-Tag"]).to eq "noindex"
      end

      it "does not set noindex header for regular login" do
        get :new
        expect(response.headers["X-Robots-Tag"]).to be_nil
      end
    end
  end

  describe "POST create" do
    before do
      @user = create(:user, password: "password")
    end

    describe "passkey setup prompt" do
      it "flags the prompt after an eligible login" do
        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(session[:prompt_passkey_setup]).to eq(@user.id)
      end

      it "logs the prompt-eligible analytics event after an eligible login" do
        allow(Rails.logger).to receive(:info)

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(Rails.logger).to have_received(:info).with("passkey.prompt.eligible user_id=#{@user.id}")
      end

      it "does not flag the prompt when the user already has a passkey" do
        create(:webauthn_credential, user: @user)

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(session[:prompt_passkey_setup]).to be_nil
      end

      it "clears a stale prompt flag when the logging-in user is no longer eligible" do
        create(:webauthn_credential, user: @user)
        session[:prompt_passkey_setup] = true

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(session[:prompt_passkey_setup]).to be_nil
      end

      it "does not flag the prompt inside the mobile app webview" do
        cookies[:is_gumroad_mobile_app] = "true"

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(session[:prompt_passkey_setup]).to be_nil
      end
    end

    describe "passkey password fallback" do
      it "logs the password-fallback analytics event when a passkey user signs in with a password" do
        create(:webauthn_credential, user: @user)
        allow(Rails.logger).to receive(:info)

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(Rails.logger).to have_received(:info).with("passkey.password_fallback user_id=#{@user.id}")
      end

      it "does not log the fallback event for a user without a passkey" do
        allow(Rails.logger).to receive(:info)

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(Rails.logger).not_to have_received(:info).with("passkey.password_fallback user_id=#{@user.id}")
      end

      it "does not log the fallback event while the login is still pending 2FA" do
        create(:webauthn_credential, user: @user)
        @user.update!(two_factor_authentication_enabled: true)
        allow(Rails.logger).to receive(:info)

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(controller.user_signed_in?).to be(false)
        expect(Rails.logger).not_to have_received(:info).with("passkey.password_fallback user_id=#{@user.id}")
      end
    end

    it "logs in if user already exists" do
      post "create", params: { user: { login_identifier: @user.email, password: "password" } }
      expect(response).to redirect_to(dashboard_path)
    end

    it "shows proper error if password is incorrect" do
      post "create", params: { user: { login_identifier: @user.email, password: "hunter2" } }
      expect(response).to redirect_to(login_path)
      expect(flash[:warning]).to eq("Please try another password. The one you entered was incorrect.")
    end

    it "logs in when the login identifier has leading or trailing whitespace" do
      post "create", params: { user: { login_identifier: "  #{@user.email}\t", password: "password" } }

      expect(response).to redirect_to(dashboard_path)
    end

    it "logs in with a username that has leading or trailing whitespace" do
      @user.update!(username: "loginbyusername")

      post "create", params: { user: { login_identifier: " loginbyusername ", password: "password" } }

      expect(response).to redirect_to(dashboard_path)
    end

    it "shows proper error if email doesn't exist" do
      post "create", params: { user: { login_identifier: "hithere@gumroaddddd.com", password: "password" } }
      expect(response).to redirect_to(login_path)
      expect(flash[:warning]).to eq("An account does not exist with that email.")
    end

    it "returns an error with no params" do
      post "create"
      expect(response).to redirect_to(login_path)
      expect(flash[:warning]).to eq("An account does not exist with that email.")
    end

    it "logs in if user already exists and redirects to next if present" do
      post "create", params: { user: { login_identifier: @user.email, password: "password" }, next: "/about" }
      expect(response).to redirect_to("/about")
    end

    it "does not redirect to absolute url" do
      post "create", params: { user: { login_identifier: @user.email, password: "password" }, next: "https://elite.haxor.net/home?steal=everything#yes" }
      expect(response).to redirect_to("/home?steal=everything")
    end

    it "redirects back to subdomain URL" do
      stub_const("ROOT_DOMAIN", "test.gumroad.com")
      post "create", params: { user: { login_identifier: @user.email, password: "password" }, next: "https://username.test.gumroad.com" }

      expect(response).to redirect_to("https://username.test.gumroad.com")
    end

    it "disallows logging in if the user has been deleted, and points them at support" do
      @user.deleted_at = Time.current
      @user.save!

      post "create", params: { user: { login_identifier: @user.email, password: "password" } }

      expect(response).to redirect_to(login_path)
      expect(flash[:warning]).to eq(User::DELETED_ACCOUNT_LOGIN_ERROR)
      expect(flash[:warning]).to include("support@gumroad.com")
      expect(flash[:warning]).to_not include("sign up for a new account")
    end

    # Login reCAPTCHA was removed with the disable_login_recaptcha flag (100% on in prod
    # since 2026-04, so production has run without login reCAPTCHA for months — gp#1208).
    it "logs in a user without any reCAPTCHA validation" do
      post :create, params: { user: { login_identifier: @user.email, password: "password" } }

      expect(response).to redirect_to(dashboard_path)
      expect(controller.user_signed_in?).to be(true)
    end

    it "sets the 'Remember Me' cookie" do
      post :create, params: { user: { login_identifier: @user.email, password: "password" } }

      expect(response.cookies["remember_user_token"]).to be_present
    end

    describe "user suspended" do
      before do
        @bad_user = create(:user)
      end

      describe "for ToS violation" do
        before do
          @product = create(:product, user: @user)
          @user.flag_for_tos_violation(author_id: @bad_user.id, product_id: @product.id)
          @user.suspend_for_tos_violation(author_id: @bad_user.id)
        end

        it "is allowed to login" do
          post :create, params: { user: { login_identifier: @user.email, password: "password" } }
          expect(response).to redirect_to(dashboard_path)
        end
      end

      it "allows a user suspended for fraud to log in" do
        user = create(:user, password: "password", user_risk_state: "suspended_for_fraud")

        post :create, params: { user: { login_identifier: user.email, password: "password" } }

        expect(controller.user_signed_in?).to be(true)
      end
    end

    describe "referrer present" do
      describe "referrer is root" do
        before do
          @request.env["HTTP_REFERER"] = root_path
        end

        describe "buyer" do
          before do
            @user = create(:user, password: "password")
            @purchase = create(:purchase, purchaser: @user)
          end

          it "redirects to library" do
            post :create, params: { user: { login_identifier: @user.email, password: "password" } }
            expect(response).to redirect_to(library_path)
          end
        end

        describe "seller" do
          before do
            @user = create(:user, password: "password")
          end

          it "redirects to dashboard" do
            post :create, params: { user: { login_identifier: @user.email, password: "password" } }
            expect(response).to redirect_to(dashboard_path)
          end
        end
      end

      describe "referrer is not root" do
        before do
          @product = create(:product)
          @request.env["HTTP_REFERER"] = short_link_path(@product)
        end

        it "redirects back to the last location" do
          post :create, params: { user: { login_identifier: @user.email, password: "password" } }
          expect(response).to redirect_to(short_link_path(@product))
        end
      end
    end

    describe "OAuth login" do
      before do
        oauth_application = create(:oauth_application_valid)
        @next_url = oauth_authorization_path(client_id: oauth_application.uid, redirect_uri: oauth_application.redirect_uri, scope: "edit_products")
      end

      it "redirects to the OAuth authorization path after successful login" do
        post "create", params: { user: { login_identifier: @user.email, password: "password" }, next: @next_url }

        expect(response).to redirect_to(CGI.unescape(@next_url))
      end
    end

    describe "two factor authentication" do
      before do
        @user.two_factor_authentication_enabled = true
        @user.save!
      end

      it "sets the user_id in session and redirects for two factor authentication" do
        post "create", params: { user: { login_identifier: @user.email, password: "password" }, next: settings_main_path }

        expect(session[:verify_two_factor_auth_for]).to eq @user.id
        expect(response).to redirect_to(two_factor_authentication_path(next: settings_main_path))
        expect(controller.user_signed_in?).to eq false
      end
    end

    describe "two factor authentication stale session" do
      it "does not redirect to two factor auth when the pending 2FA session belongs to another user" do
        other_user = create(:user, password: "password")
        other_user.two_factor_authentication_enabled = true
        other_user.save!

        # Simulate a stale 2FA session from a previous/aborted login attempt.
        session[:verify_two_factor_auth_for] = other_user.id

        post "create", params: { user: { login_identifier: @user.email, password: "password" } }

        expect(response).to redirect_to(dashboard_path)
        expect(session[:verify_two_factor_auth_for]).to be_nil
      end
    end

    it_behaves_like "merge guest cart with user cart" do
      let(:user) { @user }
      let(:call_action) { post "create", params: { user: { login_identifier: user.email, password: "password" } } }
      let(:expected_redirect_location) { dashboard_path }
    end
  end

  describe "GET destroy" do
    let(:user) { create(:user) }

    before do
      sign_in user
    end

    it "clears cookies on sign out" do
      cookies["last_viewed_dashboard"] = "sales"

      get :destroy

      # Ensure that the server instructs the client to clear the cookie
      expect(response.cookies.key?("last_viewed_dashboard")).to eq(true)
      expect(response.cookies["last_viewed_dashboard"]).to be_nil
    end

    context "when the referrer is another site" do
      before do
        @request.env["HTTP_REFERER"] = "https://mail.google.com/"
      end

      it "signs out and redirects to the homepage" do
        get :destroy

        expect(response).to redirect_to(root_path)
        expect(controller.user_signed_in?).to be(false)
      end
    end

    context "when no one is signed in" do
      before do
        sign_out user
        @request.env["HTTP_REFERER"] = "https://mail.google.com/"
      end

      it "redirects to the homepage" do
        get :destroy

        expect(response).to redirect_to(root_path)
      end
    end

    context "when impersonating" do
      let(:admin) { create(:admin_user) }

      before do
        sign_in admin
        controller.impersonate_user(user)
      end

      it "resets impersonated user" do
        expect(controller.impersonated_user).to eq(user)

        get :destroy

        expect(controller.impersonated_user).to be_nil
        expect($redis.get(RedisKey.impersonated_user(admin.id))).to be_nil
      end
    end
  end

  describe "DELETE destroy" do
    let(:user) { create(:user) }

    before do
      sign_in user
    end

    it "signs out the user and redirects to root path with notice" do
      delete :destroy

      expect(response).to redirect_to(root_path)
      expect(flash[:notice]).to eq("Signed out successfully.")
      expect(controller.user_signed_in?).to be(false)
    end

    it "redirects back to a referrer on this host" do
      @request.env["HTTP_REFERER"] = "https://#{@request.host}/library"
      delete :destroy

      expect(response).to redirect_to("https://#{@request.host}/library")
    end

    it "clears cookies on sign out" do
      cookies["last_viewed_dashboard"] = "sales"

      delete :destroy

      expect(response.cookies.key?("last_viewed_dashboard")).to eq(true)
      expect(response.cookies["last_viewed_dashboard"]).to be_nil
    end

    context "when impersonating" do
      let(:admin) { create(:admin_user) }

      before do
        sign_in admin
        controller.impersonate_user(user)
      end

      it "resets impersonated user" do
        expect(controller.impersonated_user).to eq(user)

        delete :destroy

        expect(controller.impersonated_user).to be_nil
        expect($redis.get(RedisKey.impersonated_user(admin.id))).to be_nil
      end
    end
  end
end
