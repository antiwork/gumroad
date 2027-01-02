# frozen_string_literal: true

class SubscriptionsController < ApplicationController
  include PageMeta::Product
  include MobileAppWebView
  include SubscriptionManageAccess

  enable_mobile_app_web_view only: :manage

  PUBLIC_ACTIONS = %i[manage unsubscribe_by_user accept_cancellation_offer].freeze
  before_action :authenticate_user!, except: PUBLIC_ACTIONS
  after_action :verify_authorized, except: PUBLIC_ACTIONS

  before_action :fetch_subscription, only: %i[unsubscribe_by_seller unsubscribe_by_user accept_cancellation_offer]
  before_action :set_noindex_header, only: [:manage]
  before_action :check_can_manage, only: [:manage, :unsubscribe_by_user, :accept_cancellation_offer]

  layout "inertia", only: [:manage]

  SUBSCRIPTION_COOKIE_EXPIRY = 1.week

  def unsubscribe_by_seller
    authorize @subscription

    @subscription.cancel!(by_seller: true)
    head :no_content
  end

  def unsubscribe_by_user
    @subscription.cancel!(by_seller: false)
    subscription_entity = @subscription.is_installment_plan ? "installment plan" : "membership"
    # The page in a frame says it itself: a toast would cover half of it.
    redirect_to manage_page_path, notice: ("Your #{subscription_entity} has been cancelled." unless embedded?)
  rescue ActiveRecord::RecordInvalid => e
    redirect_to manage_page_path, alert: e.message
  end

  # The page says it itself when the offer is taken, with the price, so only a refusal has a message. In a frame the
  # page says that too: the message needs a cookie, and a frame on another site gets none.
  def accept_cancellation_offer
    result = Subscription::AcceptCancellationOfferService.new(
      subscription: @subscription,
      price_cents: params[:price_cents]&.to_i,
      plan_revision: params[:plan_revision],
      payments: params[:payments].presence&.to_i,
    ).perform
    # A frame cannot read a flash cookie, and the price alone cannot confirm acceptance.
    if request.inertia? && result[:success]
      @subscription.reload
      return render_manage(offer_accepted: true)
    end
    redirect_to manage_page_path, alert: (result[:error_message] unless embedded?)
  end

  def manage
    render_manage
  end

  private
    def render_manage(offer_accepted: false)
      product = @subscription.link
      @body_id = "product_page"

      set_meta_tag(title: @subscription.is_installment_plan ? "Manage installment plan" : "Manage membership")
      set_product_page_meta(product)

      props = CheckoutPresenter.new(logged_in_user:, ip: request.remote_ip)
                .subscription_manager_props(subscription: @subscription)
      return e404 if props.nil?

      manage_session = params[:manage_session] if @subscription.manage_session?(params[:manage_session])
      if manage_session
        # The page sends its session along with each request, because a cookie would outlive it. The
        # address holds the session too, and the tags would send that to Google, Meta and TikTok.
        disable_third_party_analytics!
        set_analytics_meta_tags
      else
        set_subscription_confirmed_redirect_cookie
      end

      render inertia: embedded? ? "Subscriptions/EmbeddedManage" : "Subscriptions/Manage",
             props: { **props, manage_session:, scheduled_change:, offer_accepted: }
    end

    def check_can_manage
      (@subscription = Subscription.find_by_external_id(params[:id])) || e404
      return check_can_manage_in_frame if embedded?
      e404 unless @subscription.manageable?
      return if manages_subscription?(@subscription)
      return if user_signed_in? && logged_in_user.is_team_member?
      return if user_signed_in? && logged_in_user == @subscription.user
      return if user_signed_in? && gifter_user.present? && logged_in_user == gifter_user
      token = params[:token]
      if token.present?
        return if @subscription.token.present? && ActiveSupport::SecurityUtils.secure_compare(token, @subscription.token) && @subscription.token_expires_at > Time.current
        return redirect_to new_subscription_magic_link_path(params[:id], invalid: true)
      end

      respond_to do |format|
        format.html { redirect_to new_subscription_magic_link_path(params[:id]) }
        format.json { render json: { success: false, redirect_to: new_subscription_magic_link_path(params[:id]) } }
      end
    end

    # A frame on the seller's own site. It opens with a session only, because the browser sends it no cookie.
    def embedded?
      seller = @subscription.link.user
      params[:embed].to_s == "true" && # `true` in the JSON of a cancellation
        Feature.active?(Subscription::MANAGE_SESSIONS_FEATURE, seller) &&
        Feature.active?(CheckoutPresenter::EMBEDDED_CHECKOUT_FEATURE, seller)
    end

    def check_can_manage_in_frame
      override_content_security_policy_directives(
        preserve_schemes: true,
        frame_ancestors: EmbeddedCheckoutSites.frame_ancestors([@subscription.link.user])
      )
      # The browser would refuse to show the page that emails a link inside a frame.
      return render(inertia: "Subscriptions/EmbeddedManage", props: { expired: true }) unless @subscription.manage_session?(params[:manage_session])
      return if @subscription.manageable?

      ended = @subscription.is_installment_plan? && @subscription.charges_completed? ? "paid_off" : "ended"
      render inertia: "Subscriptions/EmbeddedManage", props: { ended:, is_installment_plan: @subscription.is_installment_plan? }
    end

    def manage_page_path = manage_subscription_path(@subscription.external_id, params.permit(:manage_session, :embed))

    def scheduled_change
      plan_change = @subscription.scheduled_plan_change
      return if plan_change.nil?

      {
        option_id: plan_change.tier&.external_id,
        name: plan_change.tier&.name,
        recurrence: plan_change.recurrence,
        quantity: plan_change.quantity,
        price: plan_change.perceived_price_cents,
      }
    end

    def gifter_user
      return unless @subscription.gift?
      @subscription.true_original_purchase.gift_given&.gifter_purchase&.purchaser
    end

    def set_subscription_confirmed_redirect_cookie
      cookies.encrypted[@subscription.cookie_key] = {
        value: @subscription.external_id,
        httponly: true,
        expires: Rails.env.test? ? nil : SUBSCRIPTION_COOKIE_EXPIRY.from_now
      }
    end

    def fetch_subscription
      @subscription = Subscription.find_by_external_id(params[:id] || params[:subscription_id])
      render json: { success: false } if @subscription.nil?
    end
end
