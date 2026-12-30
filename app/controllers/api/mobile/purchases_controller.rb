# frozen_string_literal: true

class Api::Mobile::PurchasesController < Api::Mobile::BaseController
  before_action { doorkeeper_authorize! :mobile_api }
  before_action :require_confirmed_user
  before_action :fetch_purchase, only: [:purchase_attributes, :archive, :unarchive, :destroy]
  DEFAULT_SEARCH_RESULTS_SIZE = 10
  DEFAULT_PER_PAGE = 100
  MAX_PER_PAGE = 100
  MAX_SEARCH_RESULTS_SIZE = 100

  def index
    purchases = library_owner.purchases.for_mobile_listing
    page = (params[:page] || 1).to_i
    per_page = [[(params[:per_page] || DEFAULT_PER_PAGE).to_i, 1].max, MAX_PER_PAGE].min
    pagination = Pagy.new(count: purchases.count, page: page, limit: per_page)
    purchases_json = purchases_to_json(purchases.page_with_kaminari(page).per(per_page))

    render json: {
      success: true,
      products: purchases_json,
      user_id: library_owner.external_id,
      meta: { pagination: PagyPresenter.new(pagination).metadata }
    }
  end

  def search
    purchases = search_purchases
    page = (params[:page] || 1).to_i
    items = [[(params[:items] || DEFAULT_SEARCH_RESULTS_SIZE).to_i, 1].max, MAX_SEARCH_RESULTS_SIZE].min

    pagination = Pagy.new(count: purchases.count(:all), page: page, limit: items)
    paginated_purchases = purchases.offset((page - 1) * items).limit(items)

    render json: {
      success: true,
      user_id: library_owner.external_id,
      # `product_updates_data` (the creator posts this buyer is entitled to see for each
      # product) is deliberately left out of this response. Deciding that entitlement
      # means, for every product on the page, reading the seller's whole published-post
      # history and re-running the buyer-targeting filters over it. On the slowest
      # production samples of this endpoint that work was 82% of the request
      # (gumroad-private#1412), and it is why buyers with large libraries hit
      # Rack::Timeout here.
      #
      # No client reads it from this response: the app fetches a post only when the buyer
      # opens one, from Api::Mobile::InstallmentsController#show. The two retired native
      # apps did cache the field for offline use, but they read it from #index and from
      # UrlRedirectsController#url_redirect_attributes, which both still return it.
      purchases: purchases_to_json(paginated_purchases, include_product_updates: false),
      sellers: sellers_from_purchases(purchases, paginated_purchases),
      meta: { pagination: PagyPresenter.new(pagination).metadata }
    }
  end

  def purchase_attributes
    render json: { success: true, product: @purchase.json_data_for_mobile }
  end

  def archive
    @purchase.is_archived = true
    @purchase.save!

    render json: {
      success: true,
      product: @purchase.json_data_for_mobile
    }
  end

  def unarchive
    @purchase.is_archived = false
    @purchase.save!

    render json: {
      success: true,
      product: @purchase.json_data_for_mobile
    }
  end

  def destroy
    @purchase.update!(is_deleted_by_buyer: true)

    render json: {
      success: true,
      product: @purchase.json_data_for_mobile
    }
  end

  private
    def library_owner
      impersonated_user || account_holder
    end

    # Same rule as the web library: an unconfirmed account may not see purchases made with its address.
    def require_confirmed_user
      return if library_owner.confirmed?

      render json: { success: false, message: "Please confirm your email address before you can see your purchases." }, status: :forbidden
    end

    def fetch_purchase
      @purchase = library_owner.purchases.find_by_external_id(params[:id])
      render json: { success: false, message: "Could not find purchase" }, status: :not_found if @purchase.nil? || (!@purchase.successful_and_not_reversed? && !@purchase.subscription)
    end

    def purchases_to_json(purchases, include_product_updates: true)
      purchases_array = purchases.to_a
      # Each row serializes `link.as_json(mobile: true)`, which reads
      # `thumbnail_or_cover_url` -> `thumbnail_alive.url`. `for_mobile_listing` loads the
      # Thumbnail row, but not its Active Storage chain: without the one below, the
      # attachment, blob, variant record and variant image were one SELECT per row
      # (GUMROAD-2GQ). Same chain as `DashboardProductsPagePresenter::THUMBNAIL_INCLUDES`.
      ActiveRecord::Associations::Preloader.new(
        records: purchases_array,
        associations: [
          :seller,
          :purchaser,
          :preorder,
          :url_redirect,
          :product_review,
          :refunds,
          { link: {
            user: { avatar_attachment: :blob },
            thumbnail_alive: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
          } },
          { subscription: { true_original_purchase: :product_review } },
          { bundle_purchase: :subscription },
        ]
      ).call
      Purchase.preload_product_updates_data!(purchases_array) if include_product_updates
      url_redirects = purchases_array.filter_map(&:url_redirect)
      UrlRedirect.preload_latest_media_locations!(url_redirects)
      UrlRedirect.preload_alive_product_files!(url_redirects)
      UrlRedirect.preload_download_grants!(url_redirects)
      purchases_array.map { |purchase| purchase.json_data_for_mobile(include_product_updates:) }
    end

    def search_purchases
      purchases = library_owner.purchases.for_mobile_listing

      if params[:q].present?
        query = "%#{ActiveRecord::Base.sanitize_sql_like(params[:q])}%"
        purchases = purchases.left_joins(:link, :seller).where("links.name LIKE :q OR users.name LIKE :q", q: query)
      end

      if params[:seller].present?
        # Resolve the seller filter to concrete ids with a separate query rather
        # than nesting `User.where(...).select(:id)` as a subquery. With the
        # subquery MySQL plans the join seller-first: it walks each seller's
        # sales through index_purchases_on_seller_id_and_chargeback_date and
        # filters for this buyer afterwards, which means a buyer who filters by
        # a large seller pays for a scan of that seller's entire sales history.
        # With literal ids the optimizer can use index_purchases_on_purchaser_id
        # and read only the buyer's own rows. Measured on production: a buyer
        # filtering by a seller with ~311K sales took 1.6s-78s on the subquery
        # plan and 4-11ms with literal ids, and this query shape was what
        # exhausted the 120s request budget in the timeouts on this endpoint.
        seller_ids = User.where(external_id: Array.wrap(params[:seller])).pluck(:id)
        purchases = purchases.where(seller_id: seller_ids)
      end

      if params[:archived].present?
        archived = ActiveModel::Type::Boolean.new.cast(params[:archived])
        purchases = archived ? purchases.is_archived : purchases.not_is_archived
      end

      if params[:purchase_ids].present?
        purchase_ids = Array.wrap(params[:purchase_ids]).filter_map { |id| ObfuscateIds.decrypt(id) }
        purchases = purchases.where(id: purchase_ids.presence || [0])
      end

      case params[:order] || "date-desc"
      when "date-desc" then purchases = purchases.reorder(created_at: :desc, id: :desc)
      when "date-asc" then purchases = purchases.reorder(created_at: :asc, id: :asc)
      end

      purchases
    end

    # Only the sellers on the returned page are built; each keeps its count across the
    # whole result set. The page is already loaded by purchases_to_json when this runs.
    def sellers_from_purchases(purchases, paginated_purchases)
      page_seller_ids = paginated_purchases.map(&:seller_id).uniq
      seller_counts = purchases.where(seller_id: page_seller_ids).group(:seller_id).count
      sellers = User.where(id: seller_counts.keys).index_by(&:id)
      seller_counts.map do |seller_id, count|
        seller = sellers[seller_id]
        next if seller.nil?

        {
          id: seller.external_id,
          name: seller.name,
          purchases_count: count
        }
      end.compact
    end
end
