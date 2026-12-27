# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Settings::PasswordController, :vcr, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let (:user) { create(:user) }

  before do
    sign_in user
  end

  it_behaves_like "authorize called for controller", Settings::Password::UserPolicy do
    let(:record) { user }
  end

  describe "GET show" do
    it "returns http success and renders Inertia component" do
      get :show

      expect(response).to be_successful
      expect(inertia.component).to eq("Settings/Password/Show")
      expected_props = {
        require_old_password: user.provider.blank?,
      }
      # Compare only the expected props from inertia.props (ignore shared props)
      actual_props = inertia.props.slice(*expected_props.keys)
      expect(actual_props).to eq(expected_props)
    end

    it "exposes the passkey setup prompt flag and keeps it set until the user acts" do
      session[:prompt_passkey_setup] = user.id

      get :show

      expect(inertia.props[:prompt_passkey_setup]).to be(true)
      expect(session[:prompt_passkey_setup]).to eq(user.id)
    end

    it "does not show the prompt when the session flag is absent" do
      get :show

      expect(inertia.props[:prompt_passkey_setup]).to be(false)
    end

    it "does not show the prompt when the flagged user already has a passkey" do
      create(:webauthn_credential, user:)
      session[:prompt_passkey_setup] = user.id

      get :show

      expect(inertia.props[:prompt_passkey_setup]).to be(false)
    end

    it "does not show the prompt inside the mobile app webview" do
      session[:prompt_passkey_setup] = user.id
      cookies[:is_gumroad_mobile_app] = "true"

      get :show

      expect(inertia.props[:prompt_passkey_setup]).to be(false)
    end
  end

  describe "PUT update" do
    context "when request payload is missing" do
      it "returns failure response" do
        with_real_pwned_password_check do
          put :update
        end
        expect(response).to redirect_to(settings_password_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to eq("Incorrect password.")
      end
    end

    context "when the specified new password is not compromised" do
      it "returns success response" do
        with_real_pwned_password_check do
          put :update, params: { user: { password: user.password, new_password: "#{user.password}-new" } }
        end
        expect(response).to redirect_to(settings_password_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("You have successfully changed your password.")
      end
    end

    context "when the specified new password is compromised" do
      it "returns failure response" do
        with_real_pwned_password_check do
          put :update, params: { user: { password: user.password, new_password: "password" } }
        end
        expect(response).to redirect_to(settings_password_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to be_present
      end
    end

    it "lets a suspended user change their password and keeps the suspension" do
      user.update!(user_risk_state: "suspended_for_tos_violation")
      new_password = "#{user.password}-new"

      put :update, params: { user: { password: user.password, new_password: } }

      expect(response).to redirect_to(settings_password_path)
      expect(flash[:notice]).to eq("You have successfully changed your password.")
      expect(user.reload.valid_password?(new_password)).to be(true)
      expect(user).to be_suspended
    end

    it "still requires the current password from a suspended user" do
      original_password = user.password
      user.update!(user_risk_state: "suspended_for_tos_violation")

      put :update, params: { user: { password: "wrong", new_password: "#{user.password}-new" } }

      expect(flash[:alert]).to eq("Incorrect password.")
      expect(user.reload.valid_password?(original_password)).to be(true)
    end

    it "invalidates the user's active sessions and keeps the current session active" do
      travel_to(DateTime.current) do
        expect do
          put :update, params: { user: { password: user.password, new_password: "#{user.password}-new" } }
        end.to change { user.reload.last_active_sessions_invalidated_at }.from(nil).to(DateTime.current)

        expect(response).to redirect_to(settings_password_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("You have successfully changed your password.")
        expect(request.env["warden"].session["last_sign_in_at"]).to eq(DateTime.current.to_i)
      end
    end

    it "revokes the user's current and legacy mobile application tokens" do
      mobile_access_token = create("doorkeeper/access_token", application: create(:oauth_application, uid: OauthApplication::MOBILE_API_OAUTH_APPLICATION_UID), resource_owner_id: user.id, scopes: "mobile_api")
      legacy_access_token = create("doorkeeper/access_token", application: create(:oauth_application, uid: OauthApplication::LEGACY_MOBILE_API_OAUTH_APPLICATION_UID), resource_owner_id: user.id, scopes: "mobile_api creator_api")
      third_party_access_token = create("doorkeeper/access_token", application: create(:oauth_application, scopes: "mobile_api"), resource_owner_id: user.id, scopes: "mobile_api")

      put :update, params: { user: { password: user.password, new_password: "#{user.password}-new" } }

      expect(flash[:notice]).to eq("You have successfully changed your password.")
      expect(mobile_access_token.reload.revoked_at).to be_present
      expect(legacy_access_token.reload.revoked_at).to be_present
      expect(third_party_access_token.reload.revoked_at).to be_nil
    end
  end

  describe "PUT update with social-provided account" do
    let (:user) { create(:user, provider: :facebook) }

    before do
      sign_in user
    end

    it "returns http success without checking for old password" do
      with_real_pwned_password_check do
        put :update, params: { user: { password: "", new_password: "#{user}-new" } }
      end
      expect(response).to redirect_to(settings_password_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("You have successfully changed your password.")
    end
  end
end
