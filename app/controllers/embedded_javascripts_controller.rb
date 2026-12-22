# frozen_string_literal: true

class EmbeddedJavascriptsController < ApplicationController
  # The overlay and embed loaders (/js/gumroad.js, /js/gumroad-embed.js) are the same for every visitor
  # and load on every seller page that uses the widget. Without cookies Cloudflare can cache them;
  # with a Set-Cookie it sends every request to the origin.
  CACHEABLE_LOADERS = %i[overlay embed].freeze
  # The loader names the build's hashed stylesheets but the unversioned /js/gumroad-bundle.js, which is
  # cached for 5 minutes. Expiring both together keeps a cached loader from pairing one build's
  # stylesheets with the next build's bundle for long after a deploy.
  LOADER_CACHE_TTL = 5.minutes

  skip_before_action :verify_authenticity_token, only: %i[overlay embed analytics]
  prepend_before_action(only: CACHEABLE_LOADERS) { request.session_options[:skip] = true }
  skip_before_action :set_gumroad_guid, only: CACHEABLE_LOADERS
  skip_before_action :authorize_rack_mini_profiler, only: CACHEABLE_LOADERS
  before_action(only: CACHEABLE_LOADERS) { expires_in LOADER_CACHE_TTL, public: true }

  def overlay
    @script_path = "/js/gumroad-bundle.js"
    stylesheets = ViteRuby.instance.manifest.resolve_entries("design", type: :typescript).fetch(:stylesheets, [])
    @global_stylesheet_path = stylesheets.first || helpers.vite_asset_path("entrypoints/design.scss")
    @stylesheet = "overlay"
    render :index
  end

  def embed
    @script_path = "/js/gumroad-embed-bundle.js"
    render :index
  end

  def analytics
    @product = product_from_analytics_script_token(params[:token])
    @analytics_token = @product.analytics_view_token(source_url: request.referrer) if @product && request.referrer.present?
    expires_now
    render :analytics, layout: false, content_type: "application/javascript"
  end

  private
    # Forgery protection would write an XSRF-TOKEN cookie, and a loader script has no form to protect.
    def protect_against_forgery?
      return false if action_name.to_sym.in?(CACHEABLE_LOADERS)

      super
    end

    def product_from_analytics_script_token(token)
      return if token.blank?

      payload = Link.analytics_view_verifier.verified(token.to_s, purpose: Link::ANALYTICS_SCRIPT_TOKEN_PURPOSE)
      return unless payload.is_a?(Hash)

      Link.visible.find_by(id: payload["product_id"])
    end
end
