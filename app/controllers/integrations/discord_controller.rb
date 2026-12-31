# frozen_string_literal: true

class Integrations::DiscordController < ApplicationController
  # Gate join/leave on the signed-in purchaser or the purchase download token;
  # the external id alone must not authorize Discord membership.
  before_action :authenticate_user!, except: [:oauth_redirect, :join_server, :leave_server]

  def server_info
    discord_api = DiscordApi.new
    oauth_response = discord_api.oauth_token(params[:code], oauth_redirect_integrations_discord_index_url)
    parsed = oauth_response.parsed_response
    parsed = nil if !parsed.is_a?(Hash)
    server = parsed&.dig("guild")
    access_token = parsed&.dig("access_token")
    return render json: { success: false } unless oauth_response.success? && server.present? && access_token.present?

    begin
      user_response = discord_api.identify(access_token)

      user = JSON.parse(user_response)
      render json: { success: true, server_id: server["id"], server_name: server["name"], username: user["username"] }
    rescue Discordrb::Errors::CodeError, JSON::ParserError
      render json: { success: false }
    end
  end

  def join_server
    # Fail fast on an unowned purchase before spending a Discord OAuth exchange.
    return render json: { success: false } if params[:code].blank? || params[:purchase_id].blank?

    purchase = Purchase.find_by_external_id(params[:purchase_id])
    return render json: { success: false } unless discord_purchase_authorized?(purchase)

    discord_api = DiscordApi.new
    oauth_response = discord_api.oauth_token(params[:code], oauth_redirect_integrations_discord_index_url(host: DOMAIN, protocol: PROTOCOL))
    parsed = oauth_response.parsed_response
    access_token = parsed.is_a?(Hash) ? parsed.dig("access_token") : nil

    return render json: { success: false } unless oauth_response.success? && access_token.present?

    begin
      user_response = discord_api.identify(access_token)
      user = JSON.parse(user_response)

      integration = purchase.find_enabled_integration(Integration::DISCORD)
      return render json: { success: false } if integration.nil?

      add_member_response = discord_api.add_member(integration.server_id, user["id"], access_token)
      return render json: { success: false } unless add_member_response.code === 201 || add_member_response.code === 204

      purchase_integration = purchase.purchase_integrations.build(integration:, discord_user_id: user["id"])
      if purchase_integration.save
        render json: { success: true, server_name: integration.server_name }
      else
        render json: { success: false }
      end
    rescue Discordrb::Errors::CodeError, Discordrb::Errors::NoPermission, JSON::ParserError
      render json: { success: false }
    end
  end

  def leave_server
    return render json: { success: false } if params[:purchase_id].blank?

    purchase = Purchase.find_by_external_id(params[:purchase_id])
    return render json: { success: false } unless discord_purchase_authorized?(purchase)

    integration = purchase.find_integration_by_name(Integration::DISCORD)
    discord_user_id = DiscordIntegration.discord_user_id_for(purchase)
    return render json: { success: false } if integration.nil? || discord_user_id.blank?

    begin
      response = DiscordApi.new.remove_member(integration.server_id, discord_user_id)
      return render json: { success: false } unless response.code === 204
    rescue Discordrb::Errors::UnknownServer => e
      Rails.logger.info("DiscordController: Customer with purchase ID #{purchase.id} is trying to leave a deleted Discord server. Proceeding to mark the PurchaseIntegration as deleted. Error: #{e.class} => #{e.message}")
    rescue Discordrb::Errors::NoPermission
      return render json: { success: false }
    end

    purchase.live_purchase_integrations.find_by(integration:).mark_deleted!
    render json: { success: true, server_name: integration.server_name }
  end

  def oauth_redirect
    # state is client-supplied: only a plain string is parseable, and only an object
    # carrying a seller id redirects. Anything else falls through to the bad-request render.
    state_param = params[:state]
    state = begin
      JSON.parse(state_param) if state_param.is_a?(String) && state_param.present?
    rescue JSON::ParserError
      nil
    end
    seller_id = state.is_a?(Hash) ? state["seller_id"] : nil

    if seller_id.is_a?(String) && seller_id.present?
      seller = User.find(ObfuscateIds.decrypt(CGI.unescape(seller_id)))
      if seller.present?
        custom_domain = state.dig("is_custom_domain") ? seller.custom_domain&.domain : nil
        host = custom_domain.presence || seller.subdomain
        if host.present?
          redirect_to oauth_redirect_integrations_discord_index_url(host:, params: { code: params[:code] }),
                      allow_other_host: true
          return
        end
      end
    end

    render inline: "", layout: "application", status: params.key?(:code) ? :ok : :bad_request
  end

  private
    def discord_purchase_authorized?(purchase)
      return false if purchase.nil?
      return false unless discord_purchase_currently_entitled?(purchase)
      return true if current_user.present? && purchase.purchaser == current_user

      token = params[:token]
      token.is_a?(String) && token.present? && UrlRedirect.exists?(token:, purchase_id: purchase.id)
    end

    # Mirrors the entitlement checks in UrlRedirectsController.
    def discord_purchase_currently_entitled?(purchase)
      return false if purchase.stripe_refunded
      return false if purchase.chargeback_date.present? && !purchase.chargeback_reversed
      return false if purchase.is_access_revoked
      return false unless purchase.subscription_grants_access?

      true
    end
end
