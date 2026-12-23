# frozen_string_literal: true

describe ProfileSectionsPresenter do
  let(:seller) { create(:named_seller, bio: "Bio") }
  let(:logged_in_user) { create(:user) }
  let(:request) { ActionDispatch::TestRequest.create }
  let(:pundit_user) { SellerContext.new(user: logged_in_user, seller: logged_in_user) }
  let(:pundit_user_seller) { SellerContext.new(user: seller, seller:) }
  let(:tags) { create_list(:tag, 2) }
  let!(:products) { create_list(:product, 2, user: seller, tags:) }
  let!(:seller_post) { create(:seller_installment, seller:, shown_on_profile: true, published_at: 1.day.ago) }
  let!(:posts) { build_list(:published_installment, 2, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true) { |p, i| p.update!(published_at: p.published_at - i.days) } }
  let!(:wishlists) { create_list(:wishlist, 2, user: seller) }
  let(:products_section) { create(:seller_profile_products_section, seller:, header: "Section!", shown_products: products.map(&:id)) }
  let(:posts_section) { create(:seller_profile_posts_section, seller:, header: "Section!", shown_posts: posts.map(&:id)) }
  let(:featured_product_section) { create(:seller_profile_featured_product_section, seller:, header: "Section!", featured_product_id: products.first.id) }
  let(:rich_text_section) { create(:seller_profile_rich_text_section, seller:, header: "Section!", text: { something: "thing" }) }
  let(:subscribe_section) { create(:seller_profile_subscribe_section, seller:, header: "Section!", hide_header: true) }
  let(:wishlists_section) { create(:seller_profile_wishlists_section, seller:, header: "Section!", shown_wishlists: wishlists.map(&:id)) }
  let!(:sections) { [products_section, posts_section, featured_product_section, rich_text_section, subscribe_section, wishlists_section] }
  let!(:extra_section) { create(:seller_profile_products_section, seller:) }
  subject { described_class.new(seller:, query: seller.seller_profile_sections.where(id: sections.map(&:id))) }

  before do
    Link.import(force: true, refresh: true)
  end

  def common_props(section)
    { id: section.external_id, type: section.type, header: section.header }
  end

  def cached_sections_props
    [
      {
        **common_props(products_section),
        default_product_sort: "page_layout",
        pagination: "button",
        search_results: {
          total: 2,
          filetypes_data: [],
          tags_data: a_collection_containing_exactly(*tags.map { { "doc_count" => 2, "key" => _1.name } }),
          taxonomy_attributes_data: [],
          products: products.map { _1.id.to_s }
        },
        show_filters: false,
      },
      { **common_props(posts_section), layout: "list" },
      {
        **common_props(featured_product_section),
        featured_product_id: products.first.external_id
      },
      {
        **common_props(rich_text_section),
        text: rich_text_section.text
      },
      {
        **common_props(subscribe_section),
        header: nil,
        button_label: subscribe_section.button_label
      },
      {
        **common_props(wishlists_section),
        shown_wishlists: wishlists.map(&:external_id)
      }
    ]
  end

  describe "#cached_sections" do
    it "returns the cached array of sections for the given query" do
      expect(subject.cached_sections).to match(cached_sections_props)
    end
  end

  describe "single-flight cache rebuild" do
    before { Rails.cache.clear }

    it "builds once when concurrent requests miss the same cold entry, with a request-local cache" do
      store = ActiveSupport::Cache::MemoryStore.new
      store.singleton_class.prepend(ActiveSupport::Cache::Strategy::LocalCache)
      allow(Rails).to receive(:cache).and_return(store)
      stub_const("#{described_class}::BUILD_WAIT_INTERVAL", 0.01)
      builds = Concurrent::AtomicFixnum.new(0)
      waiting = Queue.new
      release = Queue.new

      threads = Array.new(4) do
        Thread.new do
          store.send(:with_local_cache) do
            subject.send(:fetch_single_flight, "sections-key") do
              builds.increment
              3.times { waiting.pop }
              release.pop
              :built
            end
          end
        end
      end
      # Each waiter has read the cold entry (local-cache miss) before the builder finishes.
      3.times { waiting.push(true) }
      sleep 0.2
      release.push(true)

      expect(threads.map(&:value)).to all(eq(:built))
      expect(builds.value).to eq(1)
    end

    it "builds itself when the lock holder never finishes" do
      stub_const("#{described_class}::BUILD_WAIT_TIMEOUT", 0.2)
      Rails.cache.write("sections-key-build-lock", true, expires_in: 30.seconds)

      expect(subject.send(:fetch_single_flight, "sections-key") { :built }).to eq(:built)
    end

    it "builds when the entry exists but reads back empty after the lock is taken" do
      Rails.cache.write("sections-key", :stale)
      allow(Rails.cache).to receive(:read).and_return(nil)

      expect(subject.send(:fetch_single_flight, "sections-key") { :built }).to eq(:built)
    end

    it "lets a second request reuse the value the first one wrote" do
      builds = 0
      2.times { subject.send(:fetch_single_flight, "sections-key") { builds += 1 } }

      expect(builds).to eq(1)
    end
  end

  describe "#props" do
    def common_sections_props
      sections = cached_sections_props
      sections[0][:search_results][:products] = products.map do |product|
        ProductPresenter.card_for_web(product:, request:, target: Product::Layout::PROFILE, show_seller: false, compute_description: false)
      end
      sections
    end

    def post_data(post, with_previews: false)
      data = {
        id: post.external_id,
        name: post.name,
        slug: post.slug,
        published_at: post.published_at,
      }
      data.merge!(featured_image_url: post.featured_image_url, message_snippet: post.message_snippet) if with_previews
      data
    end

    it "returns the correct props for the seller" do
      sections = common_sections_props
      sections[0].merge!({ hide_header: false, shown_products: products.map(&:external_id), add_new_products: true })
      sections[1].merge!({ shown_posts: posts.map(&:external_id), hide_header: false, add_new_posts: false, layout: "list" })
      sections[2].merge!({ hide_header: false })
      sections[3].merge!({ hide_header: false })
      sections[4].merge!({ hide_header: true, header: subscribe_section.header })
      sections[5].merge!(hide_header: false, wishlists: WishlistPresenter.cards_props(wishlists: Wishlist.where(id: wishlists.map(&:id)), pundit_user: pundit_user_seller, layout: Product::Layout::PROFILE))

      expect(subject.props(request:, pundit_user: pundit_user_seller, seller_custom_domain_url: nil)).to match({
                                                                                                                 currency_code: pundit_user_seller.user.currency_type,
                                                                                                                 show_ratings_filter: true,
                                                                                                                 creator_profile: ProfilePresenter.new(seller:, pundit_user: pundit_user_seller).creator_profile,
                                                                                                                 products: products.map { { id: ObfuscateIds.encrypt(_1.id), name: _1.name } },
                                                                                                                 posts: posts.map { post_data(_1, with_previews: true) },
                                                                                                                 wishlist_options: wishlists.map { { id: _1.external_id, name: _1.name } },
                                                                                                                 sections:,
                                                                                                               })
    end

    it "returns the correct props for another user" do
      sections = common_sections_props
      sections[1][:posts] = posts.map(&method(:post_data))
      sections[2][:props] = ProductPresenter.new(product: products.first, request:, pundit_user:).product_props(seller_custom_domain_url: nil)
      sections[2].delete(:featured_product_id)
      sections[5].merge!(wishlists: WishlistPresenter.cards_props(wishlists: Wishlist.where(id: wishlists.map(&:id)), pundit_user: pundit_user, layout: Product::Layout::PROFILE))
      expect(subject.props(request:, pundit_user:, seller_custom_domain_url: nil)).to match({
                                                                                              currency_code: pundit_user.user.currency_type,
                                                                                              show_ratings_filter: true,
                                                                                              creator_profile: ProfilePresenter.new(seller:, pundit_user:).creator_profile,
                                                                                              sections:
                                                                                            })
    end

    it "sends a grid section's posts with their cover image and excerpt" do
      with_image = posts.first
      with_image.update!(message: %(<figure><img src="https://example.com/cover.jpg"></figure><p>Opening line</p>))
      posts.second.update!(message: "<p>First paragraph</p><p>Second paragraph</p>")
      posts_section.update!(layout: "grid")

      section = subject.props(request:, pundit_user:, seller_custom_domain_url: nil)[:sections].find { _1[:id] == posts_section.external_id }

      expect(section[:layout]).to eq("grid")
      expect(section[:posts]).to contain_exactly(
        a_hash_including(id: with_image.external_id, featured_image_url: "https://example.com/cover.jpg"),
        a_hash_including(id: posts.second.external_id, featured_image_url: nil, message_snippet: "First paragraph Second paragraph"),
      )
    end

    it "keeps a list section's posts to the row fields" do
      section = subject.props(request:, pundit_user:, seller_custom_domain_url: nil)[:sections].find { _1[:id] == posts_section.external_id }

      expect(section[:layout]).to eq("list")
      expect(section[:posts].first.keys).to contain_exactly(:id, :name, :slug, :published_at)
    end

    it "clears featured_product_id from the section when the product is deleted via Link#delete!" do
      featured_section = sections.find { _1.is_a?(SellerProfileFeaturedProductSection) }
      expect(featured_section.featured_product_id).to eq(products.first.id)

      products.first.delete!

      expect(featured_section.reload.featured_product_id).to be_nil

      result = subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
      featured_section_props = result[:sections].find { _1[:type] == "SellerProfileFeaturedProductSection" }
      expect(featured_section_props[:props]).to be_nil
      expect(featured_section_props[:featured_product_id]).to be_nil
    end

    it "does not raise when featured_product_id references a product that no longer exists (stale reference, e.g. predating Link#delete!'s cleanup)" do
      featured_section = sections.find { _1.is_a?(SellerProfileFeaturedProductSection) }
      # Simulate a stale reference left behind before gumroad#5248's cleanup existed —
      # e.g. hard deletion, or any path other than Link#delete! removing the product.
      featured_section.update_column(:json_data, featured_section.json_data.merge("featured_product_id" => products.first.id))
      products.first.update_column(:deleted_at, 1.day.ago)

      result = nil
      expect { result = subject.props(request:, pundit_user:, seller_custom_domain_url: nil) }.not_to raise_error

      featured_section_props = result[:sections].find { _1[:type] == "SellerProfileFeaturedProductSection" }
      expect(featured_section_props[:props]).to be_nil
    end
  end

  describe "card product loading" do
    it "loads card products with a fixed number of queries no matter how many products sections there are" do
      count_queries = lambda do |presenter|
        queries = 0
        callback = ->(*, payload) { queries += 1 if payload[:sql].include?("FROM `links`") }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          presenter.props(request:, pundit_user:, seller_custom_domain_url: nil)
        end
        queries
      end

      one_section = described_class.new(seller:, query: seller.seller_profile_sections.where(id: products_section.id))
      one_section.cached_sections
      baseline = count_queries.call(one_section)

      # Give each section its own products — a shared set is served from the memoized map after the
      # first section loads it, so the count would stay flat even without the upfront batch load.
      # `add_new_products: false` stops `Link#add_to_profile_sections` appending these to every section.
      products_section.update!(add_new_products: false)
      extra_products = {}
      more = 4.times.map do
        section_product = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, add_new_products: false, shown_products: [section_product.id])
        extra_products[section.external_id] = [section_product.external_id]
        section
      end
      Link.import(force: true, refresh: true)

      many_sections = described_class.new(seller:, query: seller.seller_profile_sections.where(id: [products_section.id, *more.map(&:id)]))
      many_sections.cached_sections
      expect(count_queries.call(many_sections)).to eq(baseline)

      props = many_sections.props(request:, pundit_user:, seller_custom_domain_url: nil)
      expect(props[:sections].size).to eq(5)
      props[:sections].each do |section|
        expect(section[:search_results][:products].map { _1[:id] }).to eq(extra_products.fetch(section[:id], products.map(&:external_id)))
      end
    end
  end

  describe "show_ratings_filter" do
    let(:other_seller) { create(:user) }
    let(:other_pundit_user) { SellerContext.new(user: other_seller, seller: other_seller) }
    subject(:presenter) { described_class.new(seller: other_seller, query: other_seller.seller_profile_sections) }

    def show_ratings_filter
      presenter.props(request:, pundit_user: other_pundit_user, seller_custom_domain_url: nil)[:show_ratings_filter]
    end

    it "is true when the seller has an alive product with reviews displayed" do
      create(:product, user: other_seller, display_product_reviews: true)
      create(:product, user: other_seller, display_product_reviews: false)

      expect(show_ratings_filter).to eq(true)
    end

    it "is false when all of the seller's products have reviews display disabled" do
      create(:product, user: other_seller, display_product_reviews: false)

      expect(show_ratings_filter).to eq(false)
    end

    it "is false when the seller's only reviews-enabled product is deleted" do
      create(:product, user: other_seller, display_product_reviews: true, deleted_at: Time.current)

      expect(show_ratings_filter).to eq(false)
    end

    it "is false when the seller has no products" do
      expect(show_ratings_filter).to eq(false)
    end

    it "computes the boolean in SQL without loading the seller's products into Ruby" do
      create_list(:product, 3, user: other_seller, display_product_reviews: true)

      # The flag scope must agree with the Ruby predicate, and it must be
      # expressed as a SQL bit test on links.flags (bit 17 => 2^16 = 65536)
      # rather than materializing rows and filtering in Ruby.
      expect(other_seller.links.alive.display_product_reviews.exists?)
        .to eq(other_seller.links.alive.any?(&:display_product_reviews?))
      expect(other_seller.links.alive.display_product_reviews.to_sql)
        .to include("`flags` & 65536")
    end
  end

  describe "limited product inventory on grid cards" do
    let!(:sections) { [products_section] }
    let!(:limited_product) { create(:product, user: seller, tags:, name: "Limited Product", max_purchase_count: 1) }
    let(:products_section) { create(:seller_profile_products_section, seller:, header: "Section!", shown_products: (products + [limited_product]).map(&:id)) }

    before { Link.import(force: true, refresh: true) }

    it "uses the inventory counts loaded with the cards" do
      products.each { _1.update!(max_purchase_count: 10) }
      queries = []
      record = ->(*, payload) { queries << payload[:sql] if payload[:sql].match?(/SELECT `(links|base_variants)`\.`sales_count_for_inventory_cache` FROM/i) }
      ActiveSupport::Notifications.subscribed(record, "sql.active_record") do
        subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
      end

      expect(queries).to be_empty
    end

    it "includes the remaining count and sales-limited flag on the product card" do
      result = subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
      product_section = result[:sections].find { _1[:type] == "SellerProfileProductsSection" }
      card = product_section[:search_results][:products].find { _1[:id] == limited_product.external_id }

      expect(card[:quantity_remaining]).to eq(1)
      expect(card[:is_sales_limited]).to eq(true)
    end
  end

  describe "sold-out product filtering" do
    let!(:sold_out_product) { create(:product, user: seller, tags:, name: "Sold Out Product", hide_sold_out_variants: true, max_purchase_count: 0) }
    let!(:in_stock_product) { create(:product, user: seller, tags:, name: "In Stock Product", hide_sold_out_variants: true, max_purchase_count: 5) }
    let(:products_section) { create(:seller_profile_products_section, seller:, header: "Section!", shown_products: (products + [sold_out_product, in_stock_product]).map(&:id)) }

    before { Link.import(force: true, refresh: true) }

    it "excludes sold-out products with hide_sold_out_variants enabled from non-owner view" do
      result = subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
      product_section = result[:sections].find { _1[:type] == "SellerProfileProductsSection" }
      product_names = product_section[:search_results][:products].map { _1[:name] }

      expect(product_names).to include(in_stock_product.name)
      expect(product_names).not_to include(sold_out_product.name)
      expect(product_section[:search_results][:total]).to eq(product_names.size)
    end

    it "includes sold-out products for the owner view" do
      result = subject.props(request:, pundit_user: pundit_user_seller, seller_custom_domain_url: nil)
      product_section = result[:sections].find { _1[:type] == "SellerProfileProductsSection" }
      product_names = product_section[:search_results][:products].map { _1[:name] }

      expect(product_names).to include(sold_out_product.name)
      expect(product_names).to include(in_stock_product.name)
    end

    it "keeps the owner's sold-out products visible on their public profile (visitor shape, editing: false)" do
      result = subject.props(request:, pundit_user: pundit_user_seller, seller_custom_domain_url: nil, editing: false)
      product_section = result[:sections].find { _1[:type] == "SellerProfileProductsSection" }
      product_names = product_section[:search_results][:products].map { _1[:name] }

      expect(product_names).to include(sold_out_product.name)
      expect(product_section).not_to have_key(:shown_products)
    end

    it "does not exclude products with hide_sold_out_variants enabled that still have stock" do
      result = subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
      product_section = result[:sections].find { _1[:type] == "SellerProfileProductsSection" }
      product_names = product_section[:search_results][:products].map { _1[:name] }

      expect(product_names).to include(in_stock_product.name)
    end

    it "preserves correct total count when sold-out products are filtered across paginated results" do
      extra_products = 10.times.map { |i| create(:product, user: seller, tags:, name: "Extra Product #{i}") }
      all_shown = (products + [sold_out_product, in_stock_product] + extra_products).map(&:id)
      products_section.update!(shown_products: all_shown)
      Link.import(force: true, refresh: true)

      result = subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
      product_section = result[:sections].find { _1[:type] == "SellerProfileProductsSection" }
      product_names = product_section[:search_results][:products].map { _1[:name] }
      total = product_section[:search_results][:total]

      # Page size is 9, so only 9 products are loaded per page
      # Total must NOT be replaced with page size (the bug this fixes)
      expect(total).to be > 9
      # Sold-out product on current page should be filtered from total
      expect(product_names).not_to include("Sold Out Product")
    end

    it "does not fire per-product N+1 queries for the sold-out filter" do
      # Variant products — exercise VariantCategory#available?
      # (variants.alive → alive_variants).
      variant_products = 4.times.map do |i|
        product = create(:product, user: seller, tags:, name: "Variant Product #{i}", hide_sold_out_variants: true, max_purchase_count: 10)
        variant_category = create(:variant_category, link: product)
        create(:variant, variant_category:, max_purchase_count: 5)
        product
      end

      # Bundles — exercise Link#remaining_for_sale_count's is_bundle? branch
      # (bundle_products.alive → bundle_products.select(&:alive?) when loaded).
      # Without bundles in the section, the per-link bundle assertion below
      # passes trivially (no bundle queries are ever issued).
      bundles = 3.times.map do |i|
        bundle = create(:product, :bundle, user: seller, tags:, name: "Bundle #{i}", hide_sold_out_variants: true)
        bundle.bundle_products.each { |bp| bp.product.update!(max_purchase_count: 5) }
        bundle
      end

      products_section.update!(shown_products: (products + [sold_out_product, in_stock_product] + variant_products + bundles).map(&:id))
      Link.import(force: true, refresh: true)

      queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql]
        queries << sql if sql.present? && !sql.start_with?("EXPLAIN") && !sql.match?(/^(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
      end

      # Per-link bundle_products query: `WHERE bundle_id = N AND deleted_at IS NULL`.
      # Before the fix, Link#remaining_for_sale_count re-queried `bundle_products.alive`
      # despite the association being preloaded.
      per_link_bundle_product_queries = queries.count do |q|
        q.include?("bundle_products") && q.match?(/bundle_id\s*=\s*\d+/) && !q.include?("IN")
      end

      # Per-VariantCategory query: `WHERE variant_category_id = N AND deleted_at IS NULL`.
      # Before the fix, VariantCategory#available? called `variants.alive` instead of
      # `alive_variants`, re-querying per row.
      per_vc_variants_queries = queries.count do |q|
        q.include?("base_variants") && q.match?(/variant_category_id\s*=\s*\d+/) && !q.include?("IN")
      end

      expect(per_link_bundle_product_queries).to eq(0)
      expect(per_vc_variants_queries).to eq(0)
    end
  end

  describe "compute_description parameter" do
    it "passes compute_description: false to ProductPresenter.card_for_web for search results" do
      request.query_parameters[:sort] = "recent"

      expect(ProductPresenter).to receive(:card_for_web).with(
        product: products.first,
        request: request,
        recommended_by: nil,
        target: Product::Layout::PROFILE,
        show_seller: false,
        compute_description: false,
        compute_inventory: false
      ).and_call_original

      expect(ProductPresenter).to receive(:card_for_web).with(
        product: products.second,
        request: request,
        recommended_by: nil,
        target: Product::Layout::PROFILE,
        show_seller: false,
        compute_description: false,
        compute_inventory: false
      ).and_call_original

      subject.props(request:, pundit_user:, seller_custom_domain_url: nil)
    end
  end

  describe "default products section" do
    let(:new_seller) { create(:user, name: "New Seller") }
    let(:presenter) { described_class.new(seller: new_seller, query: new_seller.seller_profile_sections.on_profile) }
    let(:visitor_pundit_user) { SellerContext.new(user: logged_in_user, seller: logged_in_user) }

    context "when the seller has products but no profile sections" do
      let!(:new_seller_products) { create_list(:product, 2, user: new_seller) }

      before { Link.import(force: true, refresh: true) }

      it "injects a virtual products section when asked to" do
        props = presenter.props(request:, pundit_user: visitor_pundit_user, seller_custom_domain_url: nil, editing: false, include_default_products_section: true)

        expect(props[:sections].size).to eq(1)
        expect(props[:sections].first).to match(
          {
            id: described_class::DEFAULT_PRODUCTS_SECTION_ID,
            header: nil,
            type: "SellerProfileProductsSection",
            show_filters: false,
            default_product_sort: ProductSortKey::PAGE_LAYOUT,
            pagination: "button",
            search_results: {
              total: 2,
              filetypes_data: [],
              tags_data: [],
              taxonomy_attributes_data: [],
              products: a_collection_containing_exactly(
                *new_seller_products.map do |product|
                  ProductPresenter.card_for_web(product:, request:, target: Product::Layout::PROFILE, show_seller: false, compute_description: false)
                end
              )
            },
          }
        )
      end

      it "does not inject the virtual section by default" do
        props = presenter.props(request:, pundit_user: visitor_pundit_user, seller_custom_domain_url: nil, editing: false)

        expect(props[:sections]).to eq([])
      end

      it "does not inject the virtual section into the editing payload" do
        props = presenter.props(request:, pundit_user: SellerContext.new(user: new_seller, seller: new_seller), seller_custom_domain_url: nil, include_default_products_section: true)

        expect(props[:sections]).to eq([])
        # The editing shape (with the section-builder helper lists) must be untouched.
        expect(props).to have_key(:products)
        expect(props).to have_key(:posts)
        expect(props).to have_key(:wishlist_options)
      end
    end

    context "when the seller runs a shop-wide auto-applied sale" do
      let!(:new_seller_products) { create_list(:product, 2, user: new_seller, price_cents: 2000) }
      let!(:sale) { new_seller.offer_codes.create!(code: "BF30", amount_percentage: 30, universal: true, products: [], auto_apply: true, sale_label: "Black Friday") }

      before do
        Link.import(force: true, refresh: true)
        Current.reset
      end

      it "prices every profile card with the sale and labels it" do
        props = presenter.props(request:, pundit_user: visitor_pundit_user, seller_custom_domain_url: nil, editing: false, include_default_products_section: true)

        cards = props[:sections].first[:search_results][:products]
        expect(cards.size).to eq(2)
        expect(cards).to all(include(price_cents: 1400, original_price_cents: 2000, sale_label: "Black Friday"))
      end
    end

    context "when the seller has no products and no profile sections" do
      it "returns no sections, preserving the email signup fallback" do
        props = presenter.props(request:, pundit_user: visitor_pundit_user, seller_custom_domain_url: nil, editing: false, include_default_products_section: true)

        expect(props[:sections]).to eq([])
      end

      it "returns no sections when the seller's only products are archived or unpublished" do
        create(:product, user: new_seller, archived: true)
        create(:product, user: new_seller, purchase_disabled_at: Time.current)
        Link.import(force: true, refresh: true)

        props = presenter.props(request:, pundit_user: visitor_pundit_user, seller_custom_domain_url: nil, editing: false, include_default_products_section: true)

        expect(props[:sections]).to eq([])
      end
    end

    context "when the seller has saved profile sections" do
      it "renders only the saved sections, never the virtual one" do
        props = subject.props(request:, pundit_user: visitor_pundit_user, seller_custom_domain_url: nil, editing: false, include_default_products_section: true)

        expect(props[:sections].map { _1[:id] }).to match_array(sections.map(&:external_id))
      end
    end
  end
end
