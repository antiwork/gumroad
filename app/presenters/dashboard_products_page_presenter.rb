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

  attr_reader :products_sort, :memberships_sort, :query

  def initialize(pundit_user:, archived: false, products_page: 1, memberships_page: 1, products_sort: nil, memberships_sort: nil, query: nil)
    @pundit_user = pundit_user
    @archived = archived
    @products_page = products_page
    @memberships_page = memberships_page
    @products_sort = products_sort
    @memberships_sort = memberships_sort
    @query = query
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
      props.merge(archived_products_count: -> { presenter.send(:base_props)[:archived_products_count] })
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

      sort_and_paginate_products(
        key: memberships_sort&.dig(:key),
        direction: memberships_sort&.dig(:direction),
        page: memberships_page,
        collection: memberships,
        per_page: PER_PAGE,
        user_id: seller.id
      )
    end

    def paginated_products
      products = seller.products.non_membership.visible
      products = archived? ? products.archived : products.not_archived
      products = products.where("links.name like ?", "%#{query}%") if query.present?

      pagination, products = sort_and_paginate_products(
        key: products_sort&.dig(:key),
        direction: products_sort&.dig(:direction),
        page: products_page,
        collection: products,
        per_page: PER_PAGE,
        user_id: seller.id
      )
      # Paginate lean (no thumbnail JOINs), then load thumbnails only for the page rows.
      ActiveRecord::Associations::Preloader.new(records: products, associations: THUMBNAIL_INCLUDES).call
      [pagination, products]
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
      {
        "id" => product.id,
        "edit_url" => edit_link_path(product),
        "is_duplicating" => product.is_duplicating?,
        "is_unpublished" => product.draft? || product.purchase_disabled_at?,
        "name" => product.name,
        "permalink" => product.unique_permalink,
        "price_formatted" => product.price_formatted_including_rental_verbose,
        "revenue" => product.total_usd_cents,
        "status" => product_status(product),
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
    end

    def product_status(product)
      if product.draft? || product.purchase_disabled_at?
        "unpublished"
      elsif product.is_in_preorder_state?
        "preorder"
      else
        "published"
      end
    end
end
