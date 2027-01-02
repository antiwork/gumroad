# frozen_string_literal: true

class ConfirmationsController < Devise::ConfirmationsController
  include PageMeta::Base

  before_action :set_default_page_title
  before_action :set_csrf_meta_tags
  before_action :set_default_meta_tags
  helper_method :erb_meta_tags

  def show
    @user = User.find_or_initialize_with_error_by(:confirmation_token, params[:confirmation_token])

    if @user.errors.present?
      # A token that resolves to no user is a superseded or mistyped link, not an
      # already-confirmed account — that case lands in the branch below.
      flash[:alert] = "This confirmation link is no longer valid. If you requested a new confirmation email, please use the link in the most recent one."
      return redirect_to_home_or_login
    end

    new_buyer = @user.buyer_signup? && !@user.confirmed?

    if @user.confirm
      if user_signed_in? && logged_in_user != @user
        # Confirming an address must not take over someone else's session: a creator confirming a brand
        # account they administer is signed in as themselves, and that account has no memberships to
        # switch back from. The confirmed account's browser sessions still go.
        @user.invalidate_browser_sessions!
      else
        sign_in @user
        logged_in_user.reload

        invalidate_active_sessions_except_the_current_session!(revoke_mobile_tokens: false)
      end

      # This page says itself that the account is confirmed.
      return redirect_to library_welcome_path if new_buyer && logged_in_user == @user && @user.is_buyer?

      flash[:notice] = "Your account has been successfully confirmed!"
      redirect_to after_confirmation_path_for(:user, logged_in_user)
    else
      # The token resolved, so the link is current; the failure is in applying the
      # pending address (already confirmed, or the address was taken since).
      flash[:alert] = if @user.errors.added?(:email, :already_confirmed)
        "You have already been confirmed."
      else
        @user.errors.full_messages.to_sentence
      end
      redirect_to_home_or_login
    end
  end

  def after_confirmation_path_for(_resource_name, user)
    helpers.signed_in_user_home(user)
  end

  private
    def redirect_to_home_or_login
      return redirect_to helpers.signed_in_user_home(logged_in_user) if user_signed_in?

      # The login page takes an outside referrer, such as webmail, as the page to return to. That
      # drops the message and can send the person to the marketing homepage after they log in.
      response.headers["Referrer-Policy"] = "no-referrer"
      redirect_to login_path
    end
end
