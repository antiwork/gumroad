# frozen_string_literal: true

class Checkout::FlashSalesController < Sellers::BaseController
  enable_mobile_app_web_view only: :new

  layout "inertia", only: [:new]

  before_action :authorize_flash_sale
  before_action :ensure_enabled

  def new
    set_meta_tag(title: "Flash sale")
    render inertia: "Checkout/FlashSales/New", props: {
      tiers: Marketing::FlashSale::TIERS.map { |tier, config| { id: tier, percent_off: config[:percent_off], max_purchase_count: config[:max_purchase_count] } },
      default_starts_at: Marketing::FlashSale.default_start.iso8601,
      duration_hours: Marketing::FlashSale::DURATION.in_hours.to_i,
    }
  end

  # Review step: the prefilled plan for a tier, nothing saved.
  def preview
    starts_at = parse_starts_at
    plan = Marketing::FlashSale.prefill(current_seller, tier: params[:tier], starts_at:)
    render json: plan.to_h.merge(valid_at: plan.valid_at.iso8601, expires_at: plan.expires_at.iso8601)
  rescue Marketing::FlashSale::Error => e
    render json: { success: false, error_message: e.message }, status: :unprocessable_entity
  end

  def create
    result = Marketing::FlashSale.launch!(
      current_seller,
      tier: params[:tier],
      starts_at: parse_starts_at,
      code: params[:code],
      max_purchase_count: params[:max_purchase_count],
      email_subject: params[:email_subject],
      email_body: params[:email_body]
    )
    render json: { success: true, offer_code_id: result[:offer_code].external_id, starts_at: result[:plan].valid_at.iso8601, ends_at: result[:plan].expires_at.iso8601 }
  rescue Marketing::FlashSale::Error => e
    render json: { success: false, error_message: e.message }, status: :unprocessable_entity
  end

  private
    def authorize_flash_sale
      authorize [:checkout, OfferCode], :create?
    end

    def ensure_enabled
      e404 unless Marketing::FlashSale.enabled_for?(current_seller)
    end

    def parse_starts_at
      return nil if params[:starts_at].blank?

      Time.iso8601(params[:starts_at].to_s)
    rescue ArgumentError
      raise Marketing::FlashSale::Error, "Please provide a valid start time."
    end
end
