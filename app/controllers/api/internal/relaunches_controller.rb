# frozen_string_literal: true

class Api::Internal::RelaunchesController < Api::Internal::BaseController
  before_action :authenticate_user!
  before_action :ensure_feature_enabled
  after_action :verify_authorized

  def create
    authorize Installment, :create?
    authorize [:checkout, OfferCode], :create?

    return unless reauthenticated_for_send?

    result = RelaunchDraftService.new(
      seller: current_seller,
      **params.permit(:discount_percent, :expires_in_hours, :not_purchased_since, :scheduled_send_at).to_h.symbolize_keys
    ).process

    if result.success?
      render json: {
        success: true,
        installment: {
          id: result.installment.external_id,
          subject: result.installment.name,
          state: result.installment.display_type,
          scheduled_send_at: result.scheduled_send_at&.iso8601,
        },
        offer_code: result.offer_code && {
          id: result.offer_code.external_id,
          code: result.offer_code.code,
          amount_percentage: result.offer_code.amount_percentage,
          expires_at: result.offer_code.expires_at.iso8601,
        },
        suggested_send_at: result.suggested_send_at.iso8601,
      }, status: :created
    else
      render json: { success: false, error: result.error, error_code: result.error_code }, status: :unprocessable_entity
    end
  end

  private
    # Scheduling a send mails the seller's whole audience, so the person at the keyboard proves
    # themselves again first (gp#5667). A draft sends nothing and needs no code. An authenticator
    # code when one is set up, otherwise the emailed code, which this call sends when none is given.
    def reauthenticated_for_send?
      return true if params[:scheduled_send_at].blank?

      user = logged_in_user
      token = params[:two_factor_token].to_s.strip
      if token.present?
        return true if relaunch_token_valid?(user, token)

        render json: { success: false, error: "That code is not valid.", error_code: "reauth_invalid" }, status: :forbidden
      else
        if !user.totp_enabled? && Rails.cache.write("relaunch_reauth_token_sent_#{user.id}", true, expires_in: 60.seconds, unless_exist: true)
          user.send_authentication_token!
        end
        render json: { success: false, error: "Enter your #{user.totp_enabled? ? "authenticator" : "emailed"} code to schedule this send.", error_code: "reauth_required", two_factor_method: user.totp_enabled? ? "totp" : "email" }, status: :forbidden
      end
      false
    end

    def relaunch_token_valid?(user, token)
      if user.totp_enabled?
        user.totp_credential.verify_code(token) || (!Rails.env.production? && token == User::DEFAULT_AUTH_TOKEN)
      else
        user.token_authenticated?(token)
      end
    end

    def ensure_feature_enabled
      e404_json unless RelaunchDraftService.enabled_for?(current_seller)
    end
end
