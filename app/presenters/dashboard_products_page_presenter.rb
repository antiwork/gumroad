# frozen_string_literal: true

class DashboardProductsPagePresenter
  include Product::Caching
  include ProductPagination
  include ActionView::Helpers::NumberHelper
  include ActionView::Helpers::TextHelper
  include Rails.application.routes.url_helpers

  PER_PAGE = 50
  # Deep ActiveStorage chain for rendering each row's thumbnail. Kept OUT of the
  # paginated relation: `includes` turns it into ~11 LEFT JOINs on the literal,
  # so pagy's DISTINCT/ORDER BY over a seller's full catalogue fans out and can
  # take tens of seconds (GUMROAD-1AS). Preload it only for the returned page.
  THUMBNAIL_INCLUDES = [
    thumbnail: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
    thumbnail_alive: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
  ].freeze
  # Everything a row's price fields read off a product: `price_formatted_including_rental_verbose`
  # walks `alive_prices` and, through `lowest_variant_price_difference_cents`, the SKUs and the
  # alive variant categories with their variants; a membership's price reads the tiers and their
  # prices. Loaded for the whole page, each read takes the in-memory branch that
  # `Product::Prices#preloaded_options` and `preloaded_membership_tiers_with_prices` already have;
  # without it every row paid its own SELECT for the same handful of rows (GUMROAD-2E7). Like the
  # thumbnails, these are loaded after pagination and never joined into the paginated relation.
  ROW_INCLUDES = [
    :alive_prices,
    :skus_alive,
    { variant_categories_alive: :alive_variants },
    { tiers: :alive_prices },
  ].freeze

  STATUS_FILTERS = %w[published unpublished].freeze

  attr_reader :products_sort, :memberships_sort, :query

  def initialize(pundit_user:, archived: false, products_page: 1, memberships_page: 1, products_sort: nil, memberships_sort: nil, query: nil, status: nil, tag: nil)
    @pundit_user = pundit_user
    @archived = archived
    @products_page = products_page
    @memberships_page = memberships_page
    @products_sort = products_sort
    @memberships_sort = memberships_sort
    @query = query
    @status = status
    @tag = tag
  end

  def empty?
    return nil unless archived?
    products_table_props[:products].empty? && memberships_table_props[:memberships].empty?
  end

  def page_props
    presenter = self
    props = {
      query:,
      has_products: -> { presenter.send(:base_props)[:has_products] },
      can_create_product: -> { presenter.send(:base_props)[:can_create_product] },
      tag_filter_enabled: tag_filter_enabled?,
      tag: tag_filter,
      piracy_reports_tab_visible: -> { Pundit.policy!(presenter.send(:pundit_user), PiracyReport).tab? },
      products_data: InertiaRails.defer(group: "data") do
        {
          products: presenter.products_table_props[:products],
          pagination: presenter.products_table_props[:products_pagination],
          sort: presenter.products_sort,
        }
      end,
      memberships_data: InertiaRails.defer(group: "data") do
        {
          memberships: presenter.memberships_table_props[:memberships],
          pagination: presenter.memberships_table_props[:memberships_pagination],
          sort: presenter.memberships_sort,
        }
      end,
    }

    if archived?
      props
    else
      props.merge(
        archived_products_count: -> { presenter.send(:base_props)[:archived_products_count] },
        status_filter_enabled: status_filter_enabled?,
        status: status_filter,
      )
    end
  end

  def memberships_table_props
    @memberships_table_props ||= begin
      memberships_pagination, memberships = paginated_memberships

      {
        memberships: memberships_data(memberships),
        memberships_pagination:,
      }
    end
  end

  def products_table_props
    @products_table_props ||= begin
      products_pagination, products = paginated_products

      {
        products: products_data(products),
        products_pagination:,
      }
    end
  end

  def product_props(product)
    product_base_data(product, pundit_user:)
  end

  private
    attr_reader :pundit_user, :products_page, :memberships_page

    def archived? = @archived

    # Every archived product is unpublished, so the Archived tab has nothing to filter.
    def status_filter_enabled?
      !archived? && Feature.active?(:products_status_filter, seller)
    end

    def show_tags?
      return @show_tags if defined?(@show_tags)
      @show_tags = Feature.active?(:products_dashboard_tags, seller)
    end

    # The filter is reached by clicking a tag in a row, so it needs the tags to be on show.
    def tag_filter_enabled?
      show_tags? && Feature.active?(:products_tag_filter, seller)
    end

    def tag_filter
      Tag.normalize_name(@tag).presence if tag_filter_enabled?
    end

    # A subquery, not a join, so the paginated relation stays free of extra rows and columns.
    # Without the hint MySQL rewrites it to a semijoin that starts from the tag and reads every
    # seller's products with it, which takes over 10 seconds for a popular tag.
    def filter_by_tag(products)
      return products if tag_filter.nil?
      taggings = ProductTagging.has_tag_name(tag_filter).where("product_taggings.product_id = links.id")
      products.where(taggings.optimizer_hints("NO_SEMIJOIN()").arel.exists)
    end

    def status_filter
      @status if status_filter_enabled? && STATUS_FILTERS.include?(@status)
    end

    # Same rule as Product::PublicationStatus. A pre-order can be bought, so it counts as published.
    def filter_by_status(products)
      case status_filter
      when "published"
        products.where("(links.draft IS NULL OR links.draft = ?) AND links.purchase_disabled_at IS NULL", false)
      when "unpublished"
        products.where("links.draft = ? OR links.purchase_disabled_at IS NOT NULL", true)
      else
        products
      end
    end

    def base_props
      @base_props ||= if archived?
        {
          has_products: seller.products.archived.exists?,
          can_create_product: Pundit.policy!(@pundit_user, Link).create?
        }
      else
        {
          has_products: seller.products.visible.not_archived.exists?,
          archived_products_count: seller.archived_products_count,
          can_create_product: Pundit.policy!(@pundit_user, Link).create?,
        }
      end
    end

    def seller
      pundit_user.seller
    end

    def paginated_memberships
      memberships = seller.products.membership.visible
      memberships = archived? ? memberships.archived : memberships.not_archived
      memberships = memberships.where("name like ?", "%#{query}%") if query.present?
      memberships = filter_by_status(memberships)
      memberships = filter_by_tag(memberships)

      pagination, memberships = sort_and_paginate_products(
        key: memberships_sort&.dig(:key),
        direction: memberships_sort&.dig(:direction),
        page: memberships_page,
        collection: memberships,
        per_page: PER_PAGE,
        user_id: seller.id
      )
      # Loaded after pagination for the page rows only, exactly as the products table does: a
      # membership row reads the same price and option associations.
      preload_rows(memberships)
      [pagination, memberships]
    end

    def paginated_products
      products = seller.products.non_membership.visible
      products = archived? ? products.archived : products.not_archived
      products = products.where("links.name like ?", "%#{query}%") if query.present?
      products = filter_by_status(products)
      products = filter_by_tag(products)

      pagination, products = sort_and_paginate_products(
        key: products_sort&.dig(:key),
        direction: products_sort&.dig(:direction),
        page: products_page,
        collection: products,
        per_page: PER_PAGE,
        user_id: seller.id
      )
      # Paginate lean (no thumbnail or price JOINs), then load the row reads only for the page rows.
      preload_rows(products)
      [pagination, products]
    end

    def preload_rows(products)
      ActiveRecord::Associations::Preloader.new(records: products, associations: [*ROW_INCLUDES, *THUMBNAIL_INCLUDES, *(:tags if show_tags?)]).call
    end

    def memberships_data(memberships)
      Product::Caching.dashboard_collection_data(memberships, cache: true) do |membership|
        product_base_data(membership, pundit_user:)
      end
    end

    def products_data(products)
      product_ids = products.map(&:id)
      # Both roll-ups cover the whole page, so a page of products costs two queries rather than two
      # per row. Only a product with a build has play sessions, and it shows a zero when there are
      # none; without a build the keys are absent and the table shows nothing.
      play_sessions = ProductBuildPlaySession.stats_by_product(product_ids)
      products_with_builds = ProductBuild.where(product_id: product_ids).group(:product_id).count

      Product::Caching.dashboard_collection_data(products, cache: true) do |product|
        data = product_base_data(product, pundit_user:)
        stats = play_sessions[product.id]
        next data unless products_with_builds.key?(product.id)

        data.merge(
          "play_sessions_count" => stats ? stats[:count] : 0,
          "average_play_session_seconds" => stats&.fetch(:average_seconds),
        )
      end
    end

    def product_base_data(product, pundit_user:)
      data = {
        "id" => product.id,
        "edit_url" => edit_link_path(product),
        "is_duplicating" => product.is_duplicating?,
        "is_unpublished" => product.draft? || product.purchase_disabled_at?,
        "name" => product.name,
        "permalink" => product.unique_permalink,
        "price_formatted" => product.price_formatted_including_rental_verbose,
        "revenue" => product.total_usd_cents,
        "status" => product.publication_status,
        "thumbnail" => product.thumbnail&.alive&.as_json,
        "display_price_cents" => product.display_price_cents,
        "url" => product.long_url,
        "url_without_protocol" => product.long_url(include_protocol: false),
        "has_duration" => product.duration_in_months.present?,
        "can_edit" => Pundit.policy!(pundit_user, product).edit?,
        "can_destroy" => Pundit.policy!(pundit_user, product).destroy?,
        "can_duplicate" => Pundit.policy!(pundit_user, [:product_duplicates, product]).create?,
        "can_archive" => Pundit.policy!(pundit_user, [:products, :archived, product]).create?,
        "can_unarchive" => Pundit.policy!(pundit_user, [:products, :archived, product]).destroy?,
        "can_report_piracy" => Pundit.policy!(pundit_user, PiracyReport).new?,
      }
      data["tags"] = product.tags.map(&:name) if show_tags?
      data
    end
end
