# frozen_string_literal: true

class DiscoverController < ApplicationController
  RECOMMENDED_PRODUCTS_COUNT = 8
  INITIAL_PRODUCTS_COUNT = 36
  ROOT_HEADING = "Discover digital products from independent creators"

  include ActionView::Helpers::NumberHelper, RecommendationType, CreateDiscoverSearch,
          DiscoverCuratedProducts, SearchProducts, AffiliateCookie

  layout "inertia", only: [:index]

  self.buyer_currency_footer_actions = %w[index].freeze

  before_action :set_affiliate_cookie, only: [:index]

  def index
    if autocomplete_only_request?
      create_discover_search!(query: params[:query], autocomplete: true) if params[:query].present?
      return render inertia: "Discover/Index", props: {
        autocomplete_results: autocomplete_results_data
      }
    end

    format_search_params!

    # The deferred fetch after every page load re-enters this action. Skip the search, the cards
    # and the DiscoverSearch write, and send no meta: Inertia merges partial props into the page,
    # so the before_action defaults would overwrite the full load's canonical and JSON-LD tags.
    if deferred_props_only_request?
      inertia_meta.clear
      return render inertia: "Discover/Index", props: deferred_props
    end

    if params[:sort].blank? && curated_products.present?
      params[:sort] = ProductSortKey::CURATED
      params[:curated_product_ids] = (curated_products[RECOMMENDED_PRODUCTS_COUNT..] || []).map { _1.product.id }
    end

    if !show_curated_products? && params.except(:controller, :action, :format, :taxonomy).blank?
      params[:from] = RECOMMENDED_PRODUCTS_COUNT + 1
    end

    if taxonomy
      params[:taxonomy_id] = taxonomy.id
      params[:include_taxonomy_descendants] = true
    end

    params[:include_rated_as_adult] = logged_in_user&.show_nsfw_products?
    params[:size] = INITIAL_PRODUCTS_COUNT

    search_results = search_products(params)
    products = search_results[:products].includes(ProductPresenter::ASSOCIATIONS_FOR_CARD).to_a
    prepare_search_seo(products:)
    search_results[:products] = products.map do |product|
      ProductPresenter.card_for_web(
        product:,
        request:,
        recommended_by: RecommendationType::GUMROAD_SEARCH_RECOMMENDATION,
        target: Product::Layout::DISCOVER,
        compute_description: false,
        query: params[:query],
        offer_code: params[:offer_code]
      )
    end

    create_discover_search!(query: params[:query], taxonomy: @taxonomy) if is_searching?

    prepare_discover_page(search_results:)
    prepare_category_seo(search_results:)

    curated_product_ids = curated_products.map { _1.product.external_id }
    render inertia: "Discover/Index", props: {
      search_results:,
      currency_code: logged_in_user&.currency_type || "usd",
      taxonomies_for_nav:,
      curated_product_ids:,
      search_offset: params[:from] || 0,
      show_black_friday_hero: -> { black_friday_feature_active? },
      is_black_friday_page: params[:offer_code] == SearchProducts::BLACK_FRIDAY_CODE,
      black_friday_offer_code: SearchProducts::BLACK_FRIDAY_CODE,
      black_friday_stats: -> { black_friday_feature_active? ? BlackFridayStatsService.fetch_stats : nil },
      # Sent on every page, not only /3d: the category can change without a full page load.
      sell_3d_url: Feature.active?(:sell_3d_page, logged_in_user) ? sell_3d_url(host: UrlService.root_domain_with_protocol) : nil,
      **deferred_props,
    }
  end

  private
    def deferred_props
      {
        recommended_products: InertiaRails.defer { recommendations },
        recommended_wishlists: InertiaRails.defer { recommended_wishlists_data },
        recently_viewed: InertiaRails.defer { recently_viewed_data },
      }
    end

    # A partial reload for another component is served as a full visit, so it must not
    # take the short path.
    def deferred_props_only_request?
      return false unless request.headers["X-Inertia-Partial-Component"] == "Discover/Index"

      requested = request.headers["X-Inertia-Partial-Data"].to_s.split(",")
      requested.any? && (requested - deferred_props.keys.map(&:to_s)).empty?
    end

    def recently_viewed_data
      return nil if params[:offer_code].present?
      return nil if logged_in_user.blank? && cookies[:_gumroad_guid].blank?

      # Experiment mode is keyed on the percentage-of-actors gate specifically, not on Flipper's
      # broader :conditional state — an actor-only QA enable or a group gate must behave like a
      # plain flag (row for enabled actors, zero lookup/log cost for everyone else). During a
      # partial ramp BOTH arms run the view lookup, because "has view history" must mean the
      # same thing in each arm for the exposure log to give a fair denominator; only the
      # treatment arm renders the row. At 0% and 100% there is no control arm to log.
      ramp_percentage = Flipper[:discover_recently_viewed].percentage_of_actors_value
      treatment = Feature.active?(:discover_recently_viewed, recently_viewed_actor)
      mid_ramp = ramp_percentage > 0 && ramp_percentage < 100
      return nil if !treatment && !mid_ramp

      props = Discover::RecentlyViewedPresenter.new(
        user: logged_in_user,
        browser_guid: cookies[:_gumroad_guid],
        request:,
        include_rated_as_adult: logged_in_user&.show_nsfw_products? || false
      ).props

      log_recently_viewed_exposure(treatment:, has_history: props.present?) if mid_ramp

      treatment ? props : nil
    end

    # Logged-out visitors need an actor too: Flipper's percentage-of-actors gate never enables
    # for a nil actor, which would leave anonymous traffic (most of Discover) permanently in
    # control and unmeasurable.
    def recently_viewed_actor
      logged_in_user || Flipper::Actor.new("browser_guid:#{cookies[:_gumroad_guid]}")
    end

    def log_recently_viewed_exposure(treatment:, has_history:)
      Rails.logger.info(
        {
          event: "discover_recently_viewed_exposure",
          arm: treatment ? "treatment" : "control",
          has_history:,
          user_id: logged_in_user&.id,
          browser_guid_hash: logged_in_user ? nil : Discover::RecentlyViewedPresenter.anonymous_key(cookies[:_gumroad_guid]),
        }.to_json,
      )
    end

    def recommendations
      # Don't show any recommended/featured products when offer codes are present
      return [] if params[:offer_code].present?

      if show_curated_products?
        curated_products.take(RECOMMENDED_PRODUCTS_COUNT).map do |product_info|
          ProductPresenter.card_for_web(
            product: product_info.product,
            request:,
            recommended_by: product_info.recommended_by,
            target: product_info.target,
            recommender_model_name: product_info.recommender_model_name,
            affiliate_id: product_info.affiliate_id,
            description_max_length: ProductPresenter::Card::FEATURED_DESCRIPTION_MAX_LENGTH,
          )
        end
      else
        products = if taxonomy.present?
          search_params = { size: RECOMMENDED_PRODUCTS_COUNT, taxonomy_id: taxonomy.id, include_taxonomy_descendants: true }
          search_products(search_params)[:products].includes(ProductPresenter::ASSOCIATIONS_FOR_CARD)
        else
          all_top_products = Rails.cache.fetch("discover_all_top_products", expires_in: 1.day) do
            products = []
            Taxonomy.roots.each do |top_taxonomy|
              search_params = { size: RECOMMENDED_PRODUCTS_COUNT, taxonomy_id: top_taxonomy.id, include_taxonomy_descendants: true }
              top_products = search_products(search_params)[:products].includes(ProductPresenter::ASSOCIATIONS_FOR_CARD)
              products.concat(top_products)
            end
            products
          end

          all_top_products.sample(RECOMMENDED_PRODUCTS_COUNT)
        end

        products.map do |product|
          ProductPresenter.card_for_web(
            product:,
            request:,
            recommended_by: RecommendationType::GUMROAD_DISCOVER_RECOMMENDATION,
            target: Product::Layout::DISCOVER,
            description_max_length: ProductPresenter::Card::FEATURED_DESCRIPTION_MAX_LENGTH,
          )
        end
      end
    end

    def show_curated_products?
      return false if params[:offer_code].present?
      !taxonomy && curated_products.any?
    end

    def is_searching?
      params.values_at(:query, :tags, :category, :offer_code, :taxonomy_attribute_filters).any?(&:present?) ||
        (params[:taxonomy].present? && params.values_at(:sort, :min_price, :max_price, :rating, :filetypes).any?(&:present?))
    end

    def taxonomy
      @taxonomy ||= Taxonomy.find_by_path(params[:taxonomy].split("/")) if params[:taxonomy].present?
    end

    def prepare_discover_page(search_results:)
      set_meta_tag(tag_name: "base", target: "_parent") unless user_signed_in?

      title_parts = []
      if params[:query].present?
        title_parts << "Search results for \"#{params[:query]}\""
      elsif params[:tags].present? && !params[:taxonomy].present?
        presenter = Discover::TagPageMetaPresenter.new(params[:tags], search_results[:total])
        title_parts << presenter.title
      elsif params[:tags].present?
        tags = params[:tags].is_a?(Array) ? params[:tags] : params[:tags].split(",")
        title_parts << tags.map { |tag| tag.strip.gsub(/[-\s]+/, " ") }.join(", ")
      end
      if params[:taxonomy].present?
        labels = params[:taxonomy].split("/").map { |slug| Discover::TaxonomyPresenter::TAXONOMY_LABELS[slug] || slug }
        title_parts << labels.join(" » ")
      end
      title = if title_parts.empty?
        "Discover digital products from independent creators | Gumroad"
      else
        (title_parts + ["Gumroad"]).join(" | ")
      end
      set_meta_tag(title:)
      set_meta_tag(property: "og:title", content: title)
      set_meta_tag(property: "og:type", content: "website")
      set_meta_tag(property: "og:site_name", content: "Gumroad")
      set_meta_tag(tag_name: "link", rel: "canonical", href: Discover::CanonicalUrlPresenter.canonical_url(params), head_key: "canonical")

      # Taxonomy + tags pages self-canonicalize with their tags, so they get the tag copy too.
      if !params[:query].present? && params[:tags].present?
        presenter = Discover::TagPageMetaPresenter.new(params[:tags], search_results[:total])
        set_meta_tag(name: "description", content: presenter.meta_description)
        set_meta_tag(property: "og:description", content: presenter.meta_description)
      else
        description = "Browse over 1.6 million free and premium digital products in education, tech, design, and more categories from Gumroad creators and online entrepreneurs."
        set_meta_tag(name: "description", content: description)
        set_meta_tag(property: "og:description", content: description)
      end
    end

    # Category/subcategory pages (taxonomy path with at most a `from` offset) are landing
    # pages for organic search, so they get a dedicated title/description plus BreadcrumbList
    # and ItemList JSON-LD in the server-rendered head. Any other raw query param (sort,
    # rating, query, tags, ...) means a filtered variant whose canonical self-references with
    # those params — SEO treatment there would spawn duplicate titles, and its search offset
    # follows different rules than the pagination links assume.
    def category_seo_page?
      taxonomy.present? && request.query_parameters.except("from").blank?
    end

    # Search pages are indexed, but their results exist only in the Inertia payload.
    def prepare_search_seo(products:)
      return if params[:query].blank?

      @discover_seo_heading = "Search results for \"#{params[:query]}\""
      @discover_result_links = products.map { |product| { label: product.name, href: product.long_url } }
    end

    def prepare_category_seo(search_results:)
      if taxonomy.blank? && params.values_at(:query, :tags).all?(&:blank?)
        @discover_category_links = Discover::CategoryPagePresenter.root_category_links
        # Must equal ROOT_HEADING in pages/Discover/Index.tsx, the <h1> the app renders.
        @discover_seo_heading = ROOT_HEADING
        return
      end
      return if taxonomy.blank?

      presenter = Discover::CategoryPagePresenter.new(taxonomy_path: params[:taxonomy], taxonomy:, search_results:)
      # The app renders the trail as the <h1> on filtered category pages too.
      @discover_seo_heading = presenter.heading
      return unless category_seo_page?

      set_meta_tag(title: presenter.title)
      set_meta_tag(property: "og:title", content: presenter.title)
      set_meta_tag(name: "description", content: presenter.meta_description)
      set_meta_tag(property: "og:description", content: presenter.meta_description)

      set_meta_tag(tag_name: "script", type: "application/ld+json", inner_content: presenter.breadcrumb_list_json_ld, head_key: "breadcrumb-list-json-ld")
      item_list = presenter.item_list_json_ld
      set_meta_tag(tag_name: "script", type: "application/ld+json", inner_content: item_list, head_key: "item-list-json-ld") if item_list

      @discover_category_links = presenter.subcategory_links
      @discover_pagination_links = pagination_links(search_results:)
      @discover_seo_description = presenter.meta_description
    end

    # params[:from] (not the raw request query param) is the actual ES offset behind
    # search_results — index mutates it to RECOMMENDED_PRODUCTS_COUNT + 1 on the canonical
    # first page to skip products already shown in the recommendations strip, so pagination
    # math has to agree with that offset or "Next" repeats the recommended-strip products.
    # `from` is 1-indexed (search_options subtracts 1), so a missing/zero param means the
    # page starts at result 1. A "Previous" landing at or before the canonical first page's
    # offset links the bare category URL instead of a `?from=` twin of it; the bare first
    # page itself gets no self-referencing "Previous" at all.
    #
    # Beyond MAX_RESULT_WINDOW, search_options clamps the ES `from` — so an unbounded
    # requested `from` and the max clamped `from` return the same terminal slice.
    # effective_offset mirrors that clamp so pagination always describes what search_results
    # actually served, and Next stops once we're already at the terminal slice (an unbounded
    # crawl would otherwise keep generating distinct URLs for the same final page forever).
    def pagination_links(search_results:)
      offset = [params[:from].to_i, 1].max
      max_offset = Link::MAX_RESULT_WINDOW - INITIAL_PRODUCTS_COUNT + 1
      effective_offset = [offset, max_offset].min
      first_page = request.query_parameters["from"].blank?
      previous_from = effective_offset - INITIAL_PRODUCTS_COUNT
      previous_from = nil if previous_from <= RECOMMENDED_PRODUCTS_COUNT + 1
      links = []
      links << { label: "Previous page", href: UrlService.discover_full_path("/#{params[:taxonomy]}", { from: previous_from }.compact) } unless first_page
      links << { label: "Next page", href: UrlService.discover_full_path("/#{params[:taxonomy]}", from: effective_offset + INITIAL_PRODUCTS_COUNT) } if effective_offset < max_offset && search_results[:total].to_i >= effective_offset + INITIAL_PRODUCTS_COUNT
      links
    end

    def black_friday_feature_active?
      Feature.active?(:offer_codes_search) || (params[:feature_key].present? && ActiveSupport::SecurityUtils.secure_compare(params[:feature_key].to_s, ENV["SECRET_FEATURE_KEY"].to_s))
    end

    def recommended_wishlists_data
      wishlists = RecommendedWishlistsService.fetch(
        limit: 4,
        current_seller:,
        curated_product_ids: curated_products.map { _1.product.id },
        taxonomy_id: taxonomy&.id
      )

      WishlistPresenter.cards_props(
        wishlists:,
        pundit_user:,
        layout: Product::Layout::DISCOVER,
        recommended_by: RecommendationType::GUMROAD_DISCOVER_WISHLIST_RECOMMENDATION,
      )
    end

    def autocomplete_only_request?
      request.headers["X-Inertia-Partial-Data"] == "autocomplete_results"
    end

    def autocomplete_results_data
      Discover::AutocompletePresenter.new(
        query: params[:query],
        user: logged_in_user,
        browser_guid: cookies[:_gumroad_guid]
      ).props
    end
end
