# frozen_string_literal: true

class UsersController < ApplicationController
  include ProductsHelper, SearchProducts, CustomDomainConfig, SocialShareUrlHelper, ActionView::Helpers::SanitizeHelper,
          AffiliateCookie

  include PageMeta::Favicon, PageMeta::User, PageMeta::Product
  include RendersCustomHtmlPages
  include CurrencyHelper

  self.buyer_currency_footer_actions = %w[show coffee].freeze

  before_action :authenticate_user!, except: %i[show coffee subscribe subscribe_preview email_unsubscribe add_purchase_to_library session_info current_user_data landing_iframe_content landing_version landing_products]

  after_action :verify_authorized, only: %i[deactivate edit]

  around_action :use_primary_for_landing_iframe, only: %i[landing_iframe_content landing_version landing_products]
  before_action :set_as_modal, only: %i[show]
  before_action :set_user_and_custom_domain_config, only: %i[show edit coffee subscribe subscribe_preview landing_iframe_content landing_version landing_products]
  before_action :set_noindex_header_for_unproven_storefront, only: %i[show coffee subscribe subscribe_preview landing_iframe_content]
  before_action :set_page_attributes, only: %i[show]
  # One-click unsubscribe (RFC 8058) is a POST from the mail provider, with no session or CSRF token.
  skip_before_action :verify_authenticity_token, only: %i[email_unsubscribe]
  before_action :set_user_for_action, only: %i[email_unsubscribe]
  before_action :check_if_needs_redirect, only: %i[show]
  before_action :set_affiliate_cookie, only: %i[show]
  before_action :render_custom_html_if_present, only: %i[show]

  layout "inertia", only: %i[show subscribe coffee subscribe_preview]

  def show
    format_search_params!

    respond_to do |format|
      format.html do
        set_user_page_meta(@user)
        set_profile_home_seo_meta(@user)
        set_profile_canonical_tag(@user)
        set_favicon_meta_tags(@user)
        props = ProfilePresenter.new(pundit_user:, seller: @user).profile_props(seller_custom_domain_url:, request:)
        set_profile_page_crawl_fallback(props)
        render inertia: "Users/Show", props:
      end
      format.json { render json: ProfilePresenter::PublicApiProps.new(seller: @user, seller_custom_domain_url:).props }
      format.any { e404 }
    end
  end

  def landing_iframe_content
    return head :not_found unless custom_html_visible?

    apply_custom_html_response_headers
    # Alone among the custom-HTML embeds this body can be derived from the visitor's IP (the
    # prices below), so one visitor's currency must never be replayed to the next. Rails'
    # default `private` already says so; state it explicitly because nothing else here would
    # catch an edge cache rule or a future `expires_in` from turning this response shared.
    # Unconditional, so the headers don't flip with the page's content.
    response.cache_control.replace(private: true, no_store: true)
    # Skipped for pages that reference no price: the build is uncached, per-request work for up
    # to Pages::ProfileData::MAX_ITEMS products, and a page with no reference cannot consume it.
    prices_referenced = Pages::ProductPrices.referenced_in?(@user.custom_html)
    prices = prices_referenced ? Pages::ProductPrices.build(@user, ip: request.remote_ip, preferred_currency: buyer_currency_preference(request)) : {}
    interpolated = Pages::Interpolator.interpolate_profile(@user.custom_html, profile: @user, prices:)
    render html: profile_custom_html_document(
      interpolated,
      data_json: ERB::Util.json_escape(Pages::ProfileData.build(@user).to_json),
      prices_json: prices_referenced ? ERB::Util.json_escape(prices.to_json) : nil,
      live_fields: params[:preview].present? && current_seller_owns_profile?,
      navigation_bridge: custom_html_navigation_bridge_script(allowed_hostnames: profile_store_hostnames(@user)),
      follow_bridge: FOLLOW_BRIDGE_SCRIPT,
      products_bridge: PRODUCTS_BRIDGE_SCRIPT,
      storage_bridge: Feature.active?(:custom_page_storage_bridge, @user) ? STORAGE_BRIDGE_SCRIPT : "",
    ).html_safe, layout: false
  end

  def landing_version
    return render_landing_version(visible: false, page: nil) unless current_seller_owns_profile?
    page = @user.page
    render_landing_version(visible: @user.custom_landing_page_visible?, page:)
  end

  # One slice of the seller's catalogue for the gumroad:products bridge
  # (gumroad-private#1691). Fetched by the trusted wrapper on the sandboxed
  # page's behalf — the page itself can't (CUSTOM_HTML_CSP sets connect-src
  # 'none'), which is why the injected payload alone truncates at MAX_ITEMS.
  # The seller comes from the request host/path, exactly like the embed
  # itself; nothing client-supplied picks the account. Everything returned is
  # data the page 1 payload already exposes publicly.
  def landing_products
    return head :not_found unless custom_html_visible?

    render_custom_html_products_slice(@user)
  end

  def edit
    if @user != current_seller
      skip_authorization
      e404
    end

    authorize [:settings, :profile], :show?

    redirect_to profile_url(host: DOMAIN), allow_other_host: true
  end

  def coffee
    product = @user.products.visible_and_not_archived.find_by(native_type: Link::NATIVE_TYPE_COFFEE)

    if params[:purchase_email].present?
      flash[:notice] = if params[:purchase_free] == "true"
        "You signed up with #{@user.name_or_username} for free. We emailed the details to #{params[:purchase_email]}."
      else
        "Your purchase was successful! We sent a receipt to #{params[:purchase_email]}."
      end
      flash.keep(:coffee_purchase_id)
      # The custom page has no place for the notice, so the buyer lands on the standard page.
      return redirect_to(product_custom_html_visible?(product) ? "#{request.path}?native=true" : request.path)
    end

    e404 if product.nil?
    set_favicon_meta_tags(@user)
    set_user_page_meta(@user)

    # /coffee is a coffee product's canonical URL, so a published landing page has to
    # render here too — otherwise the seller's own product link shows the standard page.
    # The custom page's buy button arrives as /l/:permalink?wanted=true, which redirects
    # here (LinksController#show) carrying the flag; re-rendering the custom page would
    # send the buyer back to the button they just clicked. ?native=true is the same
    # standard-page escape /l/:permalink offers.
    if product_custom_html_visible?(product) && params[:wanted] != "true" && params[:native] != "true"
      coffee_url = custom_domain_coffee_url(protocol: PROTOCOL, host: custom_domain_host_for_meta(product) || @user.subdomain_with_protocol)
      nonce = SecureHeaders.content_security_policy_script_nonce(request)
      # /coffee is the product's canonical URL, so a ?code= on it means the same thing here as on
      # /l/:permalink: the wrapper carries it into checkout and the frame prices the page with it.
      offer_code = params[:offer_code].presence || params[:code].presence
      return render html: product_custom_html_wrapper_document(product, nonce:, offer_code:, canonical_url: coffee_url).html_safe, layout: false
    end

    set_meta_tag(title: product.name)

    profile_presenter = ProfilePresenter.new(pundit_user:, seller: @user)
    product_presenter = ProductPresenter.new(pundit_user:, product:, request:)
    product_props = product_presenter.product_props(seller_custom_domain_url:, recommended_by: params[:recommended_by])

    render inertia: "Users/Coffee", props: {
      **product_props,
      creator_profile: profile_presenter.creator_profile,
      finished_purchase: finished_coffee_purchase_props,
    }
  end

  def subscribe
    set_user_page_meta(@user)
    set_favicon_meta_tags(@user)
    set_meta_tag(title: "Subscribe to #{@user.name.presence || @user.username}")
    render inertia: "Users/Subscribe", props: {
      creator_profile: ProfilePresenter.new(pundit_user:, seller: @user).creator_profile
    }
  end

  def subscribe_preview
    set_user_page_meta(@user)

    render inertia: "Users/SubscribePreview", props: {
      avatar_url: @user.resized_avatar_url(size: 240),
      title: @user.name_or_username,
      bio: @user.bio.presence,
    }
  end

  def current_user_data
    if user_signed_in?
      render json: { success: true, user: UserPresenter.new(user: pundit_user.seller).as_current_seller }
    else
      render json: { success: false }, status: :unauthorized
    end
  end

  def session_info
    render json: { success: true, is_signed_in: user_signed_in? }
  end

  def email_unsubscribe
    @action = params[:action]

    if params[:email_type] == "notify"
      @user.enable_payment_email = false
      flash[:notice] = "You have been unsubscribed from purchase notifications."
    elsif params[:email_type] == "free_downloads"
      @user.enable_free_downloads_email = false
      flash[:notice] = "You have been unsubscribed from free download notifications."
    elsif params[:email_type] == "seller_update"
      @user.weekly_notification = false
      flash[:notice] = "You have been unsubscribed from weekly sales updates."
    elsif params[:email_type] == "product_update"
      @user.announcement_notification_enabled = false
      flash[:notice] = "You have been unsubscribed from Gumroad announcements."
    end

    @user.save!
    flash[:notice_style] = "success"
    redirect_to root_path
  end

  def deactivate
    authorize current_seller

    if current_seller.deactivate!
      sign_out
      flash[:notice] = "Your account has been successfully deleted. Thank you for using Gumroad."
      render json: { success: true }
    else
      render json: { success: false, message: "We could not delete your account. Please try again later." }
    end
  rescue User::UnpaidInstallmentPlanError => e
    render json: {
      success: false,
      message: "You still have payments due on your installment plan for #{e.product_name}. You can delete your account once the plan is paid in full. If you need help, contact support."
    }
  rescue User::UnpaidBalanceError => e
    retry if current_seller.forfeit_unpaid_balance!(:account_closure)

    render json: {
      success: false,
      message: "Cannot delete due to an unpaid balance of #{e.amount}."
    }
  end

  def add_purchase_to_library
    # A malformed or legacy request can send `user` as a scalar, an array, or not at all;
    # read that as absent rather than raising while parsing this public endpoint's params.
    user_params = params["user"]
    return render json: { success: false } unless user_params.is_a?(ActionController::Parameters)

    purchase = Purchase.find_by_external_id(user_params["purchase_id"])
    if purchase.present? && ActiveSupport::SecurityUtils.secure_compare(purchase.email.to_s, user_params["purchase_email"].to_s)
      # A reassignment-locked purchase is frozen by our support team while its
      # ownership is being reviewed, so knowing the purchase email is not
      # enough to move it into another account. Deny before changing the
      # purchaser or signing anyone in.
      return render json: { success: false } if purchase.is_reassignment_locked?
      # The confirm page exposes this id, and a seller's own purchase email is public.
      # Moving the purchase makes is_test_purchase? false, so the delivery guard stops applying.
      return render json: { success: false } if purchase.is_test_purchase?

      if logged_in_user.present?
        return render json: { success: false, error_message: "This is your customer's purchase, so it can't be moved into your account." } if purchase.claim_by_seller?(logged_in_user)
        return render json: { success: false, error_message: TransferredPurchaseAccess::TRANSFERRED_PURCHASE_ALERT } if purchase.transferred_to_another_user?(logged_in_user)

        purchase.purchaser = logged_in_user
        # Same legacy charge-incomplete successful rows as change_purchaser: skip
        # charge-field validators so a library claim does not silently no-op.
        purchase.save!(validate: false)
        return render json: { success: true, redirect_location: library_path }
      else
        user = User.alive.find_by(email: purchase.email)
        if user.present? && user.valid_password?(user_params["password"]) && !purchase.transferred_to_another_user?(user)
          purchase.purchaser = user
          purchase.save!(validate: false)

          sign_in_or_prepare_for_two_factor_auth(user)

          # If the user doesn't require 2FA, they will be redirected to library_path by TwoFactorAuthenticationController
          return render json: { success: true, redirect_location: two_factor_authentication_path(next: library_path) }
        end
      end
    end
    render json: { success: false }
  end

  private
    # Lets the page report the sale to the seller's analytics. The flash lasts one page view, so a reload reports nothing.
    def finished_coffee_purchase_props
      return if flash[:coffee_purchase_id].blank?

      # The purchase was just created and may not be on the replica yet.
      use_primary_database do
        purchase = @user.sales.find_by_external_id(flash[:coffee_purchase_id])
        next if purchase.nil?

        {
          id: purchase.external_id,
          product_permalink: purchase.link.unique_permalink,
          product_has_third_party_analytics: purchase.link.has_third_party_analytics?("receipt"),
          seller_analytics: PurchaseSellerAnalyticsPresenter.new(purchase).props,
        }
      end
    end

    # The profile ships as an Inertia shell: the name, bio and product links live only in the
    # payload, so a fetcher that does not run JavaScript reads an empty <body>. Skipped for an
    # Inertia visit, where no document is served.
    def set_profile_page_crawl_fallback(props)
      return if request.inertia?

      # The page renders only sections a tab points at, in tab order; a saved section that no tab
      # references never appears, so linking its products would be crawler-only.
      sections_by_id = Array(props[:sections]).index_by { _1[:id] }
      sections = Array(props[:tabs]).flat_map { _1[:sections] }.uniq.filter_map { sections_by_id[_1] }
      cards = sections.flat_map do |section|
        case section[:type]
        when "SellerProfileProductsSection" then Array(section.dig(:search_results, :products))
        # A featured section carries the product page's payload, with its card under :product.
        when "SellerProfileFeaturedProductSection" then [section.dig(:props, :product)].compact
        else []
        end
      end
      products = cards.uniq { _1[:id] }.filter_map do |card|
        href = card[:url].presence || card[:long_url].presence
        { href:, label: card[:name] } if href.present? && card[:name].present?
      end

      @seo_profile_fallback = { name: @user.name_or_username, bio: @user.bio, products: }
    end

    # The profile is authored entirely through the seller's agent + CLI, so the
    # custom HTML never carries a buy affordance — there's no checkout bridge or
    # ?wanted=true fall-through like the product landing page has. Store links
    # inside the sandboxed iframe reach the top-level window through the
    # gumroad:navigate postMessage bridge (see
    # profile_custom_html_wrapper_document).
    def render_custom_html_if_present
      return unless custom_html_visible?
      # The public profile also answers JSON (GET /:username.json) with the
      # documented profile payload — only intercept the HTML profile page.
      return unless request.format.html?

      render html: profile_custom_html_wrapper_document(@user).html_safe, layout: false
    end

    # True for the seller and for any team member acting as the seller (admin/marketing can edit the
    # profile per Settings::ProfilePolicy), so the live-fields preview and live reload reach every
    # editor, not just the owner. current_seller is the account the viewer is acting as and is only
    # set to a seller the viewer is a validated member of, so this never leaks to other visitors.
    def current_seller_owns_profile?
      current_seller.present? && current_seller == @user
    end

    # set_user_and_custom_domain_config already 404s any non-active account
    # before these actions run (unlike products, which aren't gated on alive?
    # upstream), so there's no owner/team preview branch to add here.
    def custom_html_visible?
      @user.custom_landing_page_visible?
    end

    def profile_landing_src(user, suffix)
      @is_user_custom_domain ? "/landing/#{suffix}" : "/#{user.username}/landing/#{suffix}"
    end

    # Navigation-bridge allowlist: request host, canonical subdomain, live custom
    # domain. Product URLs in gumroad-data are built on the subdomain
    # (Link#long_url), so a custom-domain visitor still needs that host. The
    # parent-side check is the security boundary — the sandboxed child is untrusted.
    def profile_store_hostnames(user)
      hostnames = []
      # Only trust the request host when it is one of the seller's OWN hosts
      # (their subdomain or custom domain). When the profile is viewed on a
      # shared Gumroad host (e.g. gumroad.com/:username before the subdomain
      # redirect), adding request.host would let the seller's sandboxed HTML
      # navigate the visitor's tab to arbitrary gumroad.com paths — the
      # allowlist must only ever contain hosts this seller controls.
      hostnames << request.host unless VALID_REQUEST_HOSTS.include?(request.host)
      hostnames.concat(user.custom_html_store_hostnames)
      hostnames.compact.uniq
    end

    # Omit allow-same-origin (opaque origin — no gumroad.com cookies or parent
    # DOM) and allow-top-navigation (seller HTML cannot drive the tab). Store
    # navigation is a postMessage handshake: gumroad:navigate, then this wrapper
    # validates against the seller's store hostnames. Without the bridge, a
    # product link navigates the iframe onto the opaque origin and checkout breaks.
    def profile_custom_html_wrapper_document(user)
      storage_token = SecureRandom.hex(16) if Feature.active?(:custom_page_storage_bridge, user)
      iframe_src = profile_landing_src(user, "embed")
      iframe_src += "#gumroad-storage=#{storage_token}" if storage_token
      title = ERB::Util.h(user.name_or_username.to_s)
      document_title = ERB::Util.h(profile_home_title(user))
      canonical = ERB::Util.h(user.profile_url(custom_domain_url: seller_canonical_domain_url(user) || seller_custom_domain_url).to_s)
      description = ERB::Util.h(profile_home_meta_description(user))
      store_hostnames_json = ERB::Util.json_escape(profile_store_hostnames(user).to_json)
      nonce = SecureHeaders.content_security_policy_script_nonce(request)
      # This <head> is hand-built (bypasses PageMeta::Favicon). user.avatar_url
      # always resolves — to the default avatar when none is uploaded — so
      # this always emits a seller-scoped icon.
      favicon_url = ERB::Util.h(user.avatar_url)
      favicon_tags = <<~HTML.strip
        <link rel="shortcut icon" href="#{favicon_url}">
        <link rel="apple-touch-icon" href="#{favicon_url}">
      HTML
      # This <head> is hand-built, so the banner fallback must be an absolute URL:
      # a relative path would resolve against the seller's custom domain, which
      # does not serve Gumroad's assets.
      share_card = PageMeta::ShareCard.for(user)
      share_image_tags = if share_card
        share_card.to_html
      else
        banner_url = ERB::Util.h(ActionController::Base.helpers.image_url("opengraph_image.png"))
        %(<meta property="og:image" content="#{banner_url}">\n<meta property="og:image:alt" content="Gumroad">)
      end
      verification_tags = [
        ["facebook-domain-verification", facebook_domain_verification_content(user)],
        ["google-site-verification", google_domain_verification_content(user)],
      ].filter_map do |name, content|
        %(<meta name="#{name}" content="#{ERB::Util.h(content)}">) if content
      end
      live_reload = if current_seller_owns_profile?
        custom_html_live_reload_script(version_src: profile_landing_src(user, "version"), nonce:)
      else
        ""
      end
      <<~HTML
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>#{document_title}</title>
            <link rel="canonical" href="#{canonical}">
            #{favicon_tags}
            <meta property="og:title" content="#{document_title}">
            <meta property="og:type" content="profile">
            <meta property="og:url" content="#{canonical}">
            <meta name="description" content="#{description}">
            <meta property="og:description" content="#{description}">
            #{share_image_tags}
            #{verification_tags.join("\n")}
            #{profile_custom_html_analytics_head(user)}
            <meta name="csrf-token" content="#{CsrfTokenInjector::TOKEN_PLACEHOLDER}">
            <style>html,body{margin:0;padding:0;height:100%;overflow:hidden}iframe{display:block;width:100%;height:100%;border:0}#{custom_html_wrapper_theme_background_css(user)}#{CUSTOM_HTML_FLASH_BANNER_CSS}</style>
            #{custom_html_storage_wrapper_script(seller_external_id: user.external_id, token: storage_token, nonce:) if storage_token}
          </head>
          <body>
            <iframe
              id="gumroad-landing-frame"
              src="#{ERB::Util.h(storage_token ? 'about:blank' : iframe_src)}"
              title="#{title}"
              sandbox="#{CUSTOM_HTML_SANDBOX}"
              #{'referrerpolicy="no-referrer"' if storage_token}
            ></iframe>
            #{custom_html_storage_frame_navigation_script(iframe_src:, nonce:) if storage_token}
            #{custom_html_wrapper_flash_banner(nonce:)}
            <script nonce="#{ERB::Util.h(nonce)}" data-cfasync="false">
              (function () {
                var frame = document.getElementById("gumroad-landing-frame");
                var STORE_HOSTNAMES = #{store_hostnames_json};
                #{custom_html_navigation_allowlist_js.indent(16).strip}
                window.addEventListener("message", function (e) {
                  // Opaque-origin e.origin isn't a usable check — gate on e.source.
                  if (!frame || e.source !== frame.contentWindow) return;
                  if (!e.data || typeof e.data !== "object" || e.data.type !== "gumroad:navigate") return;
                  var url;
                  try { url = new URL(String(e.data.url), window.location.href); } catch (_err) { return; }
                  // The iframe content is seller-authored and untrusted: only
                  // navigate the visitor's tab to this seller's own store or one
                  // of Gumroad's blessed account/cart paths, and only over
                  // http(s) — never javascript:/data:/etc.
                  if (url.protocol !== "https:" && url.protocol !== "http:") return;
                  var destination = gumroadNavigationTarget(url, STORE_HOSTNAMES);
                  if (destination === null) return;
                  window.location.href = destination;
                });
              })();
            </script>
            #{custom_html_follow_wrapper_script(seller_external_id: user.external_id, nonce:)}
            #{custom_html_products_wrapper_script(products_src: profile_landing_src(user, "products"), nonce:)}
            #{custom_html_background_wrapper_script(nonce:)}
            #{live_reload}
          </body>
        </html>
      HTML
    end

    # Profile counterpart of LinksController#custom_html_analytics_head: a custom
    # profile bypasses Inertia, so analytics would never load (#5676). Tracking
    # runs only in this trusted wrapper (global CSP allowlists the hosts), never
    # in the sandboxed iframe. No permalink/name routes the shared entry point
    # to its profile branch — page-view + pixel init + universal snippets, no
    # product events or checkout listener.
    def profile_custom_html_analytics_head(user)
      return "" unless analytics_enabled?(seller: user)

      analytics = user.analytics_data
      # Universal snippets scoped to "product"/"receipt" belong to the purchase
      # flow; only "all" runs on the profile. The snippet iframe URL is
      # username-based, so it's only offered when a username exists.
      has_universal_third_party_analytics =
        user.username.present? && user.third_party_analytics.universal.alive.where(location: "all").exists?
      has_configured_pixel = analytics.values_at(:google_analytics_id, :facebook_pixel_id, :tiktok_pixel_id).any?(&:present?)
      return "" unless has_configured_pixel || has_universal_third_party_analytics

      props = {
        seller_id: user.external_id,
        analytics:,
        tracking_enabled: true,
        has_universal_third_party_analytics:,
        third_party_analytics_domain: THIRD_PARTY_ANALYTICS_DOMAIN,
        username: user.username,
      }

      # All three enabled flags are "true" (not per-pixel), and the props JSON is
      # escaped with ERB::Util.h because it sits in a double-quoted attribute —
      # same rationale as LinksController#custom_html_analytics_head.
      <<~HTML.strip
        <meta property="gr:google_analytics:enabled" content="true">
        <meta property="gr:fb_pixel:enabled" content="true">
        <meta property="gr:tiktok_pixel:enabled" content="true">
        <meta name="gr:custom-html-analytics" content="#{ERB::Util.h(props.to_json)}">
        #{helpers.vite_typescript_tag("custom_html_analytics")}
      HTML
    end

    def check_if_needs_redirect
      return if request.format.json?

      if !@is_user_custom_domain && @user.subdomain_with_protocol.present?
        redirect_to root_url(host: @user.subdomain_with_protocol, params: request.query_parameters),
                    status: :moved_permanently, allow_other_host: true
      end
    end

    def set_page_attributes
      set_meta_tag(title: @user.name_or_username)
      @body_id = "user_page"
    end

    def set_user_for_action
      @user = User.find_by_secure_external_id(params[:id], scope: "email_unsubscribe")
      return if @user.present?

      # A POST carries no CSRF token, so only the signed id may act.
      e404 if request.post?

      if user_signed_in? && logged_in_user.external_id == params[:id]
        @user = logged_in_user
      else
        user = User.find_by_external_id(params[:id])
        if user.present?
          destination_url = user_unsubscribe_url(id: user.secure_external_id(scope: "email_unsubscribe", expires_at: 2.days.from_now), email_type: params[:email_type])

          # Bundle confirmation_text and destination into a single encrypted payload
          secure_payload = {
            destination: destination_url,
            confirmation_texts: [user.email],
            created_at: Time.current.to_i
          }
          encrypted_payload = SecureEncryptService.encrypt(secure_payload.to_json)

          message = "Please enter your email address to unsubscribe"
          error_message = "Email address does not match"
          field_name = "Email address"

          redirect_to secure_url_redirect_path(
            encrypted_payload: encrypted_payload,
            message: message,
            field_name: field_name,
            error_message: error_message
          )
          return
        end
      end

      e404 if @user.nil?
    end
end
