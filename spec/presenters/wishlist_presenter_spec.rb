# frozen_string_literal: true

require "spec_helper"

describe WishlistPresenter do
  include Rails.application.routes.url_helpers

  describe ".library_props" do
    let(:wishlist1) { create(:wishlist, name: "My Wishlist 1", user: create(:user, name: "Wishlist 1 User"), discover_opted_out: true) }
    let(:wishlist2) { create(:wishlist, name: "My Wishlist 2") }

    it "loads every followed wishlist's creator and avatar in a fixed number of queries" do
      row_queries = /FROM `(users|active_storage_attachments|active_storage_blobs)`/
      create(:wishlist, user: create(:user, :with_avatar))
      one_wishlist = count_queries(matching: row_queries) { described_class.library_props(wishlists: Wishlist.all, is_wishlist_creator: false) }

      2.times { create(:wishlist, user: create(:user, :with_avatar)) }

      expect(count_queries(matching: row_queries) { described_class.library_props(wishlists: Wishlist.all, is_wishlist_creator: false) }).to eq(one_wishlist)
    end

    before do
      create(:wishlist_product, wishlist: wishlist1)
      create(:wishlist_product, wishlist: wishlist1)

      create(:wishlist_product, wishlist: wishlist2)
    end

    it "returns the correct props for creator" do
      expect(described_class.library_props(wishlists: Wishlist.all)).to eq(
        [
          {
            id: wishlist1.external_id,
            name: wishlist1.name,
            url: wishlist_url(wishlist1.url_slug, host: wishlist1.user.subdomain_with_protocol),
            product_count: 2,
            creator: nil,
            discover_opted_out: true,
          },
          {
            id: wishlist2.external_id,
            name: wishlist2.name,
            url: wishlist_url(wishlist2.url_slug, host: wishlist2.user.subdomain_with_protocol),
            product_count: 1,
            creator: nil,
            discover_opted_out: false,
          }
        ]
      )
    end

    it "returns the correct props for non-creator" do
      expect(described_class.library_props(wishlists: Wishlist.all, is_wishlist_creator: false)).to eq(
        [
          {
            id: wishlist1.external_id,
            name: wishlist1.name,
            url: wishlist_url(wishlist1.url_slug, host: wishlist1.user.subdomain_with_protocol),
            product_count: 2,
            creator: {
              name: wishlist1.user.name_or_username,
              profile_url: wishlist1.user.profile_url,
              avatar_url: wishlist1.user.avatar_url
            },
            discover_opted_out: nil,
          },
          {
            id: wishlist2.external_id,
            name: wishlist2.name,
            url: wishlist_url(wishlist2.url_slug, host: wishlist2.user.subdomain_with_protocol),
            product_count: 1,
            creator: {
              name: wishlist2.user.name_or_username,
              profile_url: wishlist2.user.profile_url,
              avatar_url: wishlist2.user.avatar_url
            },
            discover_opted_out: nil,
          }
        ]
      )
    end
  end

  describe ".cards_props" do
    let(:wishlist1) { create(:wishlist, name: "My Wishlist 1", user: create(:user, name: "Wishlist 1 User")) }
    let(:wishlist2) { create(:wishlist, name: "My Wishlist 2") }
    let(:pundit_user) { SellerContext.logged_out }

    before do
      create_list(:wishlist_follower, 2, wishlist: wishlist1)
    end

    it "returns the correct props" do
      expect(described_class.cards_props(wishlists: Wishlist.where(id: [wishlist1.id, wishlist2.id]), pundit_user:)).to eq(
        [
          described_class.new(wishlist: wishlist1).card_props(pundit_user:, following: false),
          described_class.new(wishlist: wishlist2).card_props(pundit_user:, following: false),
        ]
      )
    end

    context "when the user is following the wishlist" do
      let(:user) { create(:user) }
      let(:pundit_user) { SellerContext.new(user:, seller: user) }

      before do
        create(:wishlist_follower, wishlist: wishlist1, follower_user: user)
      end

      it "returns true for following" do
        expect(described_class.cards_props(wishlists: Wishlist.where(id: wishlist1.id), pundit_user:).sole[:following]).to eq(true)
      end
    end
  end

  describe "#listing_props" do
    let(:wishlist) { create(:wishlist, name: "My Wishlist") }

    it "returns the correct props" do
      expect(described_class.new(wishlist: wishlist).listing_props).to eq(
        id: wishlist.external_id,
        name: wishlist.name
      )
    end

    context "when given a product" do
      let(:product) { create(:product) }

      it "returns whether the product is in the wishlist" do
        expect(described_class.new(wishlist:).listing_props(product:)).to eq(
          id: wishlist.external_id,
          name: wishlist.name,
          selections_in_wishlist: []
        )

        create(:wishlist_product, wishlist:, product:)
        wishlist.reload

        expect(described_class.new(wishlist:).listing_props(product:)).to eq(
          id: wishlist.external_id,
          name: wishlist.name,
          selections_in_wishlist: [{ variant_id: nil, recurrence: nil, rent: false, quantity: 1 }]
        )
      end

      it "ignores deleted wishlist products" do
        wishlist_product = create(:wishlist_product, wishlist:, product:)
        wishlist_product.mark_deleted!
        wishlist.reload

        expect(described_class.new(wishlist:).listing_props(product:)).to eq(
          id: wishlist.external_id,
          name: wishlist.name,
          selections_in_wishlist: []
        )
      end

      context "when the product has variants" do
        let(:product) { create(:membership_product_with_preset_tiered_pricing) }

        it "returns which variants are in the wishlist" do
          expect(described_class.new(wishlist:).listing_props(product:)).to eq(
            id: wishlist.external_id,
            name: wishlist.name,
            selections_in_wishlist: []
          )

          create(:wishlist_product, wishlist:, product:, variant: product.alive_variants.first, recurrence: BasePrice::Recurrence::MONTHLY)
          create(:wishlist_product, wishlist:, product:, variant: product.alive_variants.second, recurrence: BasePrice::Recurrence::MONTHLY)
          wishlist.reload

          expect(described_class.new(wishlist:).listing_props(product:)).to eq(
            id: wishlist.external_id,
            name: wishlist.name,
            selections_in_wishlist: [
              { variant_id: product.alive_variants.first.external_id, recurrence: BasePrice::Recurrence::MONTHLY, rent: false, quantity: 1 },
              { variant_id: product.alive_variants.second.external_id, recurrence: BasePrice::Recurrence::MONTHLY, rent: false, quantity: 1 }
            ]
          )
        end
      end
    end
  end

  describe "#public_props" do
    let(:wishlist) { create(:wishlist, name: "My Wishlist", description: "I recommend these", user: create(:user, name: "Wishlister")) }
    let(:pundit_user) { SellerContext.new(user: wishlist.user, seller: wishlist.user) }

    before do
      create(:wishlist_product, :with_quantity, wishlist:)
      create(:wishlist_product, :with_recurring_variant, wishlist:)
    end

    it "returns the correct props" do
      expect(described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)).to match(
        id: wishlist.external_id,
        name: wishlist.name,
        description: wishlist.description,
        url: Rails.application.routes.url_helpers.wishlist_url(wishlist.url_slug, host: wishlist.user.subdomain_with_protocol),
        user: {
          name: "Wishlister",
          avatar_url: wishlist.user.avatar_url,
          profile_url: wishlist.user.profile_url,
        },
        following: false,
        can_follow: true,
        can_edit: false,
        checkout_enabled: true,
        discover_opted_out: nil,
        items: [
          {
            id: wishlist.wishlist_products.first.external_id,
            product: a_hash_including(
              id: wishlist.wishlist_products.first.product.external_id,
            ),
            purchasable: true,
            giftable: true,
            variant_unavailable: false,
            option: nil,
            quantity: 5,
            recurrence: nil,
            rent: false,
            created_at: wishlist.wishlist_products.first.created_at
          },
          {
            id: wishlist.wishlist_products.second.external_id,
            product: a_hash_including(
              id: wishlist.wishlist_products.second.product.external_id,
            ),
            purchasable: true,
            giftable: true,
            variant_unavailable: false,
            option: wishlist.wishlist_products.second.variant.to_option,
            quantity: 1,
            recurrence: "monthly",
            rent: false,
            created_at: wishlist.wishlist_products.second.created_at
          }
        ],
        pagination: {
          count: 2,
          items: 20,
          page: 1,
          pages: 1,
          prev: nil,
          next: nil,
          last: 1
        },
      )
    end

    context "when the wishlist owner has no global affiliate" do
      it "does not raise and omits the affiliate id from the product urls" do
        wishlist.user.global_affiliate.mark_deleted!
        wishlist.user.reload

        props = described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)

        urls = props[:items].map { |item| item[:product][:url] }
        expect(urls).to all(satisfy { |url| !url.to_s.include?("affiliate_id") })
      end
    end

    context "with profile layout" do
      it "includes creator_profile in props" do
        props = described_class.new(wishlist:).public_props(request: nil, pundit_user: nil, layout: Product::Layout::PROFILE)

        expect(props[:layout]).to eq(Product::Layout::PROFILE)
        expect(props[:creator_profile]).to be_present
        expect(props[:creator_profile]).to include(:name, :avatar_url)
      end
    end

    context "with discover layout" do
      let(:taxonomies_for_nav) { [{ name: "Test", slug: "test" }] }

      it "includes taxonomies_for_nav in props" do
        props = described_class.new(wishlist:).public_props(
          request: nil,
          pundit_user: nil,
          layout: Product::Layout::DISCOVER,
          taxonomies_for_nav:
        )

        expect(props[:layout]).to eq(Product::Layout::DISCOVER)
        expect(props[:taxonomies_for_nav]).to eq(taxonomies_for_nav)
      end

      it "does not include taxonomies_for_nav when not provided" do
        props = described_class.new(wishlist:).public_props(
          request: nil,
          pundit_user: nil,
          layout: Product::Layout::DISCOVER
        )

        expect(props[:layout]).to eq(Product::Layout::DISCOVER)
        expect(props).not_to have_key(:taxonomies_for_nav)
      end
    end

    context "for a pre-order product" do
      it "is not giftable" do
        wishlist.wishlist_products.first.product.update!(is_in_preorder_state: true)
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)[:items].first[:giftable]).to eq(false)
      end
    end

    context "for the user's own wishlist" do
      it "is not giftable" do
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user:)[:items]).to be_all { |item| item[:giftable] == false }
      end

      it "cannot be followed" do
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user:)[:can_follow]).to eq(false)
      end

      it "does not return user props" do
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user:)[:user]).to be_nil
      end
    end

    context "when no products are purchaseable" do
      before do
        wishlist.wishlist_products.each { |wishlist_product| wishlist_product.product.unpublish! }
      end

      it "disables checkout" do
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user:)[:checkout_enabled]).to eq(false)
      end
    end

    context "when a product is only sold with another product" do
      let(:add_on) { wishlist.wishlist_products.first.product }

      before do
        add_on.update!(add_on_only: true)
        Feature.activate_user(:add_on_only_products, add_on.user)
      end

      it "can't be bought from the list, and the rest of the list can" do
        props = described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)

        expect(props[:items].pluck(:purchasable)).to eq([false, true])
        expect(props[:checkout_enabled]).to eq(true)
      end

      it "allows the buyer to check out a list of add-ons when they already own the main product" do
        wishlist.wishlist_products.second.product.unpublish!
        main = create(:product, user: add_on.user)
        create(:upsell, seller: add_on.user, product: add_on, cross_sell: true, selected_products: [main])
        buyer = create(:user)
        create(:free_purchase, link: main, purchaser: buyer)

        props = described_class.new(wishlist:).public_props(request: nil, pundit_user: SellerContext.new(user: buyer, seller: buyer))
        expect(props[:items].first[:giftable]).to be(false)
        expect(props[:checkout_enabled]).to be(true)
        expect(props[:items].first[:purchasable]).to be(true)
      end

      it "disables checkout when the list has nothing else to buy" do
        wishlist.wishlist_products.second.product.unpublish!
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)[:checkout_enabled]).to eq(false)

        Feature.deactivate_user(:add_on_only_products, add_on.user)
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)[:checkout_enabled]).to eq(true)
      end
    end

    context "when the user is following the wishlist" do
      let(:user) { create(:user) }
      let(:pundit_user) { SellerContext.new(user:, seller: user) }

      before do
        create(:wishlist_follower, wishlist:, follower_user: user)
      end

      it "returns true for following" do
        expect(described_class.new(wishlist:).public_props(request: nil, pundit_user:)[:following]).to eq(true)
      end
    end
  end

  describe "#public_props for a deleted version" do
    let(:product) { create(:product_with_digital_versions) }
    let(:wishlist) { create(:wishlist) }
    let!(:wishlist_product) do
      create(:wishlist_product, wishlist:, product:, variant: product.alive_variants.first)
    end
    let(:other_variant) { product.alive_variants.second }

    it "is not purchasable or giftable once the seller deletes the version" do
      wishlist_product.variant.mark_deleted!

      item = described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)[:items].sole

      expect(item).to include(purchasable: false, giftable: false, variant_unavailable: true)
      expect(item[:option]).to include(wishlist_product.variant.to_option)
    end

    it "is purchasable and giftable again when the seller restores the version" do
      wishlist_product.variant.mark_deleted!
      wishlist_product.variant.mark_undeleted!

      expect(described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)[:items].sole)
        .to include(purchasable: true, giftable: true, variant_unavailable: false)
    end

    it "leaves the other versions of the same product buyable" do
      wishlist_product.variant.mark_deleted!
      create(:wishlist_product, wishlist:, product:, variant: other_variant)

      items = described_class.new(wishlist:).public_props(request: nil, pundit_user: nil)[:items]

      expect(items.map { _1[:variant_unavailable] }).to contain_exactly(true, false)
      expect(items.map { _1[:purchasable] }).to contain_exactly(false, true)
    end
  end

  describe "#public_items" do
    let(:wishlist) { create(:wishlist, name: "My Wishlist", user: create(:user, name: "Wishlister")) }
    let(:pundit_user) { SellerContext.logged_out }
    let(:request) { nil }

    it "returns items with pagination metadata" do
      create(:wishlist_product, :with_quantity, wishlist:)
      create(:wishlist_product, :with_recurring_variant, wishlist:)

      result = described_class.new(wishlist:).public_items(request:, pundit_user:)

      expect(result[:items].length).to eq(2)
      expect(result[:items].first).to include(
        :id, :product, :option, :recurrence, :quantity, :rent, :created_at, :purchasable, :giftable, :variant_unavailable
      )
      expect(result[:pagination]).to include(
        count: 2,
        items: 20,
        page: 1,
        pages: 1
      )
    end

    it "paginates items correctly" do
      create_list(:wishlist_product, 25, wishlist:)

      first_page = described_class.new(wishlist:).public_items(request:, pundit_user:, page: 1)
      second_page = described_class.new(wishlist:).public_items(request:, pundit_user:, page: 2)

      expect(first_page[:items].length).to eq(20)
      expect(first_page[:pagination]).to include(page: 1, pages: 2, next: 2)

      expect(second_page[:items].length).to eq(5)
      expect(second_page[:pagination]).to include(page: 2, prev: 1, next: nil)
    end

    it "returns an empty page instead of raising when the requested page exceeds the total pages" do
      create(:wishlist_product, wishlist:)

      result = described_class.new(wishlist:).public_items(request:, pundit_user:, page: 2)

      expect(result[:items]).to eq([])
      expect(result[:pagination]).to include(page: 2, pages: 1, next: nil)
    end

    it "does not issue per-item N+1 queries for variant associations" do
      # Cover both BaseVariant STI subclasses: `Variant` (link via
      # :variant_category delegation) and `Sku` (direct :link belongs_to).
      # A regression on either branch would fire per-row SELECTs.
      3.times { create(:wishlist_product, :with_recurring_variant, wishlist:) }
      2.times do
        physical_product = create(:physical_product)
        sku = create(:sku, link: physical_product)
        create(:wishlist_product, wishlist:, product: physical_product, variant: sku)
      end

      # Pre-warm to exclude one-time setup queries (Feature flags, etc.).
      described_class.new(wishlist:).public_items(request:, pundit_user:)

      queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql]
        next if payload[:name] == "SCHEMA" || payload[:cached]
        queries << sql if sql.present? && sql.start_with?("SELECT")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.new(wishlist:).public_items(request:, pundit_user:)
      end

      # Per-row patterns: each must be empty. Without the variant preloads,
      # `wishlist_product.variant&.to_option` triggers a fresh BaseVariant /
      # variant_categories / links lookup per wishlist item.
      [
        /FROM `base_variants`.*`base_variants`\.`id` = \d+\b/,
        /FROM `variant_categories`.*`variant_categories`\.`id` = \d+\b/,
        # Single-id links lookup that is NOT part of an IN(...) batch. The
        # ASSOCIATIONS_FOR_CARD preload uses batched WHERE id IN (...) which
        # is legitimate; we only want to catch per-row WHERE id = N.
        /FROM `links`.*`links`\.`id` = \d+(?!.*\bIN\b)/,
        # `BaseVariant#to_option` calls `recurrence_price_values` whenever
        # `link.is_tiered_membership` is true, which loads the variant's
        # `alive_prices` (VariantPrice rows on the `prices` STI table).
        # Without preloading, each tiered-membership variant fires its own
        # per-row prices query keyed by variant_id.
        /FROM `prices`.*`prices`\.`variant_id` = \d+\b/,
      ].each do |per_row_pattern|
        per_row = queries.grep(per_row_pattern)
        expect(per_row).to be_empty,
                           "Expected no per-row queries matching #{per_row_pattern.inspect}, got #{per_row.size}:\n#{per_row.join("\n")}"
      end
    end
  end

  describe "#card_props" do
    let(:wishlist) { create(:wishlist, name: "My Wishlist", description: "I recommend these", user: create(:user, name: "Wishlister")) }
    let(:pundit_user) { SellerContext.logged_out }

    let!(:product_with_thumbnail) { create(:product) }

    before do
      create(:thumbnail, product: product_with_thumbnail)

      create(:wishlist_product, wishlist:)
      create(:wishlist_product, wishlist:, product: product_with_thumbnail)
      create(:wishlist_follower, wishlist:)
    end

    it "returns the correct props" do
      expect(described_class.new(wishlist:).card_props(pundit_user: nil, following: false)).to eq(
        id: wishlist.external_id,
        url: Rails.application.routes.url_helpers.wishlist_url(wishlist.url_slug, host: wishlist.user.subdomain_with_protocol),
        name: wishlist.name,
        description: wishlist.description,
        seller: {
          id: wishlist.user.external_id,
          name: "Wishlister",
          avatar_url: wishlist.user.avatar_url,
          profile_url: wishlist.user.profile_url,
          is_verified: false,
        },
        thumbnails: [
          { url: product_with_thumbnail.thumbnail_alive.url, native_type: "digital" },
        ],
        product_count: 2,
        follower_count: 1,
        following: false,
        can_follow: true,
      )
    end

    it "passes through the layout param to the url" do
      expect(described_class.new(wishlist:).card_props(pundit_user:, following: false, layout: Product::Layout::PROFILE)[:url]).to eq(
        Rails.application.routes.url_helpers.wishlist_url(wishlist.url_slug, host: wishlist.user.subdomain_with_protocol, layout: Product::Layout::PROFILE)
      )
    end

    context "when there are 4 or more products" do
      before do
        create(:wishlist_product, wishlist:, product: create(:product))
        create(:wishlist_product, wishlist:, product: create(:product))
      end

      it "returns 4 thumbnails" do
        expect(described_class.new(wishlist:).card_props(pundit_user:, following: false)[:thumbnails]).to eq(
          [
            { url: nil, native_type: "digital" },
            { url: product_with_thumbnail.thumbnail_alive.url, native_type: "digital" },
            { url: nil, native_type: "digital" },
            { url: nil, native_type: "digital" },
          ]
        )
      end
    end

    context "thumbnails" do
      let!(:product_with_only_thumbnail) { create(:product) }
      let!(:product_with_only_cover) { create(:product) }
      let!(:product_with_neither_1) { create(:product) }
      let!(:product_with_neither_2) { create(:product) }

      let!(:thumbnail) { create(:thumbnail, product: product_with_only_thumbnail) }
      let!(:cover_image) { create(:asset_preview_jpg, link: product_with_only_cover) }

      let!(:wishlist_for_thumbnails) do
        create(
          :wishlist,
          wishlist_products: [
            build(:wishlist_product, product: product_with_only_thumbnail),
            build(:wishlist_product, product: product_with_only_cover),
            build(:wishlist_product, product: product_with_neither_1),
            build(:wishlist_product, product: product_with_neither_2),
          ],
        )
      end

      it "falls back to cover image url" do
        result = described_class.new(wishlist: wishlist_for_thumbnails)
          .card_props(pundit_user:, following: false)

        expect(result[:thumbnails]).to contain_exactly(
          { url: thumbnail.url, native_type: "digital" },
          { url: cover_image.url, native_type: "digital" },
          { url: nil, native_type: "digital" },
          { url: nil, native_type: "digital" },
        )
      end
    end

    context "for the user's own wishlist" do
      let(:pundit_user) { SellerContext.new(user: wishlist.user, seller: wishlist.user) }

      it "cannot be followed" do
        expect(described_class.new(wishlist:).card_props(pundit_user:, following: false)[:can_follow]).to eq(false)
      end
    end

    context "when the list holds adult products" do
      let(:wishlist) { create(:wishlist, name: "Mixed List", user: create(:user, name: "Wishlister")) }
      let!(:clean_products) { create_list(:product, 4) }
      let!(:adult_product) { create(:product, is_adult: true) }
      let!(:suspect_seller) { create(:user, name: "Adult Store", all_adult_products: true) }
      let!(:seller_wide_adult_product) { create(:product, user: suspect_seller) }

      before do
        # A thumbnail on every product makes each tile's url identify the product.
        (clean_products + [adult_product, seller_wide_adult_product]).each { create(:thumbnail, product: _1) }
        clean_products.each { create(:wishlist_product, wishlist:, product: _1) }
        # Added last, so both adult rows sit inside the card's last-four window.
        create(:wishlist_product, wishlist:, product: adult_product)
        create(:wishlist_product, wishlist:, product: seller_wide_adult_product)
        wishlist.reload
      end

      def thumbnail_urls(pundit_user)
        described_class.new(wishlist:)
          .card_props(pundit_user:, following: false)[:thumbnails]
          .map { _1[:url] }
      end

      it "leaves adult products out for a signed-out viewer and backfills the card" do
        urls = thumbnail_urls(SellerContext.logged_out)

        expect(urls).to eq(clean_products.map(&:thumbnail_or_cover_url))
        expect(urls).not_to include(adult_product.thumbnail_or_cover_url)
        expect(urls).not_to include(seller_wide_adult_product.thumbnail_or_cover_url)
      end

      it "leaves adult products out for a viewer who has not turned adult content on" do
        viewer = create(:user, show_nsfw_products: false)

        expect(thumbnail_urls(SellerContext.new(user: viewer, seller: viewer))).to eq(clean_products.map(&:thumbnail_or_cover_url))
      end

      it "shows them to a viewer who has turned adult content on" do
        viewer = create(:user, show_nsfw_products: true)

        urls = thumbnail_urls(SellerContext.new(user: viewer, seller: viewer))

        expect(urls.size).to eq(WishlistPresenter::CARD_THUMBNAIL_COUNT)
        expect(urls.last(2)).to contain_exactly(adult_product.thumbnail_or_cover_url, seller_wide_adult_product.thumbnail_or_cover_url)
      end
    end
  end
end
