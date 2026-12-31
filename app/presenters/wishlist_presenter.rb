# frozen_string_literal: true

class WishlistPresenter
  include Rails.application.routes.url_helpers
  include Pagy::Backend

  attr_reader :wishlist

  PER_PAGE = 20
  private_constant :PER_PAGE

  def initialize(wishlist:)
    @wishlist = wishlist
  end

  def self.library_props(wishlists:, is_wishlist_creator: true)
    counts = wishlists.joins(:alive_wishlist_products).group("wishlists.id").count
    # Every row reads `wishlist.user` (`subdomain_with_protocol` in the url, and the creator's
    # name, profile url and avatar when the list is someone else's), and `User#avatar_url` opens
    # with `avatar.attached?` and then reads the blob's variant records, so without this each row
    # costs a `users` query, an `active_storage_attachments` query and a variant-record lookup.
    # This is the tree `User.with_attached_avatar` loads, spelled out for the relation the
    # presenter maps: it is the wishlists that carry the user, not a users relation.
    # `group("wishlists.id").count` above needs the relation ungrouped and unjoined, so this is
    # applied here rather than at the caller.
    wishlists = wishlists.includes(user: { avatar_attachment: { blob: { variant_records: { image_attachment: :blob } } } })
    wishlists.map do |wishlist|
      new(wishlist:).library_props(product_count: counts[wishlist.id] || 0, is_wishlist_creator:)
    end
  end

  def self.cards_props(wishlists:, pundit_user:, layout: nil, recommended_by: nil)
    following_wishlists = pundit_user&.seller ? WishlistFollower.alive.where(follower_user: pundit_user.seller, wishlist_id: wishlists.map(&:id)).pluck(:wishlist_id) : []
    wishlists.includes(ASSOCIATIONS_FOR_CARD).map do |wishlist|
      new(wishlist:).card_props(pundit_user:, following: following_wishlists.include?(wishlist.id), layout:, recommended_by:)
    end
  end

  def public_items(request:, pundit_user:, recommended_by: nil, page: 1)
    paginated_public_items(request:, pundit_user:, recommended_by:, page:)
  end

  def library_props(product_count:, is_wishlist_creator: true)
    {
      id: wishlist.external_id,
      name: wishlist.name,
      url: wishlist_url(wishlist.url_slug, host: wishlist.user.subdomain_with_protocol),
      product_count:,
      creator: is_wishlist_creator ? nil : {
        name: wishlist.user.name_or_username,
        profile_url: wishlist.user.profile_url,
        avatar_url: wishlist.user.avatar_url
      },
      discover_opted_out: (wishlist.discover_opted_out? if is_wishlist_creator),
    }
  end

  def listing_props(product: nil)
    {
      id: wishlist.external_id,
      name: wishlist.name
    }.merge(product ? selections_in_wishlist_props(product:) : {})
  end

  def public_props(request:, pundit_user:, recommended_by: nil, layout: nil, taxonomies_for_nav: nil)
    items_with_pagination = paginated_public_items(request:, pundit_user:, recommended_by:, page: 1)

    props = {
      id: wishlist.external_id,
      name: wishlist.name,
      description: wishlist.description,
      url: Rails.application.routes.url_helpers.wishlist_url(wishlist.url_slug, host: wishlist.user.subdomain_with_protocol),
      user: wishlist.user != pundit_user&.seller ? {
        name: wishlist.user.name_or_username,
        profile_url: wishlist.user.profile_url,
        avatar_url: wishlist.user.avatar_url,
      } : nil,
      following: pundit_user&.seller ? wishlist.followed_by?(pundit_user.seller) : false,
      can_follow: pundit_user&.seller != wishlist.user,
      can_edit: pundit_user&.user ? Pundit.policy!(pundit_user, wishlist).update? : false,
      discover_opted_out: pundit_user&.user && Pundit.policy!(pundit_user, wishlist).update? ? wishlist.discover_opted_out? : nil,
      checkout_enabled: checkout_enabled?(request:, buyer: pundit_user&.user),
    }.merge(items_with_pagination)

    props[:layout] = layout if layout.present?

    if layout == Product::Layout::PROFILE
      props[:creator_profile] = ProfilePresenter.new(pundit_user:, seller: wishlist.user).creator_profile
    elsif layout == Product::Layout::DISCOVER && taxonomies_for_nav
      props[:taxonomies_for_nav] = taxonomies_for_nav
    end

    props
  end

  ASSOCIATIONS_FOR_CARD = [
    :user,
    {
      alive_wishlist_products: {
        # `:user` on the product, not only on the wishlist: the adult filter below
        # reads `product.rated_as_adult?`, which asks the PRODUCT's seller for
        # `all_adult_products`, so without it every card costs one users query per
        # distinct seller on the list.
        product: [:thumbnail_alive, :display_asset_previews, :user]
      }
    }
  ].freeze

  CARD_THUMBNAIL_COUNT = 4
  # How far back from the end of the list the card looks for four products it may
  # show. Ten rows per tile: a list whose whole tail is adult still fills its card
  # from older products without loading a very long list in full.
  CARD_THUMBNAIL_SCAN = CARD_THUMBNAIL_COUNT * 10

  def card_props(pundit_user:, following:, layout: nil, recommended_by: nil)
    thumbnails = card_thumbnail_products(pundit_user:).map { product_thumbnail(_1) }
    thumbnails = [thumbnails.last].compact if thumbnails.size < CARD_THUMBNAIL_COUNT
    {
      id: wishlist.external_id,
      url: wishlist_url(wishlist.url_slug, host: wishlist.user.subdomain_with_protocol, layout:, recommended_by:),
      name: wishlist.name,
      description: wishlist.description,
      seller: UserPresenter.new(user: wishlist.user).author_byline_props,
      thumbnails:,
      product_count: wishlist.alive_wishlist_products.size,
      follower_count: wishlist.follower_count,
      following:,
      can_follow: pundit_user&.seller != wishlist.user,
    }
  end

  private
    def checkout_enabled?(request:, buyer:)
      products = wishlist.alive_wishlist_products.available_to_buy
      products.merge(Link.not_add_on_only).any? ||
        products.merge(Link.add_on_only).preload(product: :user).any? { available_on_its_own?(_1.product, request:, buyer:) }
    end

    def available_on_its_own?(product, request:, buyer:)
      return true unless product.sold_only_as_add_on?

      browser_guid = request&.cookie_jar&.[](:_gumroad_guid) unless request&.env&.[](ApplicationController::MINTED_GUMROAD_GUID_ENV_KEY)
      product.main_product_bought?(buyer:, browser_guid:)
    end

    # The card renders imagery for the last four products on the list. Discover's
    # product grid, directly above or below the strip, already hides adult products
    # from a viewer who has not turned adult content on (`Product::Searchable`
    # filters on `rated_as_adult` unless `include_rated_as_adult`), so the strip
    # uses the same predicate and the two surfaces agree on one definition of adult.
    # Walking backwards instead of taking the last four rows and then filtering
    # keeps a clean product that sits older than an adult one, so a mixed list still
    # fills its card.
    def card_thumbnail_products(pundit_user:)
      products = wishlist.alive_wishlist_products.last(CARD_THUMBNAIL_SCAN).map(&:product)
      return products.last(CARD_THUMBNAIL_COUNT) if card_shows_adult_products?(pundit_user)

      products.reverse.reject { adult_product?(_1) }.first(CARD_THUMBNAIL_COUNT).reverse
    end

    def card_shows_adult_products?(pundit_user)
      pundit_user&.user&.show_nsfw_products? || false
    end

    # `Link#rated_as_adult?` reads the product's seller (`all_adult_products`, plus the
    # seller's name, username and bio keywords) and raises on a product whose seller
    # row is gone, which would take the whole strip down; such a product is never
    # sold, so it is also never worth a tile. Same predicate product search filters on.
    def adult_product?(product)
      product.user.present? && product.rated_as_adult?
    end

    def paginated_public_items(request:, pundit_user:, recommended_by:, page:)
      # `overflow: :empty_page` returns an empty page (with `next: nil`) instead
      # of raising Pagy::OverflowError when the requested page exceeds the total
      # page count. This endpoint is public and the page number comes straight
      # from the query string, so out-of-range pages arrive constantly (stale
      # links, crawlers, wishlists whose products were removed between page
      # loads) and were 500ing instead of returning an empty page.
      pagination, wishlist_products = pagy(wishlist.alive_wishlist_products, page:, limit: PER_PAGE, overflow: :empty_page)

      paginated_products = wishlist_products
        .includes(:variant, product: ProductPresenter::ASSOCIATIONS_FOR_CARD)
        .to_a

      # Preload variant chain for `wishlist_product.variant&.to_option`. Two STI
      # subclasses of `BaseVariant` with different `link` paths:
      #   - `Variant`: delegates `link` through `:variant_category`, so preload
      #     `{ variant_category: :link }` on Variant rows.
      #   - `Sku`: has a direct `belongs_to :link`, so preload `:link` on Sku rows.
      # Passing `variant: :link` on a mixed BaseVariant relation raises
      # `AssociationNotFoundError` on Variant rows (Variant has no `:link`),
      # and `variant: { variant_category: :link }` raises on Sku rows (Sku has
      # no `:variant_category`). Partition by subclass and preload each subset
      # against its real associations.
      variants = paginated_products.map(&:variant).compact
      variant_records = variants.select { |v| v.is_a?(Variant) }
      sku_records     = variants.select { |v| v.is_a?(Sku) }
      if variant_records.any?
        ActiveRecord::Associations::Preloader
          .new(records: variant_records, associations: [{ variant_category: :link }, :alive_prices])
          .call
      end
      if sku_records.any?
        ActiveRecord::Associations::Preloader
          .new(records: sku_records, associations: :link)
          .call
      end

      paginated_products = paginated_products.map do |wishlist_product|
        public_item_props(
          wishlist_product:,
          request:,
          pundit_user:,
          recommended_by:
        )
      end

      {
        items: paginated_products,
        pagination: PagyPresenter.new(pagination).metadata,
      }
    end

    def product_thumbnail(product)
      { url: product.thumbnail_or_cover_url, native_type: product.native_type }
    end

    def selections_in_wishlist_props(product:)
      {
        selections_in_wishlist: wishlist.alive_wishlist_products.filter_map do |wishlist_product|
          if wishlist_product.product_id == product.id
            {
              variant_id: (ObfuscateIds.encrypt(wishlist_product.variant_id) if wishlist_product.variant_id),
              recurrence: wishlist_product.recurrence,
              rent: wishlist_product.rent,
              quantity: wishlist_product.quantity
            }
          end
        end
      }
    end

    def public_item_props(wishlist_product:, request:, pundit_user:, recommended_by:)
      {
        id: wishlist_product.external_id,
        product: ProductPresenter.card_for_web(
          product: wishlist_product.product,
          request:,
          recommended_by: recommended_by || RecommendationType::WISHLIST_RECOMMENDATION,
          affiliate_id: wishlist.user.global_affiliate&.external_id_numeric&.to_s,
        ),
        # A version the seller deleted keeps its name on the card, so the owner can see what went
        # away, but nothing that costs money stays reachable for it: Add to cart and Gift both go
        # through `cart_item`, which substitutes the first option still in stock when the named one
        # is gone.
        option: wishlist_product.variant&.to_option,
        variant_unavailable: !wishlist_product.variant_available?,
        recurrence: wishlist_product.recurrence,
        quantity: wishlist_product.quantity,
        rent: wishlist_product.rent,
        created_at: wishlist_product.created_at,
        purchasable: wishlist_product.product.alive? && wishlist_product.product.published? && wishlist_product.variant_available? &&
          available_on_its_own?(wishlist_product.product, request:, buyer: pundit_user&.user),
        giftable: wishlist_product.product.can_gift? && !wishlist_product.product.sold_only_as_add_on? &&
          wishlist_product.variant_available? && wishlist.user != pundit_user&.seller,
      }
    end
end
