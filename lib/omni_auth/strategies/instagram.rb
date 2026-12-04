# frozen_string_literal: true

require "omniauth-oauth2"

module OmniAuth
  module Strategies
    # Instagram API with Unified Login, which Meta built on Facebook Login for Business and
    # gives new apps instead of Instagram Login. A login configuration in the App Dashboard,
    # not a scope list, decides the permissions, and the seller grants all of them or none.
    class Instagram < OAuth2
      CONFIG_SESSION_KEY = "omniauth.instagram_config_id"

      option :name, "instagram"
      option :scope, nil
      # prompt=login offers Instagram as well as Facebook; without it, anyone already signed
      # in to Facebook is taken straight through as that account.
      option :authorize_params, { override_default_response_type: "true", prompt: "login" }
      option :client_options,
             site: "https://graph.facebook.com",
             authorize_url: "https://www.facebook.com/dialog/oauth",
             token_url: "https://graph.facebook.com/oauth/access_token",
             auth_scheme: :request_body

      # The token belongs to the seller's business integration system user, so /me is that
      # user, not the Instagram account. InstagramProfileFetcher finds the account.
      uid { raw_info["id"] }
      info { {} }
      extra { { "raw_info" => raw_info, "config_id" => session&.dig(CONFIG_SESSION_KEY) } }

      def raw_info
        @raw_info ||= access_token.get("/#{INSTAGRAM_API_VERSION}/me", params: { fields: "id,client_business_id" }).parsed
      end

      def callback_url
        full_host + callback_path
      end

      def request_phase
        return unavailable_connection unless instagram_connect_enabled?

        super
      end

      # Only sellers with posting enabled get the configuration that also asks to publish,
      # since Meta shows every seller a consent line for each permission. The callback reads
      # the stored ID back to know what was granted.
      def authorize_params
        super.tap do |params|
          params[:config_id] = config_id
          session[CONFIG_SESSION_KEY] = params[:config_id]
        end
      end

      def callback_phase
        return unavailable_connection unless instagram_connect_enabled?

        super
      end

      private
        def config_id
          Feature.active?(:marketing_instagram_posting, instagram_connect_actor) ? INSTAGRAM_PUBLISH_CONFIG_ID : INSTAGRAM_LOGIN_CONFIG_ID
        end

        def unavailable_connection
          if session&.dig("omniauth.params", "social_connect_return").present? && on_request_path?
            env["omniauth.params"] = session.delete("omniauth.params")
          end
          if env.dig("omniauth.params", "social_connect_return").present?
            fail!(:social_connect_unavailable)
          else
            redirect(flag_off_redirect)
          end
        end

        def instagram_connect_enabled?
          Feature.active?(:instagram_connect, instagram_connect_actor)
        end

        def instagram_connect_actor
          user = env["warden"]&.user
          return user unless user&.is_team_member?

          impersonated_user_id = $redis.get(RedisKey.impersonated_user(user.id))
          return user if impersonated_user_id.blank?

          User.alive.find_by(id: impersonated_user_id) || user
        end

        def flag_off_redirect
          instagram_connect_actor.present? ? "/settings/social_connections" : "/login"
        end
    end
  end
end
