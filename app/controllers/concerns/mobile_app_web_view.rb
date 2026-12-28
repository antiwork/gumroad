# frozen_string_literal: true

# Signs the mobile app's embedded WebView into a web session using the OAuth
# bearer token the app appends to its first request, and shares
# is_mobile_app_web_view so pages can hide web-only chrome like the nav. Every
# action of an including controller shares the prop; callers pick which actions
# accept the token via enable_mobile_app_web_view.
module MobileAppWebView
  extend ActiveSupport::Concern

  included do
    inertia_share { { is_mobile_app_web_view: mobile_app_web_view? } }
  end

  class_methods do
    # Prepended so both run (sign-in first) before any filter that needs a signed-in
    # seller or redirects to another page. Call it after the controller's own
    # prepend_before_action lines.
    def enable_mobile_app_web_view(only: nil)
      prepend_before_action :persist_mobile_app_web_view, only: only
      prepend_before_action :authenticate_mobile_app_web_view!, only: only
    end
  end

  private
    def mobile_app_web_view?
      params[:display] == "mobile_app" || session[:mobile_app_web_view] == true
    end

    def persist_mobile_app_web_view
      return unless params[:display] == "mobile_app" && user_signed_in?

      session[:mobile_app_web_view] = true
    end

    def create_mobile_app_user_event(name)
      create_user_event_without_raising(name) if mobile_app_web_view?
    end

    def authenticate_mobile_app_web_view!
      return if params[:access_token].blank?
      return if user_signed_in?
      return unless ActiveSupport::SecurityUtils.secure_compare(params[:mobile_token].to_s, Api::Mobile::BaseController::MOBILE_TOKEN)

      doorkeeper_authorize! :mobile_api
      # Without this, a doorkeeper-rejected (revoked/expired/wrong-scope) token still signs in.
      return if performed?

      sign_in_current_api_user
    end
end
