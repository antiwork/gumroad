# frozen_string_literal: true

class Api::Mobile::BaseController < ApplicationController
  include Pagy::Backend

  before_action :check_mobile_token

  rescue_from Pagy::VariableError do |exception|
    render status: :bad_request, json: { error: { message: exception.message } }
  end

  # Secret token that mobile users must provide in each API call
  MOBILE_TOKEN = GlobalConfig.get("MOBILE_TOKEN")

  def current_resource_owner
    impersonated_user || current_api_user
  end

  def account_holder
    brand_team_membership&.user || current_api_user
  end

  def brand_team_membership
    return @_brand_team_membership if defined?(@_brand_team_membership)

    @_brand_team_membership = MobileAccountToken.team_membership_for(doorkeeper_token)
  end

  private
    # Every mobile endpoint acts for the token's user. A client-credentials token has none, and
    # a nil owner drops the seller filter from queries such as the sales search, so treat it as an
    # invalid token (401). Both overrides are needed, as in Api::V2::BaseController.
    def valid_doorkeeper_token?
      super && doorkeeper_token.resource_owner_id.present?
    end

    def doorkeeper_invalid_token_response?
      super || doorkeeper_token.resource_owner_id.blank?
    end

    def check_mobile_token
      fetch_error("Invalid request", status: :unauthorized) unless ActiveSupport::SecurityUtils.secure_compare(params[:mobile_token].to_s, MOBILE_TOKEN)
    end

    # A member acting for a brand still sees their own library, never the brand's.
    def library_owner
      impersonated_user || account_holder
    end

    # MOBILE_TOKEN ships in every copy of the app, so it says nothing about who is asking. An
    # unconfirmed account owns nothing: anyone can sign up with somebody else's address.
    def in_library?(purchase, post: nil)
      return false if purchase.nil? || !library_owner.confirmed?
      return false unless purchase.purchaser_id == library_owner.id || library_owner_email?(purchase.email)
      return false if purchase.gift_given.present?

      post ? post.available_to_mobile_purchase?(purchase) : Purchase.for_library.not_fully_refunded.not_rental_expired.exists?(id: purchase.id)
    end

    # The sender and the recipient of a gifted membership share its subscription; only the
    # recipient has it in their library.
    def subscription_in_library?(subscription, post: nil)
      return false if subscription.nil? || !library_owner.confirmed?
      purchase = subscription.mobile_purchase
      if (gift = subscription.true_original_purchase&.gift_given)
        return in_library?(purchase, post:) if purchase
        return post.nil? && library_owner_email?(gift.giftee_email)
      end

      return false if purchase.nil? || purchase.is_gift_sender_purchase?
      return in_library?(purchase, post:) unless subscription.user_id == library_owner.id || library_owner_email?(subscription.email)

      post.nil? || post.available_to_mobile_purchase?(purchase)
    end

    def imported_customer_in_library?(imported_customer, post: nil)
      return false unless imported_customer.present? && library_owner.confirmed? && library_owner_email?(imported_customer.email)

      post.nil? || post.eligible_imported_customer?(imported_customer)
    end

    # Push notifications go to the account with the recipient's email, which is not always the
    # account the purchase or follow is attached to, so a confirmed address counts as well.
    def library_owner_email?(email)
      email.present? && library_owner.email.present? && library_owner.email.casecmp?(email)
    end

    def url_redirect_in_library?(url_redirect)
      # Older links could be created before the post's audience was checked.
      post = url_redirect.installment
      return false if url_redirect.installment_id.present? && !(post&.alive? && post.published?)

      if url_redirect.purchase_id.present?
        in_library?(url_redirect.purchase, post:)
      elsif url_redirect.subscription_id.present?
        subscription_in_library?(url_redirect.subscription, post:)
      elsif url_redirect.imported_customer_id.present?
        imported_customer_in_library?(url_redirect.imported_customer, post:)
      else
        post.present? && shared_post_in_library?(post)
      end
    end

    # Follower, affiliate and audience posts share one url redirect that belongs to no buyer.
    def shared_post_in_library?(post)
      library_owner.confirmed? && post.available_to_mobile_audience?(library_owner.email)
    end

    def fetch_url_redirect_by_external_id
      @url_redirect = UrlRedirect.find_by_external_id(params[:id])
      fetch_error("Could not find url redirect") if @url_redirect.nil? || !url_redirect_in_library?(@url_redirect)
    end

    def fetch_subscription_by_external_id
      @subscription = Subscription.active.find_by_external_id(params[:id])
      fetch_error("Could not find subscription") unless subscription_in_library?(@subscription)
    end

    def fetch_url_redirect_by_token
      @url_redirect = UrlRedirect.find_by(token: params[:token])
      fetch_error("Could not find url redirect") if @url_redirect.nil?
    end

    def fetch_error(message, status: :not_found)
      render json: { success: false, message: }, status:
    end
end
