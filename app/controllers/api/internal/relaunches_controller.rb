# frozen_string_literal: true

class Api::Internal::RelaunchesController < Api::Internal::BaseController
  before_action :authenticate_user!
  before_action :ensure_feature_enabled
  after_action :verify_authorized

  def create
    authorize Installment, :create?
    authorize [:checkout, OfferCode], :create?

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
    def ensure_feature_enabled
      e404_json unless RelaunchDraftService.enabled_for?(current_seller)
    end
end
