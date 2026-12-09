# frozen_string_literal: true

class PaypalController < ApplicationController
  include AuditsPayoutSettingsChanges

  before_action :authenticate_user!, only: [:connect, :disconnect]
  before_action :validate_paypal_connect_allowed, only: %i[connect]
  before_action :validate_paypal_disconnect_allowed, only: %i[disconnect]
  after_action :verify_authorized, only: [:connect, :disconnect]

  def billing_agreement_token
    begin
      Rails.logger.info("Generate billing agreement token params - #{params}")
      billing_agreement_token_id = PaypalChargeProcessor.generate_billing_agreement_token(shipping: params[:shipping] == "true")
    rescue ChargeProcessorError => e
      Rails.logger.error("PAYPAL BUYER UX AFFECTING ERROR-in #{__method__}-#{e.message}")
    end

    render json: { billing_agreement_token_id: }
  end

  def billing_agreement
    begin
      Rails.logger.info("Create billing agreement params - #{params}")
      response = PaypalChargeProcessor.create_billing_agreement(billing_agreement_token_id: params[:billing_agreement_token_id])
    rescue ChargeProcessorError => e
      Rails.logger.error("PAYPAL BUYER UX AFFECTING ERROR-in #{__method__}-#{e.message}")
    end

    render json: response
  end

  # Creates the PayPal order a one-time checkout approves, so a buyer paying from their PayPal
  # balance is not asked to add a card first (see Checkout::PaypalOneTimeOrder). Returns the
  # order id plus the total it will charge; checkout compares that total with the one on screen
  # before the buyer approves anything and keeps the billing-agreement flow when it cannot.
  def one_time_order
    product = Link.alive.find_by(unique_permalink: params[:permalink])
    return head :not_found if product.blank?

    result = Checkout::PaypalOneTimeOrder.new(
      product:,
      price_cents: params[:price_cents],
      quantity: params[:quantity].presence || 1,
      buyer_location: {
        country: params[:country],
        state: params[:state],
        postal_code: params[:postal_code],
        ip_address: request.remote_ip,
      },
      has_vat_id: params[:vat_id].present?,
      has_affiliate: params[:affiliate_id].present?,
      was_recommended: params[:recommended_by].present?,
    ).create!

    render json: { id: result.order_id, total_cents: result.total_cents }
  rescue Checkout::PaypalOneTimeOrder::NotEligible, SalesTaxCalculatorValidationError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ChargeProcessorError, CurrencyHelper::RateUnavailable => e
    Rails.logger.error("PAYPAL BUYER UX AFFECTING ERROR-in #{__method__}-#{e.message}")
    render json: { error: "PayPal could not start this payment." }, status: :unprocessable_entity
  end

  def connect
    authorize [:settings, :payments, current_seller], :paypal_connect?

    paypal_merchant_account_manager = PaypalMerchantAccountManager.new
    # The return URL is a GET that PayPal sends the seller's browser back to, so it cannot carry a CSRF
    # token. We mint the tracking id here, keep it in this browser's session, and the return only counts
    # when it brings the same id back (Settings::PaymentsController#paypal_connect). gumroad-private#5412.
    tracking_id = "#{current_seller.external_id}-#{SecureRandom.hex(16)}"
    response = paypal_merchant_account_manager.create_partner_referral(current_seller, paypal_connect_settings_payments_url, tracking_id:)

    if response[:success]
      session[:paypal_connect_tracking_id] = tracking_id
      redirect_to response[:redirect_url], allow_other_host: true
    else
      redirect_to checkout_form_path, notice: response[:error_message]
    end
  end

  def disconnect
    authorize [:settings, :payments, current_seller], :paypal_connect?

    success = PaypalMerchantAccountManager.new.disconnect(user: current_seller)
    log_payout_settings_update_by_non_owner("PayPal account disconnected") if success

    render json: { success: }
  end

  private
    def validate_paypal_connect_allowed
      return if current_seller.paypal_connect_enabled? && current_seller.paypal_connect_allowed?

      alert = if !current_seller.paypal_connect_enabled?
        "Your PayPal account could not be connected because this PayPal integration is not supported in your country."
      elsif !current_seller.paypal_connect_allowed?
        "Your PayPal account could not be connected because you do not meet the eligibility requirements."
      end

      redirect_to checkout_form_path, alert:
    end

    def validate_paypal_disconnect_allowed
      return if current_seller.paypal_disconnect_allowed?

      redirect_to checkout_form_path, notice: "You cannot disconnect your PayPal account because it is being used for active subscription or preorder payments."
    end
end
