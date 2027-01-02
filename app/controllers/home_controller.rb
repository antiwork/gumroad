# frozen_string_literal: true

class HomeController < ApplicationController
  layout "home"

  # Static marketing pages served on the root domain. Their content doesn't
  # depend on who is asking, so we let the CDN (Cloudflare) cache them for
  # anonymous visitors instead of paying a full origin round trip on every
  # first visit (cold hits on gumroad.com were measured at ~9.7s vs ~25ms of
  # actual origin work).
  #
  # We only mark a response as publicly cacheable when the request carries NO
  # cookies at all. That condition is deliberate:
  # - A signed-in visitor always carries the session cookie
  #   (_gumroad_app_session, see config/initializers/session_store.rb), so
  #   they bypass the shared cache and keep seeing the "Dashboard" nav instead
  #   of a cached "Log in" variant.
  # - A returning anonymous visitor carries _gumroad_guid; they also bypass.
  # - The remaining population — first-time, cookie-less visitors — is exactly
  #   the cold-hit traffic we want served from the edge, and for them the
  #   session is empty so there is nothing user-specific to leak.
  #
  # For those cacheable responses we must not emit Set-Cookie (CDNs refuse to
  # cache, and a shared cache must never capture a visitor's cookies), so we
  # skip the session write and the _gumroad_guid analytics cookie. Requests
  # with UTM parameters are excluded because UTM visit tracking
  # (UtmLinkTracking) needs the _gumroad_guid cookie to exist.
  #
  # Note: these headers are advisory until a Cloudflare Cache Rule makes HTML
  # eligible for caching; without that rule behavior is unchanged in
  # production.
  EDGE_CACHEABLE_ACTIONS = %w[about features features_md pricing terms privacy prohibited dpa hackathon saas sell_ebooks small_bets].freeze

  PREV_WEEK_PAYOUT_DEFAULT = "3129297"

  # What creators earned in the 3D category in the 30 days ending on period_end.
  # A dated snapshot: update both values together.
  SELL_3D_EARNINGS = { amount_usd: 692_318, period_end: Date.new(2026, 12, 6) }.freeze

  # The profiles the marketing footer and nav already link to (home/shared/_footer, _nav).
  ORGANIZATION_SAME_AS = [
    "https://x.com/gumroad",
    "https://www.youtube.com/channel/UC6o7H5wr2Cf4ibntYEs4Mcg",
    "https://www.instagram.com/gumroad/",
    "https://www.facebook.com/gumroad",
    "https://github.com/antiwork/gumroad",
  ].freeze

  prepend_before_action :prepare_edge_cacheable_response, if: :edge_cacheable_request?
  after_action :set_edge_cache_headers, if: -> { @edge_cacheable_response }

  before_action :hide_layouts

  def about
    set_meta_tag(title: "Earn your first dollar online with Gumroad")
    set_meta_tag(name: "description", content: "Start selling what you know, see what sticks, and get paid. Simple and effective.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: about_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Earn your first dollar online with Gumroad")
    set_meta_tag(property: "og:description", content: "Start selling what you know, see what sticks, and get paid. Simple and effective.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: about_url)
    set_organization_structured_data
    @prev_week_payout_usd = prev_week_payout_usd
  end

  def features
    set_meta_tag(title: "Gumroad features: Sell digital products, memberships & courses")
    set_meta_tag(name: "description", content: "Instant digital delivery, memberships and courses, pay-what-you-want pricing, affiliates, email marketing, and worldwide tax handling. No monthly fees.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: features_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Gumroad features: Sell digital products, memberships & courses")
    set_meta_tag(property: "og:description", content: "Instant digital delivery, memberships and courses, pay-what-you-want pricing, affiliates, email marketing, and worldwide tax handling. No monthly fees.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: features_url)
  end

  def hackathon
    set_meta_tag(title: "Gumroad $100K Niche Marketplace Hackathon")
    set_meta_tag(name: "description", content: "Build a niche marketplace using Gumroad OSS. $100K in prizes for the best marketplace ideas and implementations.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: hackathon_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Gumroad $100K Niche Marketplace Hackathon")
    set_meta_tag(property: "og:description", content: "Build a niche marketplace using Gumroad OSS. $100K in prizes for the best marketplace ideas and implementations.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: hackathon_url)
  end

  def pricing
    set_meta_tag(title: "Gumroad pricing: 10% + 50¢ direct, 30% via Discover")
    set_meta_tag(name: "description", content: "No monthly fee. Direct sales: 10% + 50¢, or 5% + 50¢ after $20,000 in a month, plus card processing. Discover sales: 30%. We handle sales tax and VAT.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: pricing_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Gumroad pricing: 10% + 50¢ direct, 30% via Discover")
    set_meta_tag(property: "og:description", content: "No monthly fee. Direct sales: 10% + 50¢, or 5% + 50¢ after $20,000 in a month, plus card processing. Discover sales: 30%. We handle sales tax and VAT.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: pricing_url)
  end

  def privacy
    set_meta_tag(title: "Gumroad privacy policy: how we protect your data")
    set_meta_tag(name: "description", content: "Learn how Gumroad collects, uses, and protects your personal information. Your privacy matters to us.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: privacy_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Gumroad privacy policy: how we protect your data")
    set_meta_tag(property: "og:description", content: "Learn how Gumroad collects, uses, and protects your personal information. Your privacy matters to us.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: privacy_url)
  end

  def dpa
    set_meta_tag(title: "Gumroad data processing addendum")
    set_meta_tag(name: "description", content: "Gumroad's Data Processing Addendum for sellers, covering GDPR Article 28 processor terms, subprocessors, and international transfers.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: dpa_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Gumroad data processing addendum")
    set_meta_tag(property: "og:description", content: "Gumroad's Data Processing Addendum for sellers, covering GDPR Article 28 processor terms, subprocessors, and international transfers.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: dpa_url)
  end

  def prohibited
    set_meta_tag(title: "Prohibited products on Gumroad")
    set_meta_tag(name: "description", content: "Understand what products and activities are not allowed on Gumroad to comply with our policies.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: prohibited_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Prohibited products on Gumroad")
    set_meta_tag(property: "og:description", content: "Understand what products and activities are not allowed on Gumroad to comply with our policies.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: prohibited_url)
  end

  def terms
    set_meta_tag(title: "Gumroad terms of service")
    set_meta_tag(name: "description", content: "Review the rules and guidelines for using Gumroad's services. Stay informed and compliant.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: terms_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Gumroad terms of service")
    set_meta_tag(property: "og:description", content: "Review the rules and guidelines for using Gumroad's services. Stay informed and compliant.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: terms_url)
  end

  def features_md
    render plain: FeaturesMarkdownGenerator.call, content_type: "text/markdown"
  end

  def saas
    set_meta_tag(title: "Gumroad for SaaS: Sell software with license keys, subscriptions, and more")
    set_meta_tag(name: "description", content: "Sell software and SaaS with Gumroad. We handle checkout, license keys, subscriptions, taxes, fraud, and chargebacks so you can keep building.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: saas_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Gumroad for SaaS: Sell software with license keys, subscriptions, and more")
    set_meta_tag(property: "og:description", content: "Sell software and SaaS with Gumroad. We handle checkout, license keys, subscriptions, taxes, fraud, and chargebacks so you can keep building.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: saas_url)
  end

  def sell_ebooks
    title = "Sell ebooks online with Gumroad: PDF, EPUB, and print"
    description = "Sell your ebook as a PDF or EPUB, and printed copies from the same page. No monthly fee. You pay 10% + 50¢ plus card processing on sales you bring."
    set_meta_tag(title:)
    set_meta_tag(name: "description", content: description)
    set_meta_tag(tag_name: "link", rel: "canonical", href: sell_ebooks_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: title)
    set_meta_tag(property: "og:description", content: description)
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: sell_ebooks_url)
    @prev_week_payout_usd = prev_week_payout_usd
  end

  # Off for everyone until the sell_3d_page flag is on. Not in EDGE_CACHEABLE_ACTIONS:
  # the flag can be on for one signed-in account, so a shared cache must not hold the page.
  def sell_3d
    e404 unless Feature.active?(:sell_3d_page, logged_in_user)

    title = "Sell 3D models and assets on Gumroad"
    description = "Sell your 3D models, assets, and tools to buyers who already shop for 3D work on Gumroad. No monthly charges."
    set_meta_tag(title:)
    set_meta_tag(name: "description", content: description)
    set_meta_tag(tag_name: "link", rel: "canonical", href: sell_3d_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: title)
    set_meta_tag(property: "og:description", content: description)
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: sell_3d_url)

    @earnings = SELL_3D_EARNINGS
    @category_url = UrlService.discover_full_path("/3d")
    @subcategories = sell_3d_subcategories
  end

  # Pages for creators who compare Gumroad with another platform, one per competitor.
  # Off for everyone until the alternative_pages flag is on. Not in EDGE_CACHEABLE_ACTIONS:
  # the flag can be on for one signed-in account, so a shared cache must not hold the page.
  ALTERNATIVES = {
    "lemon-squeezy" => {
      title: "Lemon Squeezy is shutting down: move to Gumroad",
      description: "Lemon Squeezy stops payments on March 31, 2027. See how to move your products to Gumroad, what it costs, and what you cannot bring.",
    },
    "patreon" => {
      title: "Patreon alternative for memberships and products: Gumroad",
      description: "Compare Gumroad and Patreon: fees, membership tiers, one-time sales, and how people find you. See when each one costs less.",
    },
  }.freeze

  LEMON_SQUEEZY_PAYMENTS_END_ON = Date.new(2027, 3, 31)
  LEMON_SQUEEZY_START_MOVE_BY = Date.new(2027, 1, 15)
  LEMON_SQUEEZY_AFTER_DEADLINE = {
    title: "Move from Lemon Squeezy to Gumroad",
    description: "Set up your products on Gumroad. Replace your old sales links and show subscribers how to sign up again.",
  }.freeze

  def alternative
    e404 unless Feature.active?(:alternative_pages, logged_in_user)

    slug = params[:competitor]
    alternative = ALTERNATIVES.fetch(slug)
    if slug == "lemon-squeezy"
      @days_until_payments_end = (LEMON_SQUEEZY_PAYMENTS_END_ON - Date.current).to_i
      alternative = LEMON_SQUEEZY_AFTER_DEADLINE if @days_until_payments_end.negative?
    end
    url = alternative_url(competitor: slug)
    set_meta_tag(title: alternative[:title])
    set_meta_tag(name: "description", content: alternative[:description])
    set_meta_tag(tag_name: "link", rel: "canonical", href: url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: alternative[:title])
    set_meta_tag(property: "og:description", content: alternative[:description])
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: url)
    @prev_week_payout_usd = prev_week_payout_usd
    # The page describes the importer only to visitors who can open it, so this uses current_user, as the importer does.
    @lemon_squeezy_import_available = Feature.active?(:lemon_squeezy_import, current_user)

    render "home/alternatives/#{slug.underscore}"
  end

  def small_bets
    set_meta_tag(title: "Small Bets by Gumroad")
    set_meta_tag(name: "description", content: "Explore the Small Bets initiative by Gumroad. Learn, experiment, and grow with small, actionable projects.")
    set_meta_tag(tag_name: "link", rel: "canonical", href: small_bets_url, head_key: "canonical")
    set_meta_tag(property: "og:title", content: "Small Bets by Gumroad")
    set_meta_tag(property: "og:description", content: "Explore the Small Bets initiative by Gumroad. Learn, experiment, and grow with small, actionable projects.")
    set_meta_tag(property: "og:type", content: "website")
    set_meta_tag(property: "og:url", content: small_bets_url)
  end

  private
    def hide_layouts
      @hide_layouts = true
    end

    # Entity markup for the homepage only: this page is the canonical address of the site
    # (/) and neither block varies by visitor, so the response stays edge-cacheable. Every
    # sameAs value is already linked from home/shared/_footer and _nav.
    def set_organization_structured_data
      organization_id = "#{root_url}#organization"

      set_meta_tag(tag_name: "script", type: "application/ld+json", head_key: "organization-json-ld", inner_content: {
                     "@context" => "https://schema.org",
                     "@type" => "Organization",
                     "@id" => organization_id,
                     "name" => "Gumroad",
                     "url" => root_url,
                     "logo" => helpers.image_url("pink-icon.png"),
                     "sameAs" => ORGANIZATION_SAME_AS,
                   })
      set_meta_tag(tag_name: "script", type: "application/ld+json", head_key: "website-json-ld", inner_content: {
                     "@context" => "https://schema.org",
                     "@type" => "WebSite",
                     "@id" => "#{root_url}#website",
                     "name" => "Gumroad",
                     "url" => root_url,
                     "publisher" => { "@id" => organization_id },
                   })
    end

    # The 3D category's Discover subcategories, each with the ones below it, so the page
    # only names categories buyers can browse.
    def sell_3d_subcategories
      category = Taxonomy.find_by(slug: "3d", parent_id: nil)
      return [] if category.nil?

      children_by_parent_id = Taxonomy.where(parent_id: category.children.select(:id)).order(:slug).group_by(&:parent_id)
      category.children.order(:slug).map do |child|
        path = "/3d/#{child.slug}"
        {
          label: sell_3d_label(child),
          url: UrlService.discover_full_path(path),
          children: children_by_parent_id.fetch(child.id, []).map do |grandchild|
            { label: sell_3d_label(grandchild), url: UrlService.discover_full_path("#{path}/#{grandchild.slug}") }
          end,
        }
      end
    end

    def sell_3d_label(taxonomy)
      Discover::TaxonomyPresenter::TAXONOMY_LABELS.fetch(taxonomy.slug, taxonomy.slug.titleize)
    end

    def prev_week_payout_usd
      @payout_read_stalled = false
      $redis.get(RedisKey.prev_week_payout_usd).presence || PREV_WEEK_PAYOUT_DEFAULT
    rescue *REDIS_TRANSPORT_ERRORS
      @payout_read_stalled = true
      PREV_WEEK_PAYOUT_DEFAULT
    end

    def edge_cacheable_request?
      request.get? && request.cookies.empty? && !user_signed_in? &&
        EDGE_CACHEABLE_ACTIONS.include?(action_name) &&
        params.keys.none? { |key| key.start_with?("utm_") }
    end

    # Runs before ApplicationController's callbacks (prepend_before_action) so
    # the session is already marked as skipped by the time callbacks like
    # set_recommender_model_name and set_signup_referrer try to write to it —
    # otherwise those writes would emit a Set-Cookie and defeat CDN caching.
    def prepare_edge_cacheable_response
      @edge_cacheable_response = true
      request.session_options[:skip] = true
    end

    # ApplicationController sets a _gumroad_guid analytics cookie for every
    # visitor that doesn't have one. Skip it on edge-cacheable responses: a
    # Set-Cookie header prevents CDN caching, and a shared cache must never
    # hand one visitor's guid to another. The guid gets assigned on the
    # visitor's first non-marketing-page request instead.
    def set_gumroad_guid
      return if @edge_cacheable_response

      super
    end

    # inertia_rails adds an after_action that writes an XSRF-TOKEN cookie
    # whenever forgery protection is on. These marketing pages are GET-only —
    # the footer's follow form already posts without an authenticity token
    # (it's static HTML) and relies on the app's null-session forgery
    # strategy — so on edge-cacheable responses we turn forgery protection
    # off to keep the response cookie-free. A per-visitor CSRF token baked
    # into shared cached HTML would be useless anyway: every visitor would
    # receive the same token.
    def protect_against_forgery?
      return false if @edge_cacheable_response

      super
    end

    def set_edge_cache_headers
      return unless response.status == 200
      # A figure degraded from a stalled read must not be published by the shared cache.
      return if @payout_read_stalled
      # Belt and braces: if anything still wrote a cookie, keep the default
      # private cache behavior rather than letting a shared cache store it.
      return if response.headers["Set-Cookie"].present?

      # Browsers revalidate after 60s; the CDN keeps a copy for 5 minutes
      # (s-maxage) and may serve it stale for up to an hour while it refetches
      # in the background (stale-while-revalidate). Rails serializes this as:
      # "max-age=60, public, stale-while-revalidate=3600, s-maxage=300".
      expires_in 1.minute, public: true, "s-maxage": 5.minutes, stale_while_revalidate: 1.hour
    end
end
