# frozen_string_literal: true

class LinksController < ApplicationController
  include ProductsHelper, SearchProducts, PreorderHelper, ActionView::Helpers::TextHelper,
          ActionView::Helpers::AssetUrlHelper, CustomDomainConfig, AffiliateCookie,
          CreateDiscoverSearch, DiscoverCuratedProducts, FetchProductByUniquePermalink

  include PageMeta::Favicon, PageMeta::Product
  include RequireAccountEmail
  include RendersCustomHtmlPages
  include MobileAppWebView

  enable_mobile_app_web_view only: %i[new create edit]

  # Products/Show and Products/Profile/Show both render from #show.
  self.buyer_currency_footer_actions = %w[show].freeze

  DEFAULT_PRICE = 500
  PRICE_INPUT_MAX_LENGTH = 64
  PRICE_INPUT_PATTERN = /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/
  # How long the save waits for a concurrent save of the same product to release
  # the `links` row before it answers the retryable 409 below. A longer wait only
  # holds a Puma thread and a DB connection on a save that fails anyway.
  EDITOR_SAVE_LOCK_WAIT_TIMEOUT_SECONDS = 1
  # A lock-wait timeout means a concurrent save of the same product holds the
  # row lock, so the client should wait for it to commit — not reload, which
  # re-enters the same queue.
  EDITOR_SAVE_LOCK_RETRY_AFTER_SECONDS = 5
  # One report per product per window: repeats from the same client carry no
  # information past the first, and reporting every one drowns the tracker.
  EDITOR_SAVE_LOCK_REPORT_WINDOW = 10.minutes
  # Blocker-probe bounds. The probe runs inside the rescue that owes the client a 409,
  # so each read is capped three ways: statement time, rows, and SQL text length.
  EDITOR_SAVE_LOCK_PROBE_TIMEOUT_MS = 250
  EDITOR_SAVE_LOCK_PROBE_ROW_LIMIT = 5
  EDITOR_SAVE_LOCK_PROBE_SQL_LENGTH = 300
  TRANSPARENT_1X1_GIF = "GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xFF\xFF\xFF!\xF9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;".b.freeze

  prepend_before_action :disable_third_party_analytics!, only: :cart_items_count



  PUBLIC_ACTIONS = %i[show search increment_views track_user_action cart_items_count landing_iframe_content landing_version].freeze
  before_action :authenticate_user!, except: PUBLIC_ACTIONS
  after_action :verify_authorized, except: PUBLIC_ACTIONS
  skip_before_action :require_account_email, only: PUBLIC_ACTIONS + %i[publish]

  around_action :use_primary_for_landing_iframe, only: %i[landing_iframe_content landing_version]
  before_action :fetch_product_for_show, only: %i[show landing_iframe_content landing_version]
  before_action :check_banned, only: %i[show landing_iframe_content landing_version]
  before_action :ensure_seller_is_not_deleted, only: %i[show landing_iframe_content landing_version]
  before_action :set_x_robots_tag_header, only: :show
  # Before render_custom_html_if_present, which ends the request for a custom HTML page.
  before_action :set_noindex_header_for_hidden_product, only: %i[show landing_iframe_content]
  before_action :check_payment_details, only: :index

  before_action :set_affiliate_cookie, only: [:show]

  before_action :fetch_product, only: %i[increment_views track_user_action]
  before_action :check_if_needs_redirect, only: [:show]
  before_action :ensure_domain_belongs_to_seller, only: %i[show landing_iframe_content landing_version]
  before_action :render_custom_html_if_present, only: [:show]
  before_action :prepare_product_page, only: %i[show]
  before_action :fetch_product_and_enforce_ownership, only: %i[destroy]
  before_action :fetch_product_and_enforce_access, only: %i[update publish unpublish release_preorder update_sections disable_downloads_for_all_files stamp_all_pdfs]

  # Declared after #show's other before_actions on purpose: this keeps the boundary the old
  # in-action pin drew, leaving the product and seller lookups above on the replica.
  around_action :use_primary_database, only: :show

  layout "inertia", only: %i[index new show cart_items_count edit]

  # Reload an older bundle before it calculates option prices with the new rounding rules.
  inertia_config version: -> { "buyer-pricing-v2" if action_name == "show" && Checkout::PagePrice.enabled_for?(@product&.user) }

  def index
    authorize Link

    set_meta_tag(title: "Products")

    render inertia: "Products/Index", props: products_page_presenter.page_props
  end

  def new
    authorize Link

    set_meta_tag(title: "What are you creating?")
    render inertia: "Products/New", props: ProductPresenter.new_page_props(current_seller:).merge(
      is_mobile_app_web_view: params[:display] == "mobile_app" || session[:mobile_app_web_view] == true
    )
  end

  def create
    authorize Link

    if params[:link][:is_physical]
      return head :forbidden unless current_seller.can_create_physical_products?
      params[:link][:quantity_enabled] = true
    end

    # Assigning a value that is not in the enum's mapping raises ArgumentError
    # from the attribute setter (inside `build` below), which nothing rescues and
    # becomes a 500. Check the two duration enum params first and show the same
    # error the API v2 create endpoint returns.
    if (duration_error = invalid_duration_param_error)
      return redirect_to new_product_path, alert: duration_error, inertia: { errors: { "link.base" => duration_error } }
    end

    begin
      # Building the product and setting the price range both assign price_cents,
      # which raises Link::LinkInvalid when the price exceeds the maximum allowed.
      # Keep these inside the rescue below so an oversized price shows the user an
      # error message instead of a 500.
      @product = current_seller.links.build(link_params)
      @product.price_range = params[:link][:price_range]
    rescue Link::LinkInvalid => e
      return redirect_to new_product_path, alert: e.message, inertia: { errors: { "link.base" => e.message } }
    end

    @product.save_custom_summary(params[:link][:custom_summary]) if params[:link][:custom_summary].present?
    @product.draft = true
    @product.purchase_disabled_at = Time.current
    @product.require_shipping = true if @product.is_physical
    @product.display_product_reviews = true
    @product.is_tiered_membership = @product.is_recurring_billing
    @product.should_show_all_posts = @product.is_tiered_membership
    @product.set_template_properties_if_needed
    @product.taxonomy = Taxonomy.find_by(slug: "other")
    @product.is_bundle = @product.native_type == Link::NATIVE_TYPE_BUNDLE
    @product.json_data[:custom_button_text_option] = "donate_prompt" if @product.native_type == Link::NATIVE_TYPE_COFFEE

    # Only run AI generation for sellers who pass the same policy that gates the
    # dedicated generation endpoints (eligibility + team role). The prompt param is
    # client-supplied, so an ineligible seller could otherwise trigger AI service
    # work through ordinary product creation. When the policy fails we still create
    # the product normally — we just skip the AI step.
    ai_generated = params[:link][:ai_prompt].present? && policy(current_seller).generate_product_details_with_ai?

    begin
      @product.save!

      if ai_generated
        generate_product_details_using_ai
      end
    rescue ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid, Link::LinkInvalid
      # `errors.to_hash` maps attribute => [messages]; take the first attribute's
      # messages joined into a sentence. (Calling `.first` on the hash itself would
      # return a [key, value] pair, putting an Array into flash[:alert].)
      return redirect_to new_product_path, alert: @product.errors.to_hash.transform_values(&:to_sentence).values.first, inertia: inertia_errors(@product)
    end

    create_user_event("add_product")
    create_mobile_app_user_event("add_product_mobile_app")
    if ai_generated
      redirect_to edit_link_path(@product, ai_generated: true), status: :see_other
    else
      redirect_to edit_link_path(@product), status: :see_other
    end
  end

  def show
    if @product.native_type == Link::NATIVE_TYPE_COFFEE
      # /coffee renders the product's custom landing page when it has one, so carry the two
      # flags that opt out of it: ?wanted=true (the custom page's buy button) and
      # ?native=true (the standard-page escape). ?clear_cart=true goes along because the coffee
      # page passes it on to checkout, and so do the affiliate params: a browser that blocks
      # cookies has nothing else to credit the affiliate with.
      # _url carrying PROTOCOL for the same reason as AffiliateRequestsController#create: a bare
      # path comes back http:// behind the custom-domain edge, whose http->https 301 drops these
      # flags with the rest of the query string.
      return redirect_to custom_domain_coffee_url(**params.permit(:wanted, :native, :clear_cart, :affiliate_id, :a, :affiliate_clicked_at).to_h.symbolize_keys,
                                                 host: request.host_with_port, protocol: PROTOCOL)
    end
    # Force a preload of all association data used in rendering
    preload_product
    set_favicon_meta_tags(@product.user)

    if params[:wanted] == "true"
      params[:option] ||= params[:variant] && @product.options.find { |o| o[:name] == params[:variant] }&.[](:id)
      BasePrice::Recurrence::ALLOWED_RECURRENCES.each do |r|
        params[:recurrence] ||= r if params[r] == "true"
      end
      params[:price] = price_cents_from_units(params[:price]) if params[:price].present?
      cart_item = @product.cart_item(params)

      unless (@product.customizable_price || cart_item[:option]&.[](:is_pwyw)) &&
             (params[:price].blank? || params[:price] < cart_item[:price])
        # A signed-in member who already holds this subscription (active or lapsed) is offered
        # "Start a new subscription" vs "Resume subscription" by SubscriptionChoiceModal on the
        # product page. A ?wanted=true link (the custom HTML page's buy button, or a seller's own
        # link) would skip that page, so send the member to it with the choice opened instead.
        return redirect_to_subscription_choice if offers_subscription_choice_on_wanted?

        discount_result = BestOfferCodeService.new(
          product: @product,
          url_code: params[:offer_code] || params[:code],
          quantity: (params[:quantity] || 1).to_i,
          buyer: logged_in_user,
          comparison_price_cents: cart_item[:price]
        ).result
        code = discount_result&.dig(:code) if discount_result&.dig(:valid)
        redirect_params = params.permit!.except(:code, :offer_code)
        return redirect_to checkout_url(**redirect_params, host: DOMAIN, product: @product.unique_permalink,
                                                           rent: cart_item[:rental], recurrence: cart_item[:recurrence],
                                                           price: cart_item[:price],
                                                           code: code,
                                                           affiliate_id: params[:affiliate_id] || params[:a],
                                                           referrer: params[:referrer] || request.referrer),
                           allow_other_host: true
      end
    end

    @card_data_handling_mode = CardDataHandlingMode.get_card_data_handling_mode(@product.user)
    @paypal_merchant_currency = @product.user.native_paypal_payment_enabled? ?
                                  @product.user.merchant_account_currency(PaypalChargeProcessor.charge_processor_id) :
                                  ChargeProcessor::DEFAULT_CURRENCY_CODE
    @pay_with_card_enabled = @product.user.pay_with_card_enabled?
    presenter = ProductPresenter.new(pundit_user:, product: @product, request:)
    presenter_props = {
      recommended_by: params[:recommended_by],
      discount_code: params[:offer_code] || params[:code],
      quantity: (params[:quantity] || 1).to_i,
      layout: params[:layout],
      seller_custom_domain_url:,
      # Review reminder emails link logged-out bundle buyers here with their purchase's
      # external id and email digest, so the page can recognize the purchase and show
      # the review form without a signed-in session.
      purchase_id: params[:purchase_id],
      purchase_email_digest: params[:purchase_email_digest],
    }
    @body_class = "iframe" if params[:overlay] || params[:embed]

    if ["search", "discover"].include?(params[:recommended_by])
      # The clicked product's own category, not the browsed one: Discover click-throughs land here
      # without the taxonomy params the results page had, so this is the only side that can attribute
      # a click to a category at all.
      create_discover_search!(
        clicked_resource: @product,
        taxonomy_id: @product.taxonomy_id,
        query: params[:query],
        autocomplete: params[:autocomplete] == "true"
      )
    end

    respond_to do |format|
      format.html do
        set_product_page_crawl_fallback
        case params[:layout]
        when Product::Layout::PROFILE
          render inertia: "Products/Profile/Show", props: presenter.profile_product_props(**presenter_props)
        when Product::Layout::DISCOVER
          if request.headers["X-Inertia-Partial-Data"] == "autocomplete_results"
            return render inertia: "Products/Discover/Show", props: {
              autocomplete_results: Discover::AutocompletePresenter.new(
                query: params[:query],
                user: logged_in_user,
                browser_guid: cookies[:_gumroad_guid]
              ).props
            }
          end
          discover_props = { taxonomy_path: @product.taxonomy&.ancestry_path&.join("/"), taxonomies_for_nav: }
          render inertia: "Products/Discover/Show", props: presenter.discover_product_props(discover_props:, **presenter_props)
        else
          if params[:embed] || params[:overlay]
            render inertia: "Products/Iframe/Show", props: presenter.iframe_product_props(**presenter_props)
          elsif @product.user.product_page_storefront_enabled? && pundit_user&.seller != @product.user
            # Storefront-wrapped product page (gumroad-private#2196): profile header above the
            # product, catalog below (injected in ProductPresenter#product_page_props). Same
            # component the `layout=profile` branch above renders. The seller's own view keeps
            # the standalone page — the presenter suppresses the catalog for owners anyway.
            render inertia: "Products/Profile/Show", props: presenter.profile_product_props(**presenter_props)
          else
            render inertia: "Products/Show", props: presenter.product_page_props(**presenter_props)
          end
        end
      end
      format.json do
        # display_price depends on the visitor's IP and ?currency=, so no cache may share it.
        response.cache_control.replace(private: true, no_store: true)
        render json: ProductPresenter::PublicApiProps.new(
          product: @product, seller_custom_domain_url:, ip: request.remote_ip, preferred_currency: buyer_currency_preference(request)
        ).props
      end
      format.any { e404 }
    end
  end

  def cart_items_count
    cart = Cart.fetch_by(user: logged_in_user, browser_guid: cookies[:_gumroad_guid])
    cart_items_count = cart&.cart_products&.alive&.count || 0
    # A storefront host fetches the count with the page's own request, which carries the cart cookie;
    # only a custom domain, which cannot read that cookie, still needs the frame.
    respond_to do |format|
      format.json { render json: { cart_items_count: } }
      format.any { render inertia: "Products/CartItemsCount", props: { cart_items_count: } }
    end
  end

  def landing_iframe_content
    return head :not_found unless custom_html_visible?

    apply_custom_html_response_headers
    # The visitor's country and discount code can both change the price.
    response.cache_control.replace(private: true, no_store: true)
    interpolated = Pages::Interpolator.interpolate(
      @product.custom_html,
      product: @product,
      offer_code: custom_html_offer_code,
      visitor_ip: request.remote_ip
    )
    render html: custom_html_document(interpolated).html_safe, layout: false
  end

  def landing_version
    return render_landing_version(visible: false, page: nil) unless can_preview_product_custom_html?(@product)
    page = @product&.page
    render_landing_version(visible: custom_html_visible? && page&.custom_html.present?, page:)
  end

  def search
    format_search_params!
    search_params = params
    in_section = search_params[:user_id].present?
    if in_section
      user = User.find_by_external_id(search_params[:user_id])
      section = user && user.seller_profile_products_sections.find_by_external_id(search_params[:section_id])
      # The profile page can show a virtual "default products section" (all of the creator's
      # live products) when the creator has products but hasn't saved any profile sections yet.
      # That section has no database row, so when the frontend fetches more results for it,
      # accept its well-known id and search across all the creator's profile products (leaving
      # `section` nil below does exactly that). Guarded on the creator having no saved product
      # sections — mirroring ProductPresenter's storefront catalog on product pages — so this id
      # can't be used to bypass a customized profile layout.
      searching_default_products_section =
        user.present? &&
        search_params[:section_id] == ProfileSectionsPresenter::DEFAULT_PRODUCTS_SECTION_ID &&
        user.seller_profile_products_sections.on_profile.none?
      return render json: { total: 0, filetypes_data: [], tags_data: [], taxonomy_attributes_data: [], products: [] } if user.nil? || (section.nil? && !searching_default_products_section && search_params[:ids].blank?)
      search_params[:section] = section if section
      search_params[:is_alive_on_profile] = true
      search_params[:user_id] = user.id
      search_params[:sort] = section&.default_product_sort if search_params[:sort].nil?
      search_params[:sort] = ProductSortKey::PAGE_LAYOUT if search_params[:sort] == "default" || search_params[:sort].nil?
      search_params[:ids]&.map! { ObfuscateIds.decrypt(_1) }
      if search_params[:exclude_ids].present?
        # Always overwrite (or drop) the key: leaving a crafted nested structure in place would
        # reach ES as a `terms` clause and 400 (→ public 500).
        exclude_ids = Array(search_params[:exclude_ids]).filter_map { _1.is_a?(String) ? ObfuscateIds.decrypt(_1) : nil }
        if exclude_ids.any?
          search_params[:exclude_ids] = exclude_ids
        else
          search_params.delete(:exclude_ids)
        end
      end
    else
      search_params[:sort] = ProductSortKey::FEATURED if search_params[:sort] == "default"
      search_params[:include_rated_as_adult] = logged_in_user&.show_nsfw_products?
      search_params[:curated_product_ids] = params[:curated_product_ids]&.map { ObfuscateIds.decrypt(_1) }
    end

    if search_params[:taxonomy].present?
      search_params[:taxonomy_id] = Taxonomy.find_by_path(params[:taxonomy].split("/"))&.id
      search_params[:include_taxonomy_descendants] = true
    end

    if in_section
      recommended_by = search_params[:recommended_by]
    else
      recommended_by = RecommendationType::GUMROAD_SEARCH_RECOMMENDATION
      create_discover_search!(query: search_params[:query], taxonomy_id: search_params[:taxonomy_id])
    end

    results = search_products(search_params)
    results[:products] = results[:products].includes(ProductPresenter::ASSOCIATIONS_FOR_CARD).map do |product|
      ProductPresenter.card_for_web(
        product:,
        request:,
        recommended_by:,
        target: in_section ? Product::Layout::PROFILE : Product::Layout::DISCOVER,
        show_seller: !in_section,
        query: (search_params[:query] unless in_section),
        offer_code: (search_params[:offer_code] unless in_section)
      )
    end
    render json: results
  end

  def check_if_needs_redirect
    # If the request is for the product's custom domain, don't redirect
    return if product_by_custom_domain.present?

    # Else, redirect to the creator's subdomain, if it exists.
    # E.g., we want to redirect gumroad.com/l/id to username.gumroad.com/l/id
    creator_subdomain_with_protocol = @product.user.subdomain_with_protocol
    target_host = !@is_user_custom_domain && creator_subdomain_with_protocol.present? ? creator_subdomain_with_protocol : request.host
    target_permalink = @product.general_permalink

    searched_id = params[:id] || params[:link_id]

    if target_host != request.host || target_permalink != searched_id
      target_product_url = if params[:code].present?
        short_link_offer_code_url(target_permalink, code: params[:code], host: target_host, format: params[:format])
      else
        short_link_url(target_permalink, host: target_host, format: params[:format])
      end

      # Attaching raw query string to the redirect URL to preserve the original encoding in the request.
      # For example, we use '%20' instead of '+' in query string when the variant name contains space.
      # If we use request.query_parameters while redirecting, it would convert '%20' to '+' which would break
      # variant auto selection.
      query_string = "?#{request.query_string}" if request.query_string.present?

      redirect_to "#{target_product_url}#{query_string}", status: :moved_permanently, allow_other_host: true
    end
  end

  def set_x_robots_tag_header
    set_noindex_header  if params[:code].present?
  end

  def increment_views
    source_url = request.referrer if request.get?
    analytics_view_payload = @product.analytics_view_token_payload(params[:analytics_token], source_url:) if request.get?
    external_analytics_source_url = analytics_view_payload&.fetch("source_url")
    skip = is_bot?
    skip |= logged_in_user.present? && (@product.user_id == current_seller.id || logged_in_user.is_team_member?)
    skip |= impersonating_user&.id
    skip |= request.get? && analytics_view_payload.blank?

    unless skip
      create_product_page_view(
        user_id: logged_in_user&.id,
        referrer: external_analytics_source_url || scalar_referrer_param || request.referrer,
        was_product_recommended: ActiveModel::Type::Boolean.new.cast(params[:was_product_recommended]),
        view_url: external_analytics_source_url || scalar_string_param(:view_url) || request.env["PATH_INFO"],
        id: request.get? ? external_analytics_view_id(analytics_view_payload:) : SecureRandom.uuid
      )
    end

    if request.format.gif?
      expires_now
      send_data TRANSPARENT_1X1_GIF, type: "image/gif", disposition: "inline"
    else
      render json: { success: true }
    end
  end

  def track_user_action
    create_user_event(params[:event_name]) unless logged_in_user == @product.user
    render json: { success: true }
  end

  def edit
    fetch_product_for_edit
    authorize @product

    return redirect_to edit_bundle_product_path(@product.external_id) if @product.is_bundle?

    set_meta_tag(title: @product.name)

    ai_generated = params[:ai_generated] == "true"
    presenter = ProductPresenter.new(product: @product, pundit_user:, ai_generated:)
    render inertia: "Products/Edit", props: presenter.edit_props
  end

  def price_check
    fetch_product_by_unique_permalink
    authorize @product, :edit?
    return head :not_found unless Feature.active?(:price_checker, @product.user)

    begin
      result = PriceCheckerService.call(
        product: @product,
        overrides: sanitized_price_check_overrides,
        force_refresh: params[:refresh].present?,
      )
    rescue PriceCheckerService::TimeoutError
      return render json: { error: "timeout" }, status: :gateway_timeout
    end

    render json: result
  end

  def update
    authorize @product
    # Every memo this save builds (permitted params it edits in place, the save
    # contract, id mappings) is an ivar set after this line; a deadlock replay
    # drops them so the second attempt starts from the request, not from the
    # rolled-back attempt.
    ivars_before_save = instance_variables
    deadlock_retried = false
    begin
      if custom_html_removal_update?
        with_editor_save_lock_wait_bound do
          @product.with_lock do
            @product.update!(custom_html: nil)
          end
        end
        return render json: { success: true }
      end

      # This dashboard endpoint serves the editor's full-form save (which strips
      # custom_html) and the Remove button (custom_html-only, handled above). A
      # request mixing custom_html with other fields isn't a real client flow,
      # and it would fall through to the partial-update path below that clears any
      # collection the request omits (rich content, covers, shipping). Reject it;
      # the API v2 endpoint owns multi-field custom_html writes, guarding each
      # field independently.
      if custom_html_update?
        return render json: { error_message: "Use the API to publish custom_html; the dashboard only supports removing it." }, status: :unprocessable_entity
      end

      ActiveRecord::Base.transaction do
        # Serialize concurrent saves. lock! takes FOR UPDATE and reloads
        # (dropping stale association caches) so the freshness check below
        # reads committed state. Without it, two saves echoing the same
        # timestamps both pass and the last writer silently wins.
        # Seller row first, as every other permalink claim takes it, so a save that locks nothing earlier cannot
        # hold the seller row while waiting on this product row.
        with_editor_save_lock_wait_bound { @product.lock_for_permalink_claim!(product_permitted_params[:custom_permalink]) }

        # An old editor also sends null when the seller switches installments off.
        # Without an intent marker, refuse the whole save rather than silently
        # keeping an existing plan or clearing one added by another tab.
        if params.key?(:installment_plan) && params[:installment_plan].nil? && !installment_plan_clear_requested? && @product.installment_plan.present?
          log_editor_save_conflict("unmarked_installment_plan_clear_conflict")
          return render json: {
            error_message: "This page is out of date. Your changes weren't saved. Copy your edits before refreshing. Refreshing will erase them.",
            error_code: "unmarked_installment_plan_clear_conflict",
          }, status: :conflict
        end

        if (conflict_field = unverified_price_or_refund_write)
          log_editor_save_conflict("unverified_#{conflict_field}_write")
          return render json: {
            error_message: "This page is out of date, so your #{conflict_field == :price ? "price" : "refund policy"} change wasn't saved. Your other edits were not applied either. Reloading discards the edits on this page, so copy anything you want to keep first, then reload and make the change again.",
            error_code: "stale_price_or_refund_baseline",
          }, status: :conflict
        end

        # Capture the deletion-guard diagnostics (alive counts, persisted
        # shared-content flag) NOW, after the lock/reload but before
        # assign_attributes and the save steps below mutate the product — they
        # describe the committed pre-save state.
        deletion_guard_diagnostics

        # A save response has one global submitted-id => stored-id mapping for
        # content pages. The same submitted id cannot safely address two rows:
        # the editor would remap both references to one row and create another
        # duplicate on its next save. Old tabs can produce this while a page is
        # still present at its source and destination. Refuse it before any
        # cleanup, deletion, or product mutation and ask the seller to reload.
        ensure_rich_content_ids_are_unambiguous!

        # A later page move/copy needs provenance from the committed state,
        # even if this same transaction repairs or deletes its source first.
        legacy_dead_file_embed_ids_by_rich_content_id

        # Build the save contract now, before any write. Creating a content
        # page mutates the product fingerprint; only a post-lock, pre-write
        # contract answers "was the client editing the committed start state?"
        product_save_contract

        # Reject a DESTRUCTIVE save from a stale (or absent) snapshot before
        # any write. Silently skipping the deletion tells the seller "Changes
        # saved", clears pending removals, and leaves the versions in the DB.
        # Only destructive saves are refused — a stale typo-fix is recoverable;
        # a stale delete is not. Rejecting every stale save is what killed #6245.
        ensure_contract_deletions_are_fresh!

        # Only an actual edit can conflict after we restore untouched pages from the locked product.
        kept_pages = Product::StaleContentWriteGuard.keep_newer_unedited_pages!(
          product: @product,
          page_groups: permitted_page_groups,
          files: product_permitted_params[:files],
          diagnostics: deletion_guard_diagnostics
        )
        @kept_stale_page_ids = kept_pages.map(&:external_id).to_set
        ensure_implicit_blank_pages_are_empty!
        Product::StaleContentWriteGuard.ensure_fresh!(
          product: @product,
          pages_params: snapshot_pages_params.reject { @kept_stale_page_ids.include?(_1[:id]) },
          variants_params: snapshot_variants_params,
          diagnostics: deletion_guard_diagnostics
        )

        omit_unspecified_product_scalars!

        # Read while the product is still on the SKU path: this save is about to leave it (the
        # `skus_enabled = false` below). The per-option caps travel back in the payload, because
        # the editor now serves them from the SKU row, but the sold counter has no field there
        # and would otherwise start at zero on the Variant rows that count sales from here on.
        # See Product::SkuCapCarryOver.
        sku_caps_by_variant_id = Product::SkuCapCarryOver.pairs_by_variant_id(@product)
        uncapped_sku_backed_variant_ids = if sku_caps_by_variant_id.empty?
          []
        else
          BaseVariant.where(id: sku_caps_by_variant_id.keys, max_purchase_count: nil).pluck(:id)
        end

        rental_price_cents_before_save = @product.rental_price_cents if @product.buy_and_rent?

        @product.assign_attributes(product_permitted_params.except(
          :products,
          :description,
          :cancellation_discount,
          :custom_button_text_option,
          :custom_summary,
          :custom_attributes,
          :taxonomy_attribute_values,
          :file_attributes,
          :covers,
          :refund_policy,
          :product_refund_policy_enabled,
          :seller_refund_policy_enabled,
          :integrations,
          :variants,
          :tags,
          :section_ids,
          :availabilities,
          :weekly_availability_rules,
          :closed_weekly_dates,
          :custom_domain,
          :rich_content,
          :files,
          :public_files,
          :shipping_destinations,
          :shipping_excluded_country_codes,
          :call_limitation_info,
          :installment_plan,
          :community_chat_enabled,
          :default_offer_code_id,
          :confirmed_removed_variant_ids,
          :confirmed_removed_rich_content_ids,
          :preserved_rich_content_ids,
          :rich_content_provenance_version
        ))
        # Prices are stored per currency and the editor has no rental price field, so carry the
        # current rental price into the new currency, as API v2 does. A rent-only product's
        # rental price is the submitted price_cents.
        if @product.price_currency_type_changed? && rental_price_cents_before_save.present?
          # The seller can't edit the rental price here, so name it instead of failing on a price they can't see.
          if (violation = @product.price_range_violation(rental_price_cents_before_save))
            @product.errors.add(:base, rental_price_currency_error(rental_price_cents_before_save, violation))
            raise Link::LinkInvalid
          end
          @product.rental_price_cents = rental_price_cents_before_save
        end
        if product_permitted_params.key?(:description)
          @product.description = SaveContentUpsellsService.new(seller: @product.user, content: product_permitted_params[:description], old_content: @product.description_was).from_html
        end
        @product.skus_enabled = false
        @product.save_custom_button_text_option(product_permitted_params[:custom_button_text_option]) unless product_permitted_params[:custom_button_text_option].nil?
        @product.save_custom_summary(product_permitted_params[:custom_summary]) unless product_permitted_params[:custom_summary].nil?
        @product.save_custom_attributes((product_permitted_params[:custom_attributes] || []).filter { _1[:name].present? || _1[:description].present? })
        # A taxonomy switch invalidates the prior taxonomy's attribute values even when the
        # request is category-only and omits taxonomy_attribute_values entirely (e.g. older
        # clients, the API). Re-run the save so values are normalized against the new taxonomy.
        # `taxonomy_id_changed?` alone would miss this: the save_custom_* calls above already
        # persisted the assigned taxonomy_id, so dirty tracking has cleared by the time we get
        # here — saved_change_to_taxonomy_id? reads the change from that just-committed save.
        if !product_permitted_params[:taxonomy_attribute_values].nil? || @product.taxonomy_id_changed? || @product.saved_change_to_taxonomy_id?
          @product.save_taxonomy_attribute_values(product_permitted_params[:taxonomy_attribute_values])
        end
        @product.save_tags!(product_permitted_params[:tags] || [])
        @product.reorder_previews((product_permitted_params[:covers] || []).map.with_index.to_h)
        if !current_seller.account_level_refund_policy_enabled?
          # A save that omits the flag means "not this session's to write", and the
          # flags writer turns any non-true value into off — so assigning it
          # unconditionally let a payload without the key clear a live policy.
          @product.product_refund_policy_enabled = product_permitted_params[:product_refund_policy_enabled] if product_permitted_params.key?(:product_refund_policy_enabled)
          # Read the flag off the record, not the params: terms submitted beside an
          # omitted (unchanged) flag still belong to a policy that is on.
          if product_permitted_params[:refund_policy].present? && @product.product_refund_policy_enabled?
            @product.find_or_initialize_product_refund_policy.update!(product_permitted_params[:refund_policy])
          elsif refund_policy_terms_changed_while_off?
            # Terms of a policy that stays off are never written, so refuse the save
            # instead of answering "Changes saved!" for a write that kept nothing.
            @product.errors.add(:base, "Your changes weren't saved. To change the refund policy, turn on \"Specify a refund policy for this product\".")
            raise Link::LinkInvalid
          end
        end
        @product.show_in_sections!(product_permitted_params[:section_ids] || [])
        @product.save_shipping_destinations!(product_permitted_params[:shipping_destinations] || []) if @product.is_physical
        if @product.is_physical && product_permitted_params.key?(:shipping_excluded_country_codes)
          @product.save_shipping_exclusions!(product_permitted_params[:shipping_excluded_country_codes])
        end

        if params.key?(:cancellation_discount) && Feature.active?(:cancellation_discounts, @product.user)
          begin
            Product::SaveCancellationDiscountService.new(@product, product_permitted_params[:cancellation_discount]).perform
          rescue ActiveRecord::RecordInvalid => e
            # A `return` here would COMMIT the writes already made in this transaction
            # (Rails 7+ non-local return), leaving a half-applied save behind the error.
            # Roll back, then render once the transaction has unwound.
            @cancellation_discount_error = e.record.errors.full_messages.first
            raise ActiveRecord::Rollback
          end
        end

        if @product.native_type === Link::NATIVE_TYPE_COFFEE
          # Drop suggested amounts whose price was cleared (nil price_difference_cents):
          # an empty amount input reaches the backend as nil, coerces to 0, and would fail
          # the coffee variant's "greater than 0" validation. Ignore them entirely.
          coffee_variants = product_permitted_params[:variants]&.reject { _1[:price_difference_cents].nil? } || []
          product_permitted_params[:variants] = coffee_variants
          @product.suggested_price_cents = coffee_variants.filter_map { _1[:price_difference_cents] }.max
        end

        product_pages = product_permitted_params[:rich_content] || []
        variant_pages = (product_permitted_params[:variants] || []).flat_map { _1[:rich_content] || [] }
        submitted_pages = [*product_pages, *variant_pages]
        # The editor submits a page as a whole document, but a page stores only the document's nodes.
        submitted_pages.each { _1[:description] = _1.dig(:description, :content) }
        rich_contents_to_keep = []
        file_id_mappings = SaveFilesService.perform(
          @product, product_permitted_params, submitted_pages.flat_map { _1[:description] },
          contract: product_save_contract,
          preserved_file_ids: kept_pages.flat_map(&:embedded_product_file_ids_in_order).to_set
        )
        save_id_mappings[:files].merge!(file_id_mappings) if file_id_mappings.present?
        existing_rich_contents = @product.alive_rich_contents.to_a
        product_pages.each.with_index do |product_rich_content, index|
          rich_content = existing_rich_contents.find { |c| c.external_id === product_rich_content[:id] } || @product.alive_rich_contents.build
          product_rich_content[:description] = SaveContentUpsellsService.new(seller: @product.user, content: product_rich_content[:description], old_content: rich_content.description || []).from_rich_content
          rich_content.assign_attributes(title: product_rich_content[:title].presence, description: product_rich_content[:description].presence || [], position: index)
          # An editor tab opened before the setting shipped sends no key; that must not reset the page.
          rich_content.layout = product_rich_content[:layout] if product_rich_content.key?(:layout)
          legacy_source_id = product_rich_content[:source_id].presence || product_rich_content[:id]
          removed_file_embed_ids = rich_content.remove_stale_dead_cross_product_file_embeds(
            legacy_dead_file_ids: legacy_dead_file_embed_ids_by_rich_content_id[legacy_source_id]
          )
          rich_content.save!
          rich_contents_to_keep << rich_content
          save_id_mappings[:removed_file_embeds][rich_content.external_id] = removed_file_embed_ids if removed_file_embed_ids.any?
          # A page submitted under an id the server didn't know was just
          # created with a canonical id — report the mapping so the editor's
          # next save addresses this page instead of re-creating it.
          if product_rich_content[:id].present? && product_rich_content[:id] != rich_content.external_id
            save_id_mappings[:rich_content][product_rich_content[:id]] = rich_content.external_id
            save_id_mappings[:rich_content_by_scope][""][product_rich_content[:id]] = rich_content.external_id
          end
        end
        product_rich_contents_to_delete = (existing_rich_contents - rich_contents_to_keep)
          .reject { preserved_rich_content_ids.include?(_1.external_id) }
        # Product::SaveContract, Rules 1 and 2. `existing - kept` is exactly the
        # omission-inference this contract exists to remove: a payload that
        # doesn't mention a page — including one strong parameters dropped
        # because it was malformed — currently reads as "delete that page".
        # Under the contract the diff stops being deletion authority: pages go
        # only when the client names them, or asks to clear the collection.
        product_rich_contents_to_delete = contract_scoped_rich_content_deletions(
          product_rich_contents_to_delete,
          existing_rich_contents
        )
        Product::RichContentDeletionGuard.ensure_intent!(
          product: @product,
          rich_contents_to_delete: product_rich_contents_to_delete,
          payload_page_ids:,
          confirmed_removed_ids: confirmed_removed_rich_content_ids,
          rewrite_budget: page_rewrite_budget,
          diagnostics: deletion_guard_diagnostics
        )
        product_rich_contents_to_delete.each(&:mark_deleted!)

        Product::SaveIntegrationsService.perform(@product, product_permitted_params[:integrations], contract: product_save_contract)
        update_variants
        save_printed_edition_shipping
        # The caps come back in the payload (the editor serves them from the SKU row now), so
        # this only fires for a page served before that change, which submitted "∞" for a
        # colour that was in fact capped. The sold counts never appear in the payload at all.
        Product::SkuCapCarryOver.restore_cap!(sku_caps_by_variant_id, uncapped_sku_backed_variant_ids)
        Product::SkuCapCarryOver.carry_sold_counts!(sku_caps_by_variant_id)
        # Versions are written after the first save in this action, so a $0-base product gaining its
        # first paid version here had the flag forced on with no paid version yet. Re-apply what the
        # seller submitted; the save below still forces it on when no paid version remains.
        @product.customizable_price = product_permitted_params[:customizable_price] if product_permitted_params.key?(:customizable_price)
        update_removed_file_attributes
        update_custom_domain
        update_availabilities
        update_weekly_availability_rules
        update_closed_weekly_dates
        update_call_limitation_info
        update_installment_plan
        update_default_offer_code

        Product::SavePostPurchaseCustomFieldsService.new(@product).perform

        @product.recompute_is_licensed!
        unless @product.is_licensed
          @product.is_multiseat_license = false
        end
        @product.description = SavePublicFilesService.new(resource: @product, files_params: product_permitted_params[:public_files], content: @product.description, contract: product_save_contract).process
        @product.save!
        toggle_community_chat!(product_permitted_params[:community_chat_enabled])

        # Same lock and commit as the content change: a ready archive must not
        # outlive the content it was built from.
        @product.invalidate_stale_product_files_archives!
      end

      if @cancellation_discount_error
        return render json: { error_message: @cancellation_discount_error }, status: :unprocessable_entity
      end
    rescue Product::StaleContentWriteGuard::StaleContentConflict => e
      # Raised before any mutation: the payload's echoed snapshot timestamps
      # are older than the stored rows, meaning another session saved after
      # this session loaded. Return the conflicting records so the editor can
      # show the seller what changed and offer a reload.
      log_editor_save_conflict("stale_content_conflict", stale_record_ids: e.stale_records.map { { type: _1[:type], id: _1[:id] } })
      return render json: {
        error_message: e.message,
        error_code: "stale_content_conflict",
        stale_records: e.stale_records,
      }, status: :conflict
    rescue Product::SaveContract::AmbiguousRichContentIdConflict => e
      # Raised under the product lock before any mutation. The current response
      # mapping has no scope dimension, so the client must reload rather than
      # guess which stored row a repeated submitted page id should address.
      log_editor_save_conflict("ambiguous_rich_content_id_conflict", @_rich_content_ambiguity_details || {})
      return render json: {
        error_message: e.message,
        error_code: "ambiguous_rich_content_id_conflict",
      }, status: :conflict
    rescue Product::SaveContract::StaleDeletionConflict => e
      # Raised before any mutation, so the rollback leaves removals pending.
      # The editor must NOT clear pending-removal state — the deletion has
      # not happened. Deliberately no fresh editor_revision: adopting one
      # would authorize the same stale snapshot on the next save, landing
      # the deletion and reverting a co-editor's intervening edits. The
      # client discards any token (saveProductError); a retry reloads.
      log_editor_save_conflict("stale_deletion_conflict")
      return render json: {
        error_message: e.message,
        error_code: "stale_deletion_conflict",
      }, status: :conflict
    rescue Product::RichContentDeletionGuard::HiddenVariantContentConflict => e
      # Fail-closed: hidden version-level pages AND real product-level content
      # both exist, so the save must not pick a winner. Return every hidden
      # version page (the guard raises on the first it inspects) for one
      # seller choice, not one dialog per version.
      log_editor_save_conflict("hidden_variant_content_conflict")
      return render json: {
        error_message: e.message,
        error_code: "hidden_variant_content_conflict",
        hidden_variant_pages: all_hidden_variant_pages,
      }, status: :unprocessable_entity
    rescue ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid, Link::LinkInvalid => e
      if @product.errors.details[:custom_fields].present?
        error_message = "You must add titles to all of your inputs"
      else
        error_message = @product.errors.full_messages.first || e.message
      end
      return render json: { error_message: }, status: :unprocessable_entity
    rescue ActiveRecord::LockWaitTimeout, User::ProfileSectionsLockTimeout => e
      # The transaction never committed, so nothing was written: another request
      # held the product's row, or the seller's profile row, past the bound. The
      # catch-all below tells the client to refresh, which is the one thing that
      # cannot work here — the reload queues behind the same lock.
      report_editor_save_lock_contention(e)
      return render_product_save_busy
    rescue Link::PermalinkChangedDuringLock
      # Another save changed this product's permalink while ours waited; nothing was written. No lock was
      # contended, so it is not counted as contention.
      return render_product_save_busy
    rescue ActiveRecord::Deadlocked => e
      # MySQL rolled the whole transaction back, so nothing was written. The save
      # touches many rows (covers, profile sections, pages) that other paths lock
      # in a different order, so per-table ordering cannot rule a deadlock out.
      # Replay once, as the API save does; a second deadlock gets the retryable
      # busy answer instead of the generic "refresh" card.
      unless deadlock_retried || performed?
        deadlock_retried = true
        Rails.logger.info(
          "[product_editor_save_deadlock_replay] product_id=#{@product.id} seller_id=#{@product.user_id} " \
          "request_id=#{request.request_id}"
        )
        reset_editor_save_attempt!(ivars_before_save)
        retry
      end
      return if performed?

      ErrorNotifier.notify(e, product_id: @product.id, seller_id: @product.user_id, deadlock_replayed: true)
      return render_product_save_busy
    rescue => e
      # Catch-all so an unanticipated failure never leaves the editor's save
      # request with no JSON body (gumroad-private#1784) — mirrors `publish`
      # above. Sentry drops the classes listed in config/initializers/sentry.rb,
      # so this line is the only record of the class behind the generic 422.
      Rails.logger.error(
        "[product_editor_save_unhandled] exception_class=#{e.class} message=#{e.message.to_s.truncate(300).inspect} " \
        "product_id=#{@product.id} seller_id=#{@product.user_id} request_id=#{request.request_id}"
      )
      ErrorNotifier.notify(e)
      return render json: { error_message: "Something went wrong while saving your changes. Please refresh the page and try again — if the problem continues, contact support." }, status: :unprocessable_entity
    end
    create_mobile_app_user_event("edit_product_mobile_app")
    report_unapplied_deletions!
    report_unstated_confirmed_removals!

    invalid_currency_offer_codes = @product.product_and_universal_offer_codes.reject do |offer_code|
      offer_code.is_currency_valid?(@product)
    end.map(&:code)
    invalid_amount_offer_codes = @product.product_and_universal_offer_codes.reject { _1.is_amount_valid?(@product) }.map(&:code)

    all_invalid_offer_codes = (invalid_currency_offer_codes + invalid_amount_offer_codes).uniq

    if all_invalid_offer_codes.any?
      # Determine the main issue type for the message
      has_currency_issues = invalid_currency_offer_codes.any?
      has_amount_issues = invalid_amount_offer_codes.any?

      if has_currency_issues && has_amount_issues
        issue_description = "#{"has".pluralize(all_invalid_offer_codes.count)} currency mismatches or would discount this product below #{@product.min_price_formatted}"
      elsif has_currency_issues
        issue_description = "#{"has".pluralize(all_invalid_offer_codes.count)} currency #{"mismatch".pluralize(all_invalid_offer_codes.count)} with this product"
      else
        issue_description = "#{all_invalid_offer_codes.count > 1 ? "discount" : "discounts"} this product below #{@product.min_price_formatted}, but not to #{MoneyFormatter.format(0, @product.price_currency_type.to_sym, no_cents_if_whole: true, symbol: true)}"
      end

      return render json: {
        warning_message: "The following offer #{"code".pluralize(all_invalid_offer_codes.count)} #{issue_description}: #{all_invalid_offer_codes.join(", ")}. Please update #{all_invalid_offer_codes.length > 1 ? "them or they" : "it or it"} will not work at checkout.",
        **save_id_mappings_response
      }
    end

    # The editor needs the canonical ids of records this save created (pages,
    # variants, and files submitted under client-generated ids) so its next save
    # addresses them instead of re-creating them — without this, saving twice
    # without a reload trips the content deletion guard or re-attaches files.
    render json: save_id_mappings_response
  end

  def unpublish
    authorize @product

    @product.unpublish!
    render json: { success: true, **discover_eligibility_response }
  end

  def publish
    authorize @product

    if @product.user.email.blank?
      return render json: { success: false, error_message: "<span>To publish a product, we need you to have an email. <a href=\"#{settings_main_url}\">Set an email</a> to continue.</span>" }
    end

    begin
      @product.publish!
    rescue Link::LinkInvalid, ActiveRecord::RecordInvalid
      return render json: { success: false, error_message: @product.errors.full_messages[0] }
    rescue Errno::ENOENT => e
      ErrorNotifier.notify(e)
      return render json: { success: false, error_message: "There was a temporary issue processing your product images. Please try again." }
    rescue => e
      ErrorNotifier.notify(e)
      return render json: { success: false, error_message: "Something broke. We're looking into what happened. Sorry about this!" }
    end

    # The editor reads the recorded date back from this response, so a seller sees it as soon as
    # the publish that set it lands instead of after a reload.
    render json: {
      success: true,
      first_published_at: @product.first_published_at&.iso8601,
      **discover_eligibility_response,
    }
  end

  def destroy
    authorize @product

    @product.delete!
    render json: { success: true }
  end

  # Its own action because the editor save carries only the files embedded in the version
  # being edited, so a bulk flip riding on it would cover a subset of the product.
  def disable_downloads_for_all_files
    authorize @product

    result = Product::DisableDownloadsForAllFiles.new(@product).perform

    render json: {
      success: true,
      disabled_count: result.disabled_count,
      # The editor flips these in its own file state so a later save cannot send the
      # old stream_only: false back and silently re-enable downloads.
      disabled_file_ids: result.disabled_file_ids,
      already_disabled_count: result.already_disabled_count,
      ineligible_count: result.ineligible_count,
    }
  end

  def stamp_all_pdfs
    authorize @product

    result = Product::StampAllPdfs.new(@product).perform

    render json: {
      success: true,
      stamped_count: result.stamped_count,
      stamped_file_ids: result.stamped_file_ids,
      already_stamped_count: result.already_stamped_count,
      already_stamped_file_ids: result.already_stamped_file_ids,
      unstampable_count: result.unstampable_count,
    }
  end

  def update_sections
    authorize @product
    ActiveRecord::Base.transaction do
      @product.sections = Array(params[:sections]).map! { ObfuscateIds.decrypt(_1) }
      @product.main_section_index = params[:main_section_index].to_i
      @product.save!
      @product.seller_profile_sections.where.not(id: @product.sections).destroy_all
    end
  end

  def release_preorder
    authorize @product

    preorder_link = @product.preorder_link
    preorder_link.is_being_manually_released_by_the_seller = true
    released_successfully = preorder_link.release!
    if released_successfully
      render json: { success: true }
    elsif (message = preorder_link.errors[:deliverable].first)
      render json: { success: false, error_message: message }
    else
      render json: { success: false,
                     error_message: !@product.has_content? ? "Sorry, your pre-order was not released due to no file or redirect URL being specified. Please do that and try again!" : "Your pre-order was released successfully." }
    end
  end

  def send_sample_price_change_email
    fetch_product_by_unique_permalink
    authorize @product, :update?

    tier = @product.tiers.find_by_external_id(params.require(:tier_id))
    return e404_json unless tier.present?

    new_price = price_cents_from_units(params.require(:amount))
    return render json: { success: false, error: "Invalid amount" }, status: :unprocessable_entity if new_price.nil?

    # The date picker sends one, but a hand-made request can send `effective_date=garbage` or a
    # nested `effective_date[x]=1`, which `Date.parse` answers with an `ArgumentError` or a
    # `TypeError` and a 500 for a seller who is only previewing an email to themselves.
    effective_date = if params[:effective_date].present?
      DateParamParsing.parse(params[:effective_date])
    else
      tier.subscription_price_change_effective_date
    end
    invalid_date = params[:effective_date].present? && effective_date.nil?
    return render json: { success: false, error: "Invalid effective date" }, status: :unprocessable_entity if invalid_date

    CustomerLowPriorityMailer.sample_subscription_price_change_notification(
      user: logged_in_user,
      tier:,
      effective_date:,
      recurrence: params.require(:recurrence),
      new_price:,
      custom_message: strip_tags(params[:custom_message]).present? ? params[:custom_message] : nil,
    ).deliver_later

    render json: { success: true }
  end

  private
    # subscription_duration and free_trial_duration_unit are Rails enums: their
    # setters raise ArgumentError for a value outside the mapping, and nothing
    # rescues that while building the Link in #create, so a crafted request 500s.
    # Return the same message the API v2 create endpoint does instead.
    def invalid_duration_param_error
      link = params[:link]
      return unless link.respond_to?(:key?)

      {
        subscription_duration: [Link.subscription_durations, "subscription duration"],
        free_trial_duration_unit: [Link.free_trial_duration_units, "free trial duration unit"],
      }.each do |attribute, (valid_keys, label)|
        next unless link.key?(attribute)

        value = link[attribute]
        # Blank clears the enum column (the setter accepts it), and an enum's
        # own key or integer value is valid too.
        next if value.blank? || valid_keys.key?(value.to_s) || valid_keys.has_value?(value)

        return "Invalid #{label} '#{value}'. Valid values: #{valid_keys.keys.join(', ')}."
      end

      nil
    end

    # Publishing flips `Link#alive?`, which is one of the Discover gates, so the page-load snapshot
    # the Share tab renders goes stale the moment a publish lands: a just-published listing kept
    # saying "This product is deleted" until a reload. Send the gates the publish changed.
    def discover_eligibility_response
      {
        is_listed_on_discover: @product.recommendable?,
        discover_reasons: @product.recommendable_reasons,
      }
    end

    def external_analytics_view_id(analytics_view_payload:)
      Digest::SHA256.hexdigest([@product.id, analytics_view_payload.fetch("event_id")].join("\0"))
    end

    def price_cents_from_units(value)
      value = value.to_s
      return if value.length > PRICE_INPUT_MAX_LENGTH || !value.match?(PRICE_INPUT_PATTERN)

      decimal_value = BigDecimal(value)
      return if decimal_value.negative?

      scaling_factor = @product.single_unit_currency? ? 1 : 100
      price_cents = (decimal_value * scaling_factor).round
      price_cents if price_cents.in?(0..BasePrice::Shared::MAX_PRICE_CENTS)
    end

    NAME_OVERRIDE_MAX = 250
    DESCRIPTION_OVERRIDE_MAX = 5_000

    def sanitized_price_check_overrides
      raw = params.permit(overrides: [:name, :description, :taxonomy_id, :native_type, :currency_code])[:overrides]
      return {} unless raw.is_a?(ActionController::Parameters) || raw.is_a?(Hash)
      overrides = {}

      if raw.key?(:name) || raw.key?("name")
        candidate = raw[:name].to_s.strip
        overrides[:name] = candidate if candidate.length <= NAME_OVERRIDE_MAX
      end
      if raw.key?(:description) || raw.key?("description")
        candidate = raw[:description].to_s
        overrides[:description] = candidate if candidate.length <= DESCRIPTION_OVERRIDE_MAX
      end
      if raw.key?(:taxonomy_id) || raw.key?("taxonomy_id")
        candidate = raw[:taxonomy_id]
        if candidate.nil? || candidate.to_s.empty?
          overrides[:taxonomy_id] = nil
        else
          taxonomy_id = candidate.to_i
          overrides[:taxonomy_id] = taxonomy_id if taxonomy_id > 0 && Taxonomy.exists?(id: taxonomy_id)
        end
      end
      if raw.key?(:native_type) || raw.key?("native_type")
        candidate = raw[:native_type].to_s
        overrides[:native_type] = candidate if Link::NATIVE_TYPES.include?(candidate)
      end
      if raw.key?(:currency_code) || raw.key?("currency_code")
        candidate = raw[:currency_code].to_s.downcase
        overrides[:currency_code] = candidate if CURRENCY_CHOICES.key?(candidate)
      end
      overrides
    end

    def fetch_product_for_show
      fetch_product_by_custom_domain || fetch_product_by_general_permalink
    end

    def fetch_product_by_custom_domain
      @product = product_by_custom_domain
    end

    def product_by_custom_domain
      @_product_by_custom_domain ||= begin
        product = CustomDomain.find_by_host(request.host)&.product
        general_permalink = product&.general_permalink
        if general_permalink.blank?
          nil
        else
          Link.fetch_leniently(general_permalink, user: product.user)
        end
      end
    end

    # Do not use for actions that respond to non-subdomain URLs.
    # Custom permalinks aren't globally unique — this is only unique when the
    # owner is identified by the URL's subdomain. With no subdomain it fetches
    # the oldest product with that unique or custom permalink (legacy URLs).
    def fetch_product_by_general_permalink
      custom_or_unique_permalink = params[:id] || params[:link_id]
      e404 if custom_or_unique_permalink.blank?

      @product = Link.fetch_leniently(custom_or_unique_permalink, user: user_by_domain(request.host)) || e404
    end

    def preload_product
      @product = Link.includes(
        :variant_categories_alive,
        :alive_prices,
        { display_asset_previews: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } } },
        :alive_third_party_analytics
      ).find(@product.id)
    end

    def product_permitted_params
      @_product_permitted_params ||= begin
        normalize_page_descriptions!(params[:rich_content])
        snapshot_variants_params.each { |variant| normalize_page_descriptions!(variant[:rich_content]) }
        permitted = params.permit(policy(@product).product_permitted_attributes)
        permitted.delete(:custom_html) unless Feature.active?(:custom_html_pages, @product.user)
        # Dropped, not refused: an editor opened before the flag went off must still save the rest.
        permitted.delete(:product_layout) unless @product.layouts_enabled?
        sanitize_product_param_shapes!(permitted)
      end
    end

    # Keys whose permitted value must be a list of objects. A form post sends
    # `file_attributes[0][name]=...` as a numeric-keyed hash, which strong
    # parameters keep as ActionController::Parameters; every caller of these
    # keys then called Array methods on it (Sentry GUMROAD-2GS: `.map` on
    # Parameters in #update_removed_file_attributes). Fold a numeric-keyed
    # mapping into a list. A single object cannot replace a whole collection.
    PRODUCT_OBJECT_LIST_KEYS = %i[
      file_attributes custom_attributes public_files files variants rich_content
      availabilities weekly_availability_rules shipping_destinations
    ].freeze
    # Keys whose permitted value must be one object, never a list.
    PRODUCT_OBJECT_KEYS = %i[refund_policy installment_plan call_limitation_info].freeze

    def sanitize_product_param_shapes!(permitted)
      PRODUCT_OBJECT_LIST_KEYS.each do |key|
        next unless params.key?(key)
        submitted = key == :variants ? snapshot_variants_params : fold_object_list_param(params[key])
        entries = checked_object_list(key, submitted, permitted[key])
        permitted[key] = entries if permitted.key?(key)
      end
      sanitize_variant_shapes!(permitted[:variants]) if permitted[:variants].is_a?(Array)
      validate_public_file_shapes!
      PRODUCT_OBJECT_KEYS.each do |key|
        next unless permitted.key?(key)
        value = permitted[key]
        next if object_param?(value)
        raise Link::LinkInvalid, "#{key.to_s.humanize} must be sent as an object."
      end
      unless params[:installment_plan].nil?
        count = permitted.dig(:installment_plan, :number_of_installments)
        raise Link::LinkInvalid, "Enter the number of installments." unless whole_number_param?(count)
      end
      validate_integration_shapes!(permitted)
      sanitize_cancellation_discount_shape!(permitted) if params.key?(:cancellation_discount) && Feature.active?(:cancellation_discounts, @product.user)
      sanitize_provenance_version_shape!(permitted)
      if !params[:taxonomy_attribute_values].nil? && !object_param?(params[:taxonomy_attribute_values])
        raise Link::LinkInvalid, "We couldn't save your category attributes. Copy your edits before refreshing, then try again."
      end
      permitted
    end

    def checked_object_list(key, submitted, value)
      entries = fold_object_list_param(value)
      if submitted.length != entries.length || entries.any?(&:empty?)
        raise Link::LinkInvalid, "#{key.to_s.humanize} must contain valid entries."
      end
      entries
    end

    def fold_object_list_param(value)
      return [] if value.nil? || (value.respond_to?(:key?) && value.empty?)

      entries = if keyed_param_mapping?(value)
        value.keys.sort_by(&:to_i).map { |key| value[key] }
      elsif value.is_a?(Array)
        value
      else
        raise Link::LinkInvalid, "Send a list of objects."
      end
      raise Link::LinkInvalid, "Each list entry must be an object." unless entries.all? { |entry| object_param?(entry) }

      entries
    end

    # A permitted hash whose keys are all numeric strings ("0", "1", ...):
    # the shape a form-encoded list takes after Rack parses it.
    def keyed_param_mapping?(value)
      return false if value.is_a?(Array)
      return false unless value.respond_to?(:key?) && value.present?
      value.keys.all? { |key| key.to_s.match?(/\A-?\d+\z/) }
    end

    # A permitted nested object: hash-like, not a list, not a numeric-keyed mapping.
    def object_param?(value)
      value.respond_to?(:key?) && !value.is_a?(Array) && !keyed_param_mapping?(value)
    end

    # Older editors send stored nodes directly. Strong parameters would drop the array
    # and clear the page, so wrap it in the editor's document shape before permit.
    def normalize_page_descriptions!(pages)
      fold_object_list_param(pages).each do |page|
        next unless page.key?(:description)
        description = page[:description]
        # Keep an implicit blank distinct from an explicit clear, even on a deadlock retry.
        if description == []
          page[:description] = { type: "doc" }
          next
        end
        next if object_param?(description) && description[:type] == "doc" && !description.key?(:content)
        next if description.nil? && decrypt_rich_content_external_id(page[:id]).nil?
        if object_param?(description)
          content = description[:content]
          next if content.is_a?(Array)
          if keyed_param_mapping?(content)
            description[:content] = fold_object_list_param(content)
            next
          end
        end
        if description.is_a?(Array) && description.any? && description.all? { |node| object_param?(node) && node[:type].is_a?(String) }
          page[:description] = { type: "doc", content: description }
          next
        end

        raise Link::LinkInvalid, "Content is invalid. Copy your edits before refreshing, then try again."
      end
    end

    # Check the locked pages after restoring any newer text that the seller never edited.
    def ensure_implicit_blank_pages_are_empty!
      submitted_rich_content_page_references.each do |reference|
        page = reference[:page]
        next if page[:description]&.key?(:content)

        ids = [page[:id], page[:source_id]].compact
        next unless ids.any? { |id| owned_submitted_rich_content_pages_by_external_id[id]&.description.present? }

        raise Link::LinkInvalid, "This save would erase existing text. Copy your edits before refreshing. Then check the page and try again."
      end
    end

    def sanitize_variant_shapes!(variants)
      snapshot_variants_params.each_with_index do |variant, index|
        if variant.key?(:rich_content)
          pages = fold_object_list_param(variant[:rich_content])
          permitted = variants.fetch(index)
          entries = checked_object_list(:rich_content, pages, permitted[:rich_content])
          permitted[:rich_content] = entries if permitted.key?(:rich_content)
        end
        if !variant[:integrations].nil? && !object_param?(variant[:integrations])
          raise Link::LinkInvalid, "Variant integrations must be sent as an object."
        end
        prices = variant[:recurrence_price_values]
        next if prices.nil?
        unless object_param?(prices) && prices.values.all? { |entry| object_param?(entry) }
          raise Link::LinkInvalid, "Recurrence prices must include settings for each billing period."
        end
        prices.each_value do |entry|
          next unless entry[:enabled].to_s == "true"

          validate_tier_price!(entry, :price_cents, :price)
          validate_tier_price!(entry, :suggested_price_cents, :suggested_price)
        end
      end
      variants.each do |variant|
        variant[:recurrence_price_values]&.each_value do |entry|
          next unless entry[:enabled].to_s == "true"

          # The editor prorates a tier across billing periods and displays the nearest cent.
          entry[:price_cents] = entry[:price_cents].round if entry[:price_cents].is_a?(Float)
          # A cleared suggestion can still carry the old formatted price.
          entry.delete(:suggested_price) if entry.key?(:suggested_price_cents)
        end
      end
    end

    def validate_tier_price!(entry, cents, legacy)
      if entry.key?(cents)
        return if cents == :price_cents && entry[cents].is_a?(Float) && entry[cents].between?(0, 2_147_483_647)
        return if entry[cents].nil? && cents == :suggested_price_cents
        return if whole_number_param?(entry[cents])
      else
        amount = entry[legacy]
        return if amount.nil? || (legacy == :suggested_price && amount == "")
        return if amount.to_s.strip.match?(/\A\p{Sc}?[0-9.,]+\z/) && amount.to_s.match?(/[0-9]/)
      end

      raise Link::LinkInvalid, "Enter a valid price for each selected payment option."
    end

    def validate_public_file_shapes!
      fold_object_list_param(params[:public_files]).each do |entry|
        status = entry[:status]
        next if object_param?(status) && status[:type].is_a?(String) && status[:type].present?

        raise Link::LinkInvalid, "Each public file must include a status type."
      end
    end

    # Removing a malformed provider from the submitted list can disconnect it.
    def validate_integration_shapes!(permitted)
      return unless params.key?(:integrations)
      value = permitted[:integrations]
      raise Link::LinkInvalid, "Integrations must be sent as an object." unless object_param?(value)

      providers = params[:integrations]
      # An unknown provider alone would be filtered out and could disconnect every integration.
      has_current_provider = providers.keys.intersect?(Integration::ALL_NAMES)
      providers.each_pair do |name, submitted|
        next if submitted.nil? && has_current_provider
        raise Link::LinkInvalid, "Unknown integration." unless Integration::ALL_NAMES.include?(name)

        provider = value[name]
        unless object_param?(provider) && provider.present?
          raise Link::LinkInvalid, "Each integration must include its settings."
        end
        details = provider[:integration_details]
        if provider.key?(:integration_details) && (!object_param?(details) || (details.empty? && provider.keys.one?))
          raise Link::LinkInvalid, "Integration details must be sent as an object."
        end
      end
    end

    # Active Record casts invalid strings to zero, overwriting the saved value.
    def whole_number_param?(value)
      value.to_s.match?(/\A[0-9]+\z/) && value.to_i <= 2_147_483_647
    end

    def sanitize_cancellation_discount_shape!(permitted)
      # Only an explicit null removes the discount. Strong parameters can drop malformed values.
      return if params[:cancellation_discount].nil?

      value = permitted[:cancellation_discount]
      discount = value[:discount] if object_param?(value)
      raise Link::LinkInvalid, "Cancellation discount must be sent as an object." unless object_param?(discount)

      duration = params[:cancellation_discount][:duration_in_billing_cycles]
      unless duration.nil? || duration.to_s.match?(/\A[0-9]+\z/)
        raise Link::LinkInvalid, "Enter the cancellation discount duration in billing cycles."
      end

      amount = case discount[:type]
               when "fixed" then discount[:cents]
               when "percent" then discount[:percents]
      end
      return if whole_number_param?(amount)

      raise Link::LinkInvalid, "Cancellation discount must include a whole number of cents or a whole percentage."
    end

    # Only one integer version marker: the raw `true`/hash form reached `.to_i`
    # and raised NoMethodError in the provenance and conflict-log paths.
    def sanitize_provenance_version_shape!(permitted)
      return unless permitted.key?(:rich_content_provenance_version)
      value = permitted[:rich_content_provenance_version]
      permitted[:rich_content_provenance_version] =
        case value
        when Integer then value
        when String then value.match?(/\A\d+\z/) ? value.to_i : 0
        else 0
        end
    end

    # Blank custom_permalink / description is unspecified unless marked a
    # deliberate clear, so a content-tab snapshot cannot wipe another tab's copy.
    def omit_unspecified_product_scalars!
      permitted = product_permitted_params
      permitted.delete(:custom_permalink) if permitted[:custom_permalink].blank? && !custom_permalink_clear_requested?
      permitted.delete(:description) if permitted[:description].blank? && !description_clear_requested?
      permitted.delete(:customizable_price) if permitted[:customizable_price].nil?
      permitted.delete(:product_refund_policy_enabled) if permitted[:product_refund_policy_enabled].nil? || unedited_in_session?(:product_refund_policy_enabled)
      [:price_cents, :price_currency_type].each { permitted.delete(_1) } if price_unedited_in_session?
      permitted.delete(:installment_plan) if permitted[:installment_plan].blank? && !installment_plan_clear_requested?
    end

    # The editor echoes the value it last loaded or saved as `expected_<key>`. A
    # payload equal to it was not edited in this session.
    def unedited_in_session?(key)
      expected = params["expected_#{key}"]
      !expected.nil? && !params[key].nil? && ActiveModel::Type::Boolean.new.cast(params[key]) == ActiveModel::Type::Boolean.new.cast(expected)
    end

    # A price is its amount and currency together: the same amount in another
    # currency is a different price. The editor omits an unchanged amount.
    def baseline_price
      return if params[:expected_price_cents].nil? || params[:expected_price_currency_type].blank?
      [params[:expected_price_cents].to_s.to_i, params[:expected_price_currency_type].to_s.downcase]
    end

    def stored_price
      [@product.price_cents.to_i, @product.price_currency_type]
    end

    def submitted_price
      [
        params[:price_cents].nil? ? stored_price.first : params[:price_cents].to_s.to_i,
        params[:price_currency_type].presence&.to_s&.downcase || stored_price.last,
      ]
    end

    def price_unedited_in_session?
      baseline = baseline_price
      return false if baseline.nil?
      (params[:price_cents].nil? || params[:price_cents].to_s.to_i == baseline.first) &&
        (params[:price_currency_type].blank? || params[:price_currency_type].to_s.downcase == baseline.last)
    end

    # Terms sent beside an omitted flag for a policy that is off: the only write they
    # could mean is to the stored row, which an off policy never takes.
    def refund_policy_terms_changed_while_off?
      terms = product_permitted_params[:refund_policy]
      return false if terms.blank? || @product.product_refund_policy_enabled?
      return false if product_permitted_params.key?(:product_refund_policy_enabled)
      stored = @product.product_refund_policy
      return true if stored.nil?
      boolean = ActiveModel::Type::Boolean.new
      (terms.key?(:max_refund_period_in_days) && terms[:max_refund_period_in_days].to_i != stored.max_refund_period_in_days) ||
        (terms.key?(:fine_print) && terms[:fine_print].to_s != stored.fine_print.to_s) ||
        (terms.key?(:refund_approval_required) && boolean.cast(terms[:refund_approval_required]) != stored.refund_approval_required?)
    end

    # A deliberate price or refund-policy edit is accepted only when the tab's
    # baseline still matches the stored record. Old tabs send no baseline, so an
    # explicit value that disagrees with the record cannot be attributed to the
    # seller and is refused instead of silently overwriting a newer save.
    def unverified_price_or_refund_write
      return :price if !price_unedited_in_session? && submitted_price != stored_price && baseline_price != stored_price
      return if current_seller.account_level_refund_policy_enabled?
      return if params[:product_refund_policy_enabled].nil? || unedited_in_session?(:product_refund_policy_enabled)
      submitted = ActiveModel::Type::Boolean.new.cast(params[:product_refund_policy_enabled])
      expected = params[:expected_product_refund_policy_enabled]
      stored = @product.product_refund_policy_enabled?
      return if submitted == stored || (!expected.nil? && ActiveModel::Type::Boolean.new.cast(expected) == stored)
      :refund_policy
    end

    # The editor renders save errors as HTML, so every interpolated value is escaped. The amount moves across
    # unconverted, so show it in the saved currency and in the one the seller picked.
    def rental_price_currency_error(rental_price_cents, violation)
      format_price = ->(currency_type) { MoneyFormatter.format(rental_price_cents, currency_type.to_sym, no_cents_if_whole: true, symbol: true) }
      problem = case violation
                when :below_minimum
                  "below the #{@product.min_price_formatted} minimum"
                when :above_maximum
                  "worth more than the #{MoneyFormatter.format(StripeChargeProcessor::MAX_CHARGE_USD_CENTS, :usd, no_cents_if_whole: true, symbol: true)} USD limit"
                else
                  "which is too high"
      end
      "Your changes weren't saved. Your #{ERB::Util.html_escape(format_price.(@product.price_currency_type_was))} rental price would become " \
        "#{ERB::Util.html_escape(format_price.(@product.price_currency_type))}, #{ERB::Util.html_escape(problem)}. " \
        "Switch back to the original currency, or contact support for help."
    end

    def custom_permalink_clear_requested?
      ActiveModel::Type::Boolean.new.cast(params[:custom_permalink_changed])
    end

    def description_clear_requested?
      ActiveModel::Type::Boolean.new.cast(params[:description_changed])
    end

    def installment_plan_clear_requested?
      ActiveModel::Type::Boolean.new.cast(params[:installment_plan_changed])
    end

    # Built from PERMITTED params so submitted? sees collections as strong
    # parameters shaped them — a dropped malformed value is "not submitted".
    # editor_revision / deletion_operations are not product attributes, so
    # they are permitted here rather than in the policy.
    # deep_symbolize_keys is load-bearing: the contract digs symbol keys, and
    # Parameters#to_unsafe_h.symbolize_keys re-stringifies NESTED keys.
    def product_save_contract
      @_product_save_contract ||= begin
        contract_params = product_permitted_params.to_h.deep_symbolize_keys.merge(
          params.permit(
            :editor_revision,
            deletion_operations: {
              deleted_ids: {
                files: [],
                public_files: [],
                integrations: [],
                variants: [],
                rich_content: [],
              },
              cleared_collections: [],
            }
          ).to_h.deep_symbolize_keys
        ).deep_merge(variant_scoped_deletion_params)

        # Tabs opened before provenance support represented a cross-scope move
        # by reusing the stored page id at its destination, without naming the
        # source deletion. The submitted id and changed owner scope prove that
        # move from the locked pre-save state. Add only that source row to the
        # deletion request; with the save contract enforced, a missing or stale
        # revision then fails before mutation instead of leaving two copies.
        inferred_move_ids = legacy_inferred_moved_rich_content_external_ids
        if inferred_move_ids.any?
          contract_params[:deletion_operations] ||= {}
          contract_params[:deletion_operations][:deleted_ids] ||= {}
          requested_ids = Array(contract_params.dig(:deletion_operations, :deleted_ids, :rich_content))
          contract_params[:deletion_operations][:deleted_ids][:rich_content] = (requested_ids | inferred_move_ids)
        end

        Product::SaveContract.new(params: contract_params, product: @product)
      end
    end

    # Version-scoped deletion operations, permitted separately because their
    # keys are variant external ids — arbitrary strings that cannot be named in
    # a static `permit` list.
    #
    # Each variant id maps to a per-collection list, so the shape is validated
    # by hand rather than trusted: anything that is not a hash of
    # collection => array-of-strings is dropped, which lands a malformed
    # payload on "no deletions requested" instead of raising inside the save.
    def variant_scoped_deletion_params
      raw = params[:deletion_operations]
      # `raw` is client-controlled and may be any shape. A bare String responds
      # to `[]` but raises TypeError on a Symbol key, so `respond_to?(:[])` is
      # not a sufficient guard here — require the hash-like shape explicitly.
      return {} unless raw.is_a?(Hash) || raw.is_a?(ActionController::Parameters)

      by_owner = raw[:variant_deleted_ids]
      return {} unless by_owner.respond_to?(:each_pair)

      scoped = by_owner.each_pair.with_object({}) do |(owner_id, collections), acc|
        next unless collections.respond_to?(:each_pair)

        permitted = collections.each_pair.with_object({}) do |(collection, ids), inner|
          next unless collection.to_sym.in?(Product::SaveContract::COLLECTIONS)
          next unless ids.is_a?(Array)

          inner[collection.to_sym] = ids.select { _1.is_a?(String) || _1.is_a?(Symbol) }.map(&:to_s)
        end
        acc[owner_id.to_s] = permitted if permitted.any?
      end

      scoped.any? ? { deletion_operations: { variant_deleted_ids: scoped } } : {}
    end

    # Narrows a diff-derived set of pages down to what the contract actually
    # authorises removing. Returns the input untouched when the contract is not
    # enforced, so the flag-off path is byte-identical to before.
    #
    # `cleared?` deletes from the PRE-SAVE set rather than the diff, so a
    # clear-all means "everything that existed when the editor loaded" and can
    # never sweep up a page created by this same request.
    def contract_scoped_rich_content_deletions(diff_deletions, existing_rich_contents)
      contract = product_save_contract
      return diff_deletions unless contract.enforced?

      if contract.cleared?(:rich_content)
        return existing_rich_contents.reject { preserved_rich_content_ids.include?(_1.external_id) }
      end

      ids = contract.deleted_ids(:rich_content)
      return [] if ids.empty?

      existing_rich_contents.select { ids.include?(_1.external_id) }
        .reject { preserved_rich_content_ids.include?(_1.external_id) }
    end

    # Refuses a destructive save whose snapshot token is missing or stale.
    #
    # Raised (rather than returned) so it unwinds inside the transaction that
    # wraps the save: nothing has been written at this point, the rollback
    # releases the product lock, and the rescue renders a 409 the editor can act
    # on. A write-only save is never refused here.
    def ensure_contract_deletions_are_fresh!
      contract = product_save_contract
      return unless contract.enforced?
      return unless contract.requested_deletion?
      return if contract.may_delete?

      raise Product::SaveContract::StaleDeletionConflict
    end

    def ensure_rich_content_ids_are_unambiguous!
      references = submitted_rich_content_page_references
      # Older editor tabs only understand the global response map, so keep
      # enforcing global uniqueness until the scoped-mapping protocol is sent.
      if product_permitted_params[:rich_content_provenance_version].to_i < 2
        duplicate_ids = references.filter_map { _1[:page][:id].presence }.tally.select { |_id, count| count > 1 }.keys
        raise_ambiguous_rich_content_conflict!(check: "global", conflicts: duplicate_ids) if duplicate_ids.any?
        return
      end

      per_scope_duplicate_ids = references
        .group_by { _1[:destination_scope_key] }
        .transform_values { |refs| refs.filter_map { _1[:page][:id].presence }.tally.select { |_id, count| count > 1 }.keys }
        .select { |_scope, ids| ids.any? }
      raise_ambiguous_rich_content_conflict!(check: "per_scope", conflicts: per_scope_duplicate_ids) if per_scope_duplicate_ids.any?

      # Only new client ids may repeat across scopes. A persisted page belongs
      # to one scope, so addressing it from multiple destinations is ambiguous.
      existing_id_scopes = references
        .filter_map do |ref|
          raw_id = ref[:page][:id].presence
          next unless raw_id && owned_submitted_rich_content_pages_by_external_id[raw_id]

          [raw_id, ref[:destination_scope_key]]
        end
        .group_by(&:first)
        .transform_values { |pairs| pairs.map(&:last).uniq }
        .select { |_id, scopes| scopes.size > 1 }
      raise_ambiguous_rich_content_conflict!(check: "existing_id_multiple_scopes", conflicts: existing_id_scopes) if existing_id_scopes.any?
    end

    # Captures which check fired and the offending ids/scopes for the rescue
    # in #update to log. Ids and scope keys are opaque identifiers, never
    # seller content.
    def raise_ambiguous_rich_content_conflict!(check:, conflicts:)
      @_rich_content_ambiguity_details = { check:, conflicts: }
      raise Product::SaveContract::AmbiguousRichContentIdConflict
    end

    # One greppable line per refused editor save. Lograge strips params, so
    # without this the conflict responses are indistinguishable in production
    # logs (gumroad-private#2023).
    def log_editor_save_conflict(error_code, details = {})
      detail_suffix = details.map { |key, value| " #{key}=#{value.inspect}" }.join
      Rails.logger.info(
        "[product_editor_save_conflict] error_code=#{error_code} product_id=#{@product.id} " \
        "seller_id=#{@product.user_id} provenance_version=#{product_permitted_params[:rich_content_provenance_version].to_i} " \
        "request_id=#{request.request_id}#{detail_suffix}"
      )
    end

    # Bounds `innodb_lock_wait_timeout` around the product row lock. The profile row has its
    # own bound in `Link#show_in_sections!`. Lifted as soon as the lock resolves: the setting
    # stays on the pooled connection, and a wider bound would fail unrelated writes at it.
    def with_editor_save_lock_wait_bound
      connection = ActiveRecord::Base.connection
      previous = connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")
      connection.execute("SET SESSION innodb_lock_wait_timeout = #{EDITOR_SAVE_LOCK_WAIT_TIMEOUT_SECONDS}")
      yield
    ensure
      connection.execute("SET SESSION innodb_lock_wait_timeout = #{previous.to_i}") if previous.present?
    end

    # Undo what a deadlocked attempt left in memory: reload drops the attributes it
    # assigned (lock! refuses a dirty record) and the association caches it built,
    # and every ivar it memoized goes, so the replay recomputes them from params.
    def reset_editor_save_attempt!(ivars_before_save)
      (instance_variables - ivars_before_save).each { remove_instance_variable(_1) }
      @product.reload
    end

    def render_product_save_busy
      response.set_header("Retry-After", EDITOR_SAVE_LOCK_RETRY_AFTER_SECONDS.to_s)
      render json: {
        error_message: "Another save for this product is still in progress. Please wait a few seconds, then try again.",
        error_code: "product_save_busy",
        retry_after: EDITOR_SAVE_LOCK_RETRY_AFTER_SECONDS,
      }, status: :conflict
    end

    # Best-effort: this runs inside the rescue that owes the client a 409, so a
    # tracker problem must not turn that into a 500.
    def report_editor_save_lock_contention(exception)
      key = "editor_save_lock_contention:#{@product.id}"
      occurrences = $redis.incr(key)
      # Repair ttl == -1 too: a counter that outlives its window would
      # suppress this product's reports forever.
      $redis.expire(key, EDITOR_SAVE_LOCK_REPORT_WINDOW.to_i) if occurrences == 1 || $redis.ttl(key) == -1

      Rails.logger.info(
        "[product_editor_save_lock_contention] product_id=#{@product.id} seller_id=#{@product.user_id} " \
        "occurrences_in_window=#{occurrences} request_id=#{request.request_id}"
      )
      return unless occurrences == 1

      ErrorNotifier.notify(exception, product_id: @product.id, seller_id: @product.user_id, **editor_save_lock_wait_probe)
    rescue Redis::BaseError, RedisClient::Error => e
      # RedisClient::Error is not a subclass of Redis::BaseError.
      Rails.logger.warn(
        "[product_editor_save_lock_contention] product_id=#{@product.id} report_skipped=#{e.class}"
      )
    end

    # What the server can still say about the wait that just timed out. A lock wait
    # leaves nothing behind once the transaction rolls back, so the reads below only
    # work now: our thread history still holds the failed statement and the blocker is
    # probably still holding the row. Best-effort — a failure here must not cost the
    # caller its 409, so the payload records the error instead.
    def editor_save_lock_wait_probe
      hint = "/*+ MAX_EXECUTION_TIME(#{EDITOR_SAVE_LOCK_PROBE_TIMEOUT_MS}) */"
      sql_length = EDITOR_SAVE_LOCK_PROBE_SQL_LENGTH
      limit = EDITOR_SAVE_LOCK_PROBE_ROW_LIMIT

      # This connection's own statement history, selected by MySQL error 1205
      # (ER_LOCK_WAIT_TIMEOUT); TIMER_WAIT is how long it spent waiting. The history
      # outlives the request, so the newest row is this failure and the rest are older.
      waiting_statements = <<~SQL
        SELECT #{hint} EVENT_ID, MYSQL_ERRNO, LEFT(SQL_TEXT, #{sql_length}) AS SQL_TEXT,
               TIMER_WAIT, LOCK_TIME, ROWS_AFFECTED
        FROM performance_schema.events_statements_history
        WHERE THREAD_ID = (SELECT THREAD_ID FROM performance_schema.threads WHERE PROCESSLIST_ID = CONNECTION_ID())
          AND MYSQL_ERRNO = 1205
        ORDER BY EVENT_ID DESC
        LIMIT #{limit}
      SQL

      # Who holds a record lock on this product's `links` row. Our transaction is gone,
      # so any holder is another connection. `trx_query` is NULL between statements, so
      # the transaction identity is the reliable half here and its SQL text is not.
      link_row_lock_holders = <<~SQL
        SELECT #{hint} locks.LOCK_MODE, locks.LOCK_DATA,
               threads.PROCESSLIST_ID AS holder_connection_id,
               trx.trx_id, trx.trx_started, trx.trx_state, trx.trx_rows_locked, trx.trx_rows_modified,
               LEFT(trx.trx_query, #{sql_length}) AS holder_query
        FROM performance_schema.data_locks AS locks
        INNER JOIN performance_schema.threads AS threads ON threads.THREAD_ID = locks.THREAD_ID
        LEFT JOIN information_schema.innodb_trx AS trx ON trx.trx_mysql_thread_id = threads.PROCESSLIST_ID
        WHERE locks.OBJECT_SCHEMA = DATABASE() AND locks.OBJECT_NAME = 'links'
          AND locks.LOCK_TYPE = 'RECORD' AND locks.LOCK_DATA = '#{@product.id}'
          AND threads.PROCESSLIST_ID <> CONNECTION_ID()
        LIMIT #{limit}
      SQL

      # Waits queued on this product's row right now, both sides named: a retry storm
      # shows its tail here, because the request that reported has already given up.
      link_row_lock_waits = <<~SQL
        SELECT #{hint} requesting_thread.PROCESSLIST_ID AS waiting_connection_id,
               LEFT(requesting_statement.SQL_TEXT, #{sql_length}) AS waiting_statement,
               blocking_thread.PROCESSLIST_ID AS blocking_connection_id,
               LEFT(blocking_statement.SQL_TEXT, #{sql_length}) AS blocking_statement,
               requested.LOCK_MODE AS requested_lock_mode, requested.LOCK_DATA AS requested_lock_data,
               blocking.LOCK_MODE AS blocking_lock_mode,
               blocking_trx.trx_id AS blocking_trx_id, blocking_trx.trx_started AS blocking_trx_started
        FROM performance_schema.data_lock_waits AS waits
        INNER JOIN performance_schema.data_locks AS requested
          ON requested.ENGINE_LOCK_ID = waits.REQUESTING_ENGINE_LOCK_ID
        INNER JOIN performance_schema.data_locks AS blocking
          ON blocking.ENGINE_LOCK_ID = waits.BLOCKING_ENGINE_LOCK_ID
        INNER JOIN performance_schema.threads AS requesting_thread
          ON requesting_thread.THREAD_ID = waits.REQUESTING_THREAD_ID
        INNER JOIN performance_schema.threads AS blocking_thread
          ON blocking_thread.THREAD_ID = waits.BLOCKING_THREAD_ID
        LEFT JOIN performance_schema.events_statements_current AS requesting_statement
          ON requesting_statement.THREAD_ID = waits.REQUESTING_THREAD_ID
        LEFT JOIN performance_schema.events_statements_current AS blocking_statement
          ON blocking_statement.THREAD_ID = waits.BLOCKING_THREAD_ID
        LEFT JOIN information_schema.innodb_trx AS blocking_trx
          ON blocking_trx.trx_mysql_thread_id = blocking_thread.PROCESSLIST_ID
        WHERE requested.OBJECT_SCHEMA = DATABASE() AND requested.OBJECT_NAME = 'links'
          AND requested.LOCK_DATA = '#{@product.id}'
        LIMIT #{limit}
      SQL

      waiting_rows = editor_save_lock_probe_rows(waiting_statements)

      {
        lock_wait_probe: {
          # Read after the failed transaction unwound, to record what state the probe
          # itself ran in.
          save_transaction_open: ActiveRecord::Base.connection.transaction_open?,
          waiting_statements: waiting_rows,
          link_row_lock_holders: editor_save_lock_probe_holders(link_row_lock_holders, waiting_rows),
          link_row_lock_waits: editor_save_lock_probe_rows(link_row_lock_waits),
        },
      }
    rescue => e
      # The 409 the caller owes the client is the only thing that must survive this.
      Rails.logger.warn(
        "[product_editor_save_lock_contention] product_id=#{@product.id} probe_skipped=#{e.class}"
      )
      { lock_wait_probe: { error: e.class.name } }
    end

    # One read of the probe, isolated so a single unavailable table (privilege,
    # instrumentation disabled, statement timeout) costs its own row set rather
    # than the whole payload.
    def editor_save_lock_probe_rows(sql)
      ActiveRecord::Base.connection.select_all(sql).to_a
    rescue => e
      { error: e.class.name }
    end

    # The holders read only answers for the wait it was written for. The reporter runs
    # for any lock-wait timeout in the editor save, so a wait on some other row would
    # otherwise come back naming the holder of this product's `links` row.
    def editor_save_lock_probe_holders(sql, waiting_rows)
      return {
        skipped: "wait was not on this product's links row",
      } unless editor_save_lock_probe_lock_row_wait?(waiting_rows)

      editor_save_lock_probe_rows(sql)
    end

    # A wait on the product's own row: the newest 1205 names `links` and compares
    # something to this product's id. Only the newest answers — the history outlives this
    # request, so an older row for this product would speak for a wait that happened elsewhere.
    def editor_save_lock_probe_lock_row_wait?(waiting_rows)
      return false unless waiting_rows.is_a?(Array)

      sql = waiting_rows.first.to_h["SQL_TEXT"].to_s
      sql.match?(/\blinks\b/i) && sql.match?(/=\s*#{@product.id}\b/)
    end

    # The editor posts saves to the unique permalink it was booted with, and the save resolves
    # that through the visible-only Link.fetch. An unscoped lookup here would boot the editor
    # on a soft-deleted sibling whose unique_permalink equals the live product's custom slug.
    def fetch_product_for_edit
      permalink = params[:id]
      e404 if permalink.blank?

      @product = Link.fetch(permalink, user: current_seller) ||
                 Link.fetch_leniently(permalink, user: current_seller) ||
                 Link.fetch(permalink) ||
                 e404
    end

    def check_banned
      e404 if @product.banned?
    end

    def ensure_seller_is_not_deleted
      e404_page if @product.user.deleted?
    end

    def ensure_domain_belongs_to_seller
      if @is_user_custom_domain
        e404_page unless @product.user == user_by_domain(request.host)
      end
    end

    def set_noindex_header_for_hidden_product
      set_noindex_header if !@product.alive? || @product.exclude_from_search?
    end

    def custom_html_visible?
      product_custom_html_visible?(@product)
    end

    # ?code= is the documented product-link parameter; ?offer_code= is the checkout one. Both mean
    # the same code to the native page (show's own discount lookup reads them in this order), so the
    # custom page prices with the same one instead of ignoring it.
    def custom_html_offer_code
      params[:offer_code].presence || params[:code].presence
    end

    def custom_html_removal_update?
      product_permitted_params.keys == ["custom_html"] && product_permitted_params[:custom_html].blank?
    end

    def custom_html_update?
      product_permitted_params.key?("custom_html")
    end

    def prepare_product_page
      @user                  = @product.user
      set_analytics_meta_tags
      set_meta_tag(title: @product.name)
      set_product_page_meta(@product)
      set_custom_styles_meta_tag(@product.user.seller_profile)
      set_default_font_preload_meta_tag(@product.user.seller_profile)
      @body_id               = "product_page"
      @is_on_product_page    = true
      @debug                 = params[:debug] && !Rails.env.production?
    end

    # Skipped where the served document is not the public product page (Inertia visit, embed,
    # overlay, Discover layout) and for a product that is not published.
    def set_product_page_crawl_fallback
      return if request.inertia? || params[:embed] || params[:overlay]
      return if params[:layout] == Product::Layout::DISCOVER
      return if @product.draft || !@product.alive?

      # Starts from the page's own scrubbed description so crawlers get only the copy buyers see;
      # :prune drops the text inside the embed <script> tags it allows. to_text decodes entities,
      # so html_escape is what keeps a "</noscript" in the copy from closing the element.
      plain_description = Loofah.fragment(@product.html_safe_description.to_s).scrub!(:prune).to_text(encode_special_chars: false).strip
      @seo_product_fallback = {
        name: @product.name,
        seller: @product.user.name_or_username,
        # Legacy rows can have no currency, which the price formatter cannot quote.
        price: (@product.price_formatted_verbose(for_default_duration: true, discounted: true) if @product.price_currency_type.present?),
        description: helpers.simple_format(ERB::Util.html_escape(plain_description), {}, sanitize: false),
      }
    end

    def link_params
      # These attributes are derived from a combination of attr_accessible on Link and other attributes as needed
      params.require(:link).permit(:name, :price_range, :rental_price_range, :price_currency_type, :price_cents, :rental_price_cents,
                                   :preview_url, :description, :unique_permalink, :native_type,
                                   :max_purchase_count, :require_shipping, :custom_receipt,
                                   :filetype, :filegroup, :size, :duration, :bitrate, :framerate,
                                   :pagelength, :width, :height, :custom_permalink,
                                   :suggested_price, :suggested_price_cents, :banned_at,
                                   :risk_score, :risk_score_updated_at, :customizable_price,
                                   :is_recurring_billing, :subscription_duration, :json_data,
                                   :is_physical, :skus_enabled, :block_access_after_membership_cancellation, :purchase_type,
                                   :should_include_last_post, :should_show_all_posts, :should_show_sales_count, :duration_in_months,
                                   :membership_length_choice_enabled, :membership_renews_by_default,
                                   :free_trial_enabled, :free_trial_duration_amount, :free_trial_duration_unit,
                                   :is_adult, :is_epublication, :product_refund_policy_enabled, :seller_refund_policy_enabled,
                                   :refund_policy, :taxonomy_id)
    end

    def products_page_presenter
      @products_page_presenter ||= DashboardProductsPagePresenter.new(
        pundit_user:,
        query: index_params[:query],
        status: index_params[:status],
        tag: index_params[:tag],
        products_page: index_params[:products_page],
        products_sort: index_params[:products_sort],
        memberships_page: index_params[:memberships_page],
        memberships_sort: index_params[:memberships_sort]
      )
    end

    def index_params
      @index_params ||= begin
        permitted = params.permit(
          :query, :status, :tag, :products_page, :memberships_page,
          :products_sort_key, :products_sort_direction,
          :memberships_sort_key, :memberships_sort_direction
        )

        {
          query: permitted[:query],
          status: permitted[:status],
          tag: permitted[:tag],
          products_page: permitted[:products_page],
          products_sort: extract_sort_params(:products, permitted),
          memberships_page: permitted[:memberships_page],
          memberships_sort: extract_sort_params(:memberships, permitted)
        }
      end
    end

    def extract_sort_params(prefix, permitted)
      key = permitted[:"#{prefix}_sort_key"]
      direction = permitted[:"#{prefix}_sort_direction"]
      return nil unless %w[name display_price_cents successful_sales_count revenue status].include?(key)
      { key:, direction: direction == "desc" ? "desc" : "asc" }
    end

    def update_removed_file_attributes
      current = @product.file_info_for_product_page.keys.map(&:to_s)
      updated = (product_permitted_params[:file_attributes] || []).map { _1[:name] }
      @product.add_removed_file_info_attributes(current - updated)
    end

    # After the versions, because one of them being a printed copy is what makes a digital product ship.
    # Switching the last one off keeps the stored destinations, so switching it on again brings them back.
    def save_printed_edition_shipping
      return if @product.is_physical || !@product.sells_printed_editions?

      @product.save_shipping_destinations!(product_permitted_params[:shipping_destinations]) if product_permitted_params.key?(:shipping_destinations)
      if product_permitted_params.key?(:shipping_excluded_country_codes)
        @product.save_shipping_exclusions!(product_permitted_params[:shipping_excluded_country_codes])
      end
      @product.enforce_shipping_destinations_presence! if @product.alive?
      @product.enforce_bundle_shipping_destinations!
    end

    def update_variants
      alive_categories = @product.variant_categories_alive.to_a
      variant_category = alive_categories.first
      variants = product_permitted_params[:variants] || []
      if variants.any? || @product.is_tiered_membership?
        variant_category_params = variant_category.present? ?
          {
            id: variant_category.external_id,
            name: variant_category.title,
          } :
          { name: @product.is_tiered_membership? ? "Tier" : "Version" }
        Product::VariantsUpdaterService.new(
          product: @product,
          variants_params: [
            {
              **variant_category_params,
              options: variants,
            },
            *deletion_only_category_params(alive_categories, except: variant_category),
          ],
          confirmed_removed_variant_ids:,
          payload_page_ids:,
          confirmed_removed_rich_content_ids:,
          preserved_rich_content_ids:,
          rewrite_budget: page_rewrite_budget,
          deletion_guard_diagnostics:,
          id_mappings: save_id_mappings,
          legacy_dead_file_embed_ids_by_rich_content_id:,
          deletion_audit_context:,
          contract: product_save_contract,
        ).perform
      elsif variant_category.present?
        Product::VariantsUpdaterService.new(
          product: @product,
          variants_params: [
            {
              id: variant_category.external_id,
              options: nil,
            },
            *deletion_only_category_params(alive_categories, except: variant_category),
          ],
          confirmed_removed_variant_ids:,
          payload_page_ids:,
          confirmed_removed_rich_content_ids:,
          preserved_rich_content_ids:,
          rewrite_budget: page_rewrite_budget,
          deletion_guard_diagnostics:,
          id_mappings: save_id_mappings,
          legacy_dead_file_embed_ids_by_rich_content_id:,
          deletion_audit_context:,
          contract: product_save_contract,
        ).perform
      end
    end

    # The editor only addresses the first alive variant grouping; other
    # groupings (legacy multi-category / API) are never in the payload, so the
    # save never visits them. Under the contract a named deletion in an
    # unvisited grouping is silently dropped (200, version still there).
    #
    # When the contract is on and the request names variant ids, a clear-all,
    # or version-scoped deletions (integrations name a version by external id,
    # which can live in any grouping), append the other alive groupings as
    # deletion-only (`options: nil`). That visits them so named ids apply, and
    # a grouping with no named ids is left alone
    # (VariantCategoryUpdaterService#contract_scoped_category_deletions).
    # Returns [] when the contract is off (legacy single-grouping call).
    def deletion_only_category_params(alive_categories, except:)
      contract = product_save_contract
      return [] unless contract.enforced?

      names_deletions = contract.cleared?(:variants) ||
        contract.deleted_ids(:variants).any? ||
        contract.variant_deletion_owner_ids.any?
      return [] unless names_deletions

      alive_categories
        .reject { _1.id == except&.id }
        .map { { id: _1.external_id, options: nil } }
    end

    # Deletion audit trail (ProductVariantDeletionAudit). `logged_in_user`, not
    # `current_seller` — those differ on collaborator/admin saves.
    # `correlation_id` is a server-side digest: Rails takes `X-Request-Id` from
    # the client (see AuditCorrelationId). Do not log here — this runs on every
    # save and most delete nothing; ProductVariantDeletionAudit logs when a row
    # is actually scheduled.
    def deletion_audit_context
      @_deletion_audit_context ||= {
        actor_user_id: logged_in_user&.id,
        correlation_id: AuditCorrelationId.for(request.request_id),
        request_id: request.request_id,
        # Params, not the contract: describe what the client sent even when the
        # contract is off, and don't start revision work.
        revision_token: params[:editor_revision].presence,
      }
    end

    # External ids of variants the seller explicitly removed in the editor (via
    # the "Remove version/tier/duration" confirmation modal). Used to distinguish
    # an intentional deletion from an outdated or blind payload that simply
    # doesn't know about a variant.
    def confirmed_removed_variant_ids
      Array.wrap(product_permitted_params[:confirmed_removed_variant_ids])
    end

    # External ids of content pages the seller explicitly deleted or replaced in
    # the editor (delete-page modal, copy-content-from-version, discard-other-
    # versions'-content).
    def confirmed_removed_rich_content_ids
      Array.wrap(product_permitted_params[:confirmed_removed_rich_content_ids])
    end

    # External ids of version-level pages the seller chose to KEEP in the
    # hidden-content conflict dialog ("Keep version content"). Those pages are
    # hidden from the editor by the shared-content flag, so they can never
    # appear in the save payload — this list tells the server their absence is
    # deliberate preservation, not deletion.
    def preserved_rich_content_ids
      Array.wrap(product_permitted_params[:preserved_rich_content_ids])
    end

    # Every page id present anywhere in the save payload (product-level and
    # variant-level). A page whose id appears here isn't being deleted — at most
    # it's moving between the product level and a variant (e.g. toggling "use the
    # same content for all versions"), so the deletion guards must not block it.
    def payload_page_ids
      @_payload_page_ids ||= begin
        product_pages = product_permitted_params[:rich_content]
        ids = product_pages.is_a?(Array) ? product_pages.map { _1[:id] } : []
        (product_permitted_params[:variants] || []).each do |variant|
          next unless variant.respond_to?(:key?)
          variant_pages = variant[:rich_content]
          ids.concat(variant_pages.map { _1[:id] }) if variant_pages.is_a?(Array)
        end
        ids.compact
      end
    end

    # Unknown-id pages (old editor sessions keep client-generated ids). Match
    # on content to treat a resubmit as a rewrite, not a deletion. A known id
    # is an in-place update — its content must not unlock deleting a different
    # stored page that happens to have the same content.
    # Reads RAW params: by the time deletion guards run, permitted variant
    # params may have been consumed by earlier steps.
    def payload_page_descriptions
      @_payload_page_descriptions ||= begin
        known_page_ids = (@product.alive_rich_contents.map(&:external_id) +
          @product.current_base_variants.flat_map { |variant| variant.alive_rich_contents.map(&:external_id) }).to_set
        submitted_pages.filter_map do |page|
          next if page[:id].present? && known_page_ids.include?(page[:id])
          description = page[:description]
          next unless description.respond_to?(:key?)

          Product::RichContentDeletionGuard.rewrite_description(description.fetch(:content, []).as_json, title: page[:title])
        end
      end
    end

    # The request-wide rewrite allowance shared by every deletion-guard
    # invocation in this save (product-level pages + each variant's pages).
    # Memoized so all invocations consume from the SAME budget — otherwise a
    # single resubmitted page could authorize one deletion per scope instead
    # of one deletion total.
    def page_rewrite_budget
      @_page_rewrite_budget ||= Product::RichContentDeletionGuard.build_rewrite_budget(payload_page_descriptions)
    end

    # These are the same page objects that the save mutates, unlike the raw snapshot parameters.
    def permitted_page_groups
      groups = [Array.wrap(product_permitted_params[:rich_content])]
      Array.wrap(product_permitted_params[:variants]).each do |variant|
        groups << variant[:rich_content] if variant.respond_to?(:key?) && variant[:rich_content].is_a?(Array)
      end
      groups
    end

    def submitted_pages
      pages = fold_object_list_param(params[:rich_content])
      snapshot_variants_params.each { |variant| pages.concat(fold_object_list_param(variant[:rich_content])) }
      pages
    end

    def snapshot_pages_params
      submitted_pages.map { |page| { id: page[:id], updated_at: page[:updated_at] } }
    end

    # Every variant in the save payload with the snapshot timestamp the editor
    # echoed for it, for the stale-write guard. The whole variant hash is
    # passed through (not just id/updated_at) because the guard compares the
    # submitted attributes against the stored row: a variant row's updated_at
    # is also bumped by ordinary sales, so a newer timestamp alone doesn't mean
    # another editor session saved.
    def snapshot_variants_params
      variants = params[:variants]
      # The save contract treats a scalar dropped by strong parameters as an omitted list.
      if !variants.nil? && !variants.is_a?(Array) && !variants.respond_to?(:key?) && Feature.active?(Product::SaveContract::FEATURE_NAME, @product.user)
        return []
      end

      fold_object_list_param(variants)
    end

    # Non-PII diagnostics attached to every blocked-save notification so an
    # incident like the July 21, 2026 wipe is diagnosable from the alert alone
    # (the request body isn't retained). Must be built BEFORE the save mutates
    # the product — the alive counts and the persisted shared-content flag
    # describe the pre-save state; `update` calls this before
    # assign_attributes and the value is memoized.
    def deletion_guard_diagnostics
      @_deletion_guard_diagnostics ||= {
        submitted_variant_count: snapshot_variants_params.size,
        alive_variant_count: @product.alive_variants.count,
        submitted_page_count: submitted_page_count,
        alive_page_count: @product.alive_rich_contents.count + @product.current_base_variants.sum { |variant| variant.alive_rich_contents.count },
        persisted_has_same_rich_content_for_all_variants: @product.has_same_rich_content_for_all_variants?,
        # Whether the product level had visible content BEFORE this save
        # touched anything. The hidden-content guard classifies conflicts from
        # this (not from the live rows, which the transaction has already
        # mutated by the time the per-variant guards run).
        persisted_product_level_has_editor_content: @product.alive_rich_contents.any?(&:has_editor_content?),
        submitted_has_same_rich_content_for_all_variants: params.key?(:has_same_rich_content_for_all_variants) ? ActiveModel::Type::Boolean.new.cast(params[:has_same_rich_content_for_all_variants]) : nil,
      }
    end

    def submitted_page_count
      submitted_pages.size
    end

    # Named-but-unapplied deletions look like a real 200 to the seller. After
    # commit, and only when the client stated deletions. Report, not guard —
    # never raise: the write already happened.
    def report_unapplied_deletions!
      contract = product_save_contract
      return unless contract.enforced?
      return unless contract.requested_deletion?

      requested_variants = contract.deleted_ids(:variants)
      requested_pages = contract.deleted_ids(:rich_content)
      return if requested_variants.empty? && requested_pages.empty?

      @product.reload
      surviving_variants = surviving_variant_ids(requested_variants)
      surviving_pages = surviving_rich_content_ids(requested_pages)
      return if surviving_variants.empty? && surviving_pages.empty?

      ErrorNotifier.notify(
        "Product save applied fewer deletions than it named",
        product_id: @product.id,
        seller_id: @product.user_id,
        request_id: request.request_id,
        requested_variant_ids: requested_variants,
        surviving_variant_ids: surviving_variants,
        requested_rich_content_ids: requested_pages,
        surviving_rich_content_ids: surviving_pages,
      )
    rescue StandardError => e
      ErrorNotifier.notify(e)
    end

    # The report above is gated on `requested_deletion?`, so it misses a payload
    # that named no deletion. `confirmed_removed_variant_ids` is the witness: a
    # contract-aware payload that confirms a removal while naming none of it is
    # a contradiction (stale bundle / unknown path). Does not catch a row
    # dropped from state with no confirmed id. Report, not guard — do not delete
    # via the confirmed ids; that route is deliberately closed.
    def report_unstated_confirmed_removals!
      contract = product_save_contract
      return unless contract.enforced?
      # A tab that predates the contract cannot state deletions, so its
      # confirmed ids are not a contradiction.
      return unless contract.contract_aware?

      unstated_variants = unstated_confirmed_ids(:variants, confirmed_removed_variant_ids)
      unstated_pages = unstated_confirmed_ids(:rich_content, confirmed_removed_rich_content_ids)
      return if unstated_variants.empty? && unstated_pages.empty?

      @product.reload
      # Still-alive is what makes this a live defect rather than a replayed
      # payload: the editor clears its confirmed ids after a successful save,
      # so a resend naming already-deleted rows is noise.
      surviving_variants = surviving_variant_ids(unstated_variants)
      surviving_pages = surviving_rich_content_ids(unstated_pages)
      return if surviving_variants.empty? && surviving_pages.empty?

      ErrorNotifier.notify(
        "Product save confirmed a removal its deletion operations never named",
        product_id: @product.id,
        seller_id: @product.user_id,
        request_id: request.request_id,
        confirmed_variant_ids: confirmed_removed_variant_ids,
        unstated_variant_ids: surviving_variants,
        confirmed_rich_content_ids: confirmed_removed_rich_content_ids,
        unstated_rich_content_ids: surviving_pages,
        named_variant_ids: contract.raw_deleted_ids(:variants),
        named_rich_content_ids: contract.raw_deleted_ids(:rich_content),
      )
    rescue StandardError => e
      ErrorNotifier.notify(e)
    end

    # Confirmed ids the payload did not carry into a deletion operation. A
    # clear-all states every id in the collection, so it contradicts nothing.
    def unstated_confirmed_ids(collection, confirmed_ids)
      confirmed = Array(confirmed_ids).map(&:to_s).uniq.reject(&:blank?)
      return [] if confirmed.empty?

      contract = product_save_contract
      return [] if contract.raw_cleared?(collection)

      confirmed - contract.raw_deleted_ids(collection)
    end

    # Survivors are looked up by the requested id rather than by walking the
    # product's live parents. A version that survived under a grouping this
    # save deleted (the API's category destroy leaves live children; older
    # editor saves did too, gumroad-private#1784) is unreachable through
    # `current_base_variants` — exactly the rows this report exists to name.
    def surviving_variant_ids(requested_ids)
      return [] if requested_ids.empty?

      BaseVariant.alive.by_external_ids(requested_ids)
        .select { variant_belongs_to_product?(_1) }
        .map(&:external_id)
    end

    # A page under a version this save DID delete is not a survivor: version
    # deletion hands its pages to DeleteProductRichContentWorker, so the row is
    # still alive at commit by design and reporting it would fire on every
    # successful version removal.
    def surviving_rich_content_ids(requested_ids)
      return [] if requested_ids.empty?

      RichContent.alive.by_external_ids(requested_ids)
        .select { rich_content_survived?(_1) }
        .map(&:external_id)
    end

    # A version reaches the product either directly (SKUs) or through its
    # grouping, and the grouping may itself be soft-deleted by this save —
    # `belongs_to` is unscoped, so the link is still readable.
    def variant_belongs_to_product?(variant)
      return true if variant.link_id == @product.id

      variant.try(:variant_category)&.link_id == @product.id
    end

    def rich_content_survived?(page)
      entity = page.entity
      return entity.id == @product.id if entity.is_a?(Link)
      return variant_belongs_to_product?(entity) && entity.alive? if entity.is_a?(BaseVariant)

      false
    end

    # Accumulates client id → canonical server id for records this save
    # creates (pages, variants, and files submitted under client-generated ids).
    # Returned to the editor so its next save addresses the created records
    # instead of re-creating them (which would trip the deletion guards).
    def save_id_mappings
      @_save_id_mappings ||= {
        variants: {},
        rich_content: {},
        rich_content_by_scope: Hash.new { |scopes, scope| scopes[scope] = {} },
        files: {},
        removed_file_embeds: {},
      }
    end

    # Snapshot stored move/copy provenance before this save can repair or
    # delete a source page. Current clients name the source explicitly. For a
    # marker-less request from a tab opened before provenance support, a reused
    # stored id proves a move; a new id can prove a copy only by intersecting
    # its submitted dead embeds with dead embeds already stored in this
    # product. That compatibility scan never admits an alive foreign file or a
    # dead id absent from this product's stored content.
    #
    # The current protocol queries only named sources. The bounded legacy copy
    # fallback loads the product's pages in batches, not once per version or
    # page. Every ownership check comes from the locked pre-save state, so a
    # client cannot cite another product's page as cleanup authority.
    def legacy_dead_file_embed_ids_by_rich_content_id
      @_legacy_dead_file_embed_ids_by_rich_content_id ||= begin
        source_external_ids = submitted_legacy_rich_content_source_external_ids
        source_pages_by_external_id = owned_submitted_rich_content_pages_by_external_id.slice(*source_external_ids)
        legacy_destinations = legacy_unknown_rich_content_destinations
        provenance_pages = source_pages_by_external_id.values
        if legacy_destinations.any?
          provenance_pages |= all_owned_alive_rich_content_pages
        end

        embedded_file_ids_by_page = provenance_pages.to_h do |page|
          [page.external_id, page.embedded_product_file_ids_in_order]
        end
        embedded_file_ids = embedded_file_ids_by_page.values.flatten.uniq
        dead_foreign_file_ids = ProductFile
          .deleted
          .where(id: embedded_file_ids)
          .where.not(link_id: @product.id)
          .pluck(:id)
          .to_set

        dead_file_ids_by_page = embedded_file_ids_by_page.transform_values do |file_ids|
          file_ids.select { dead_foreign_file_ids.include?(_1) }
        end
        result = source_pages_by_external_id.transform_values do |page|
          dead_file_ids_by_page.fetch(page.external_id, [])
        end

        if legacy_destinations.any?
          stored_dead_file_ids = dead_file_ids_by_page.values.flatten.to_set
          legacy_destinations.each do |reference|
            page_id = reference[:page][:id].presence
            next if page_id.nil?

            submitted_file_ids = embedded_file_ids_in_submitted_page(reference[:page])
            removable_file_ids = submitted_file_ids.select { stored_dead_file_ids.include?(_1) }
            result[page_id] = (Array(result[page_id]) | removable_file_ids) if removable_file_ids.any?
          end
        end

        result
      end
    end

    # `source_id` is the current editor's explicit move/copy provenance. A
    # marker-less editor may instead prove a move by submitting a stored page
    # id under a different owner scope. The confirmed-id fallback remains for
    # the intermediate client that confirmed the source deletion but did not
    # yet send source_id.
    def submitted_legacy_rich_content_source_external_ids
      confirmed_ids = confirmed_removed_rich_content_ids.to_set

      (
        submitted_rich_content_page_references.filter_map do |reference|
          page = reference[:page]
          page[:source_id].presence || page[:id].presence_in(confirmed_ids)
        end +
        legacy_inferred_moved_rich_content_external_ids
      ).uniq
    end

    def rich_content_provenance_aware_request?
      product_permitted_params[:rich_content_provenance_version].to_i >= 1
    end

    def submitted_rich_content_page_references
      @_submitted_rich_content_page_references ||= begin
        references = Array.wrap(product_permitted_params[:rich_content]).map do |page|
          { page:, destination_entity_type: "Link", destination_entity_id: @product.id, destination_scope_key: "product" }
        end

        Array.wrap(product_permitted_params[:variants]).each_with_index do |variant, variant_index|
          destination_variant_id = decrypt_rich_content_external_id(variant[:id])
          # A brand-new variant has no server id yet, so destination_variant_id
          # is nil for every new variant in this save — falling back to it
          # alone would bucket unrelated new variants' pages into one scope
          # and falsely flag their (legitimately independent) client-generated
          # ids as colliding. The submitted array position is stable and
          # unique per variant regardless of whether it has a server id yet.
          Array.wrap(variant[:rich_content]).each do |page|
            references << {
              page:,
              destination_entity_type: "BaseVariant",
              destination_entity_id: destination_variant_id,
              destination_scope_key: destination_variant_id || "new-variant-#{variant_index}",
            }
          end
        end
        references
      end
    end

    # Resolves submitted ids and explicit source ids in one batch, then keeps
    # only pages owned by this product. Client-generated UUIDs are skipped
    # without asking the id cipher to decrypt and log them.
    def owned_submitted_rich_content_pages_by_external_id
      @_owned_submitted_rich_content_pages_by_external_id ||= begin
        external_ids = submitted_rich_content_page_references.flat_map do |reference|
          [reference[:page][:id], reference[:page][:source_id]]
        end.compact.uniq
        ids_by_external_id = external_ids.index_with do |external_id|
          decrypt_rich_content_external_id(external_id)
        end.compact
        pages_by_id = RichContent.alive.where(id: ids_by_external_id.values).index_by(&:id)

        ids_by_external_id.each_with_object({}) do |(external_id, id), result|
          page = pages_by_id[id]
          result[external_id] = page if page.present? && owned_rich_content_page?(page)
        end
      end
    end

    def legacy_inferred_moved_rich_content_external_ids
      @_legacy_inferred_moved_rich_content_external_ids ||=
        if rich_content_provenance_aware_request?
          []
        else
          references_by_page_id = submitted_rich_content_page_references
            .select { _1[:page][:source_id].blank? && _1[:page][:id].present? }
            .group_by { _1[:page][:id] }

          references_by_page_id.filter_map do |page_id, references|
            # The pre-save ambiguity guard rejects repeated ids before this
            # helper can be reached. Keep this check local too because the
            # method's result grants deletion authority to an old editor tab.
            next unless references.one?

            reference = references.sole
            stored_page = owned_submitted_rich_content_pages_by_external_id[page_id]
            next if stored_page.nil?
            next if stored_page.entity_type == reference[:destination_entity_type] &&
              stored_page.entity_id == reference[:destination_entity_id]

            stored_page.external_id
          end.uniq
        end
    end

    # An old copy used a client-generated destination id and carried no source
    # id. It reaches the bounded all-pages compatibility scan only when the
    # destination id does not address an existing page owned by this product.
    def legacy_unknown_rich_content_destinations
      return [] if rich_content_provenance_aware_request?

      submitted_rich_content_page_references.select do |reference|
        page = reference[:page]
        page[:source_id].blank? &&
          page[:id].present? &&
          owned_submitted_rich_content_pages_by_external_id[page[:id]].nil?
      end
    end

    def all_owned_alive_rich_content_pages
      @_all_owned_alive_rich_content_pages ||= begin
        product_pages = RichContent.alive.where(entity_type: "Link", entity_id: @product.id)
        variant_pages = RichContent.alive.where(entity_type: "BaseVariant", entity_id: owned_alive_variant_ids)
        product_pages.or(variant_pages).to_a
      end
    end

    def owned_rich_content_page?(page)
      (page.entity_type == "Link" && page.entity_id == @product.id) ||
        (page.entity_type == "BaseVariant" && owned_alive_variant_ids.include?(page.entity_id))
    end

    def owned_alive_variant_ids
      @_owned_alive_variant_ids ||= @product.alive_variants.pluck(:id).to_set
    end

    def decrypt_rich_content_external_id(value)
      external_id = value.to_s
      return unless external_id.match?(/\A[A-Za-z0-9_-]{22}==\z/)

      ObfuscateIds.decrypt(external_id)
    end

    def embedded_file_ids_in_submitted_page(page)
      nodes = page.dig(:description, :content)
      RichContent.new(description: Array(nodes).as_json).embedded_product_file_ids_in_order
    end

    def save_id_mappings_response
      {
        variant_id_mappings: save_id_mappings[:variants],
        rich_content_id_mappings: save_id_mappings[:rich_content],
        rich_content_id_mappings_by_scope: save_id_mappings[:rich_content_by_scope],
        file_id_mappings: save_id_mappings[:files],
        rich_content_removed_file_embed_ids: save_id_mappings[:removed_file_embeds],
        **content_updated_at_response,
        **editor_revision_response,
        # A failed flag lookup saves files without deleting any (SaveFilesService), so the editor
        # must keep the seller's removals and send them again instead of treating them as done.
        **(product_save_contract.degraded? ? { file_deletions_skipped: true } : {}),
      }
    end

    # The snapshot token for the state this save just produced, so the editor's
    # NEXT save can still delete. Every save moves the fingerprint (it writes
    # rows, and the token now covers child updated_at as well as ids), so a
    # session that kept its original token would find itself stale the moment it
    # saved once — the second deletion in a session would be silently refused.
    #
    # Only emitted when the contract is enforced: with the flag off the client
    # has no use for it, and computing it would put the fingerprint queries back
    # on the default path that must stay free of them. A degraded save gets one
    # too, so the deletions it skipped are not refused as stale once they are
    # resent — but only for a client whose own token was current, or a stale tab
    # would have its deletion authorized after the flag store recovers.
    def editor_revision_response
      contract = product_save_contract
      return {} unless contract.enforced? || (contract.degraded? && contract.may_delete?)

      {
        editor_revision: Product::EditorRevision.current(@product.reload),
        # The integrations baseline for the state this save just committed.
        #
        # Same staleness problem as the token, different symptom. The baseline
        # says which integrations were connected when the session loaded, and
        # the client asks to disconnect one only if it was in that baseline and
        # is now off. If the baseline is never refreshed, an integration that
        # was CONNECTED during this session (connect -> save) is still recorded
        # as "was off at load", so turning it off and saving again emits no
        # deletion at all and the integration silently survives.
        loaded_integrations: current_integrations_baseline,
        # The same refresh, per version. Without it the version-scoped baseline
        # goes stale in exactly the way the product-level one did: enable an
        # integration on a tier, save, switch it off, save again — and the
        # second save emits no version-scoped deletion because the tier is
        # still recorded as "was off at load".
        variant_loaded_integrations: current_variant_integrations_baseline,
      }
    end

    # Per-variant connected/not-connected snapshot, keyed by variant external
    # id. Mirrors what ProductPresenter issues for each variant on page load.
    def current_variant_integrations_baseline
      @product.reload.alive_variants.each_with_object({}) do |variant, acc|
        acc[variant.external_id] = Integration::ALL_NAMES.index_with { |name| variant.find_integration_by_name(name).present? }
      end
    end

    # Which integrations are connected right now, keyed by provider name. Same
    # shape and source of truth as ProductPresenter#edit_props issues on page
    # load, so the client can swap one for the other without special-casing.
    def current_integrations_baseline
      Integration::ALL_NAMES.index_with { @product.find_integration_by_name(_1).present? }
    end

    # Fresh post-save snapshot timestamps for every alive page and variant,
    # keyed by external id. The editor adopts these so its NEXT save echoes
    # the timestamps this save produced — without this, the session's second
    # save would echo pre-save timestamps and reject itself as stale.
    # Queried fresh (reload / current_base_variants builds a new relation):
    # the save steps above created and soft-deleted rows through the cached
    # association, so the cached copy no longer reflects what's alive.
    # Variants report the same combined row+prices timestamp the guard compares
    # against (Product::StaleContentWriteGuard.snapshot_at), so a save that
    # only changed a membership tier's prices still refreshes the session's
    # snapshot.
    def content_updated_at_response
      pages = @product.alive_rich_contents.reload.to_a +
        @product.current_base_variants.flat_map { _1.alive_rich_contents.to_a }
      {
        # A page kept over a stale tab's copy gets no fresh time: that tab still
        # holds the old text, and its next save must be checked the same way.
        **(@kept_stale_page_ids.any? ? { kept_newer_content: true } : {}),
        rich_content_updated_at: pages.reject { @kept_stale_page_ids.include?(_1.external_id) }.to_h { [_1.external_id, _1.updated_at] },
        variant_updated_at: @product.current_base_variants.to_h { [_1.external_id, Product::StaleContentWriteGuard.snapshot_at(_1)] },
      }
    end

    # Every content-bearing version-level page the submitted save didn't
    # account for — the full set a hidden-content conflict asks the seller to
    # decide about. Queried fresh (current_base_variants builds a new relation)
    # because the failed save's transaction has been rolled back and cached
    # associations may still carry its in-memory deletions.
    def all_hidden_variant_pages
      @product.current_base_variants.flat_map do |variant|
        variant.alive_rich_contents.select(&:has_editor_content?)
      end.reject do |rich_content|
        payload_page_ids.include?(rich_content.external_id) ||
          confirmed_removed_rich_content_ids.include?(rich_content.external_id) ||
          preserved_rich_content_ids.include?(rich_content.external_id)
      end.map { { id: _1.external_id, title: _1.title, variant_name: _1.entity.name } }
    end

    def update_custom_domain
      if product_permitted_params[:custom_domain].present?
        custom_domain = @product.custom_domain || @product.build_custom_domain
        custom_domain.domain = product_permitted_params[:custom_domain]
        custom_domain.verify(allow_incrementing_failed_verification_attempts_count: false)
        custom_domain.save!
      elsif product_permitted_params[:custom_domain] == "" && @product.custom_domain.present?
        @product.custom_domain.mark_deleted!
      end
    end

    def update_availabilities
      return unless @product.native_type == Link::NATIVE_TYPE_CALL
      return unless product_permitted_params.key?(:availabilities)

      existing_availabilities = @product.call_availabilities
      availabilities_to_keep = []
      (product_permitted_params[:availabilities] || []).each do |availability_params|
        availability = existing_availabilities.find { _1.id == availability_params[:id] } || @product.call_availabilities.build
        availability.update!(availability_params.except(:id))
        availabilities_to_keep << availability
      end
      (existing_availabilities - availabilities_to_keep).each(&:destroy!)
    end

    def update_weekly_availability_rules
      return unless @product.native_type == Link::NATIVE_TYPE_CALL
      return unless product_permitted_params.key?(:weekly_availability_rules)

      desired = product_permitted_params[:weekly_availability_rules].map do |rule|
        day_of_week = rule[:day_of_week].to_s
        unless day_of_week.match?(/\A[0-6]\z/)
          @product.errors.add(:base, "Choose a weekday for every weekly interval")
          raise Link::LinkInvalid
        end
        [day_of_week, rule[:start_time], rule[:end_time]]
      end.uniq.sort_by { _1.map(&:to_s) }
      existing = @product.call_availability_rules.pluck(:day_of_week, :start_time, :end_time)
        .map { |day_of_week, start_time, end_time| [day_of_week.to_s, start_time, end_time] }
        .sort_by { _1.map(&:to_s) }
      return if desired == existing

      @product.call_availability_rules.destroy_all
      desired.each do |day_of_week, start_time, end_time|
        @product.call_availability_rules.create!(day_of_week:, start_time:, end_time:)
      end
    end

    def update_closed_weekly_dates
      return unless @product.native_type == Link::NATIVE_TYPE_CALL
      return unless product_permitted_params.key?(:closed_weekly_dates)

      desired = product_permitted_params[:closed_weekly_dates].map do |value|
        date = Date.iso8601(value.to_s)
        raise Date::Error unless value.to_s == date.iso8601

        date.iso8601
      rescue Date::Error
        @product.errors.add(:base, "Choose a valid closed date")
        raise Link::LinkInvalid
      end.uniq
      existing = @product.call_availability_exceptions.pluck(:date).map(&:iso8601)
      return if desired.sort_by(&:to_s) == existing.sort

      @product.call_availability_exceptions.destroy_all
      desired.each do |date|
        @product.call_availability_exceptions.create!(date:)
      end
    end

    def update_call_limitation_info
      return unless @product.native_type == Link::NATIVE_TYPE_CALL
      return unless product_permitted_params.key?(:call_limitation_info)

      @product.call_limitation_info.update!(product_permitted_params[:call_limitation_info])
    end

    def update_installment_plan
      return unless @product.eligible_for_installment_plans?
      # Absent means unspecified, not "remove": only a marked clear may delete the plan.
      return unless product_permitted_params[:installment_plan].present? || installment_plan_clear_requested?

      if @product.installment_plan && product_permitted_params[:installment_plan].present?
        @product.installment_plan.assign_attributes(product_permitted_params[:installment_plan])
        return unless @product.installment_plan.changed?
      end

      @product.installment_plan&.destroy_if_no_payment_options!
      @product.reset_installment_plan

      if product_permitted_params[:installment_plan].present?
        @product.create_installment_plan!(product_permitted_params[:installment_plan])
      end
    end

    def update_default_offer_code
      default_offer_code_id = product_permitted_params[:default_offer_code_id]

      return @product.default_offer_code = nil if default_offer_code_id.blank?

      # The editor re-sends the current id on every save, so an unchanged id is not re-validated:
      # a default that lapsed (or was deleted) since the tab loaded would otherwise fail every
      # save, including the one that drops it.
      return if @product.default_offer_code&.external_id == default_offer_code_id

      offer_code = @product.user.offer_codes.alive.find_by_external_id!(default_offer_code_id)

      raise Link::LinkInvalid, "Offer code cannot be expired" if offer_code.inactive?
      raise Link::LinkInvalid, "Offer code must apply to this product" unless offer_code.applicable?(@product)

      @product.default_offer_code = offer_code
    rescue ActiveRecord::RecordNotFound
      raise Link::LinkInvalid, "Invalid offer code"
    end

    def toggle_community_chat!(enabled)
      return if [Link::NATIVE_TYPE_COFFEE, Link::NATIVE_TYPE_BUNDLE].include?(@product.native_type)

      @product.toggle_community_chat!(enabled)
    end

    def generate_product_details_using_ai
      if Rails.env.test?
        generate_product_cover_and_thumbnail_using_ai
        generate_product_content_using_ai
      else
        # Raw Thread.new skips the executor complete hook, so any AR checkout the
        # child takes stays owned by a live thread for the whole join (gp#2383).
        # Wrap the thread; lease AR only around DB sections inside the generators
        # so the OpenAI round-trip does not pin a pool slot.
        cover_thread = Thread.new do
          Rails.application.executor.wrap { generate_product_cover_and_thumbnail_using_ai }
        end
        content_thread = Thread.new do
          Rails.application.executor.wrap { generate_product_content_using_ai }
        end

        # Child threads take the load interlock via executor.wrap; joining without
        # yielding deadlocks a concurrent reload in development (no-op in production).
        ActiveSupport::Dependencies.interlock.permit_concurrent_loads do
          cover_thread.join
          content_thread.join
        end
      end
    end

    def generate_product_cover_and_thumbnail_using_ai
      return unless @product.persisted?

      begin
        service = Ai::ProductDetailsGeneratorService.new(current_seller:)
        result = service.generate_cover_image(product_name: @product.name)
        image_data = result[:image_data]
        ActiveRecord::Base.connection_pool.with_connection do
          create_blob = ->(identifier) {
            ActiveStorage::Blob.create_and_upload!(
              io: StringIO.new(image_data),
              filename: "#{@product.external_id}_#{identifier}_#{Time.now.to_i}.jpeg",
              content_type: "image/jpeg",
              identify: false
            )
          }

          cover_image_blob = create_blob.call("cover")
          cover_image_blob.analyze
          asset_preview = @product.asset_previews.build
          asset_preview.file.attach(cover_image_blob)
          asset_preview.analyze_file
          asset_preview.save!

          thumbnail_image_blob = create_blob.call("thumbnail")
          thumbnail_image_blob.analyze
          thumbnail = @product.build_thumbnail
          thumbnail.file.attach(thumbnail_image_blob)
          thumbnail.file.analyze
          thumbnail.save!
        end
      rescue => e
        ErrorNotifier.notify(e)
      end
    end

    def generate_product_content_using_ai
      return unless @product.persisted?

      number_of_content_pages = params[:link][:number_of_content_pages]
      if number_of_content_pages.present? && @product.native_type == Link::NATIVE_TYPE_EBOOK
        ActiveRecord::Base.connection_pool.with_connection do
          attribute = @product.custom_attributes.find { _1["name"] == "Pages" }
          attribute["value"] = number_of_content_pages.to_s if attribute.present?
          @product.save!
        end
      end

      begin
        product_info = {
          name: @product.name,
          description: @product.description,
          native_type: @product.native_type,
          number_of_content_pages:
        }
        service = Ai::ProductDetailsGeneratorService.new(current_seller:)
        response = service.generate_rich_content_pages(product_info)

        ActiveRecord::Base.connection_pool.with_connection do
          response[:pages].each.with_index do |page_data, index|
            rich_content = @product.alive_rich_contents.build
            rich_content.title = page_data["title"]
            rich_content.description = page_data["content"] || []
            rich_content.position = index
            rich_content.save!
          end
        end
      rescue => e
        ErrorNotifier.notify(e)
      end
    end

    def offers_subscription_choice_on_wanted?
      return false unless logged_in_user && @product.is_recurring_billing?
      return false if params[:force_new_subscription] == "true"

      # SubscriptionChoiceModal renders only for a purchase that carries membership info.
      @product.purchase_info_for_product_page(logged_in_user, nil)&.dig(:membership).present?
    end

    def redirect_to_subscription_choice
      query = request.query_parameters.except("wanted").merge("native" => "true", "subscription_choice" => "true")
      redirect_to "#{request.path}?#{query.to_query}"
    end

    def render_custom_html_if_present
      return unless custom_html_visible?
      # The public JSON API (GET /l/:permalink.json) must return the documented
      # product payload, not the custom-HTML landing page — only intercept HTML.
      return unless request.format.html?
      # Buyer clicked Buy — fall through to the show action's checkout-bearing
      # product page so the existing ?wanted=true flow handles the redirect.
      return if params[:wanted] == "true"
      # ?native=true opens the standard page while custom HTML is live, for example to
      # reach the review replies the custom page does not render.
      return if params[:native] == "true"
      # A review-reminder email links bundle buyers here with the purchase's external id
      # and email digest; the custom page has no review form, so a verified review link
      # falls through to the standard product page instead of failing silently.
      return if use_primary_database { @product.review_link_purchase?(params[:purchase_id], params[:purchase_email_digest]) }

      nonce = SecureHeaders.content_security_policy_script_nonce(request)
      render html: product_custom_html_wrapper_document(@product, nonce:, offer_code: params[:offer_code].presence || params[:code].presence).html_safe, layout: false
    end

    def custom_html_document(custom_html)
      waitlist_open = @product.accepts_waitlist_signups?
      <<~HTML
        <!doctype html>
        <html#{@product.published? ? " data-gumroad-launched" : ""}>
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            #{SANDBOX_COMPAT_SCRIPT}
            #{self.class.pages_tailwind_head}
            #{self.class.tailwind_v3_gradient_compat_head(custom_html)}
          </head>
          <body>
            #{custom_html}
            <script data-cfasync="false">
              document.addEventListener("click", function (e) {
                var target = e.target;
                var buyButton = target && target.closest ? target.closest('[data-gumroad-action="buy"]') : null;
                if (!buyButton) return;
                e.preventDefault();

                var params = {};
                try {
                  params = JSON.parse(buyButton.dataset.gumroadCheckoutParams || "{}");
                } catch (_e) {}

                parent.postMessage({type:"gumroad:checkout",params:params},"*");
              }, true);
            </script>
            #{custom_html_navigation_bridge_script(allowed_hostnames: product_custom_html_store_hostnames(@product))}
            #{BACKGROUND_BRIDGE_SCRIPT}
            #{waitlist_open ? WAITLIST_BRIDGE_SCRIPT : ""}
          </body>
        </html>
      HTML
    end
end
