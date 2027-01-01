# frozen_string_literal: true

require "spec_helper"

describe ProductPresenter::Card do
  include Rails.application.routes.url_helpers

  let(:request) { instance_double(ActionDispatch::Request, host: "test.gumroad.com", host_with_port: "test.gumroad.com:1234", protocol: "http", remote_ip: "0.0.0.0", params: {}, cookie_jar: {}) }
  let(:creator) { create(:user, name: "Testy", username: "testy") }
  let(:product) { create(:product, unique_permalink: "test", name: "hello", user: creator) }

  describe "#for_web" do
    context "digital product" do
      it "returns the necessary properties for a product card" do
        data = described_class.new(product:).for_web(request:, recommended_by: "discover")

        expect(data).to eq(
          {
            id: product.external_id,
            permalink: "test",
            name: "hello",
            seller: {
              id: creator.external_id,
              name: "Testy",
              profile_url: creator.profile_url(recommended_by: "discover"),
              avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
              is_verified: false,
            },
            description: product.plaintext_description.truncate(described_class::DESCRIPTION_MAX_LENGTH),
            ratings: { count: 0, average: 0 },
            currency_code: Currency::USD,
            price_cents: 100,
            buyer_currency_display: {
              product_id: product.external_id,
              buyer_currency_shown: "usd",
              product_currency: "usd",
              buyer_local_price_cents: nil,
              rate: nil,
              display_mode: "default"
            },
            thumbnail_url: nil,
            native_type: Link::NATIVE_TYPE_DIGITAL,
            is_pay_what_you_want: false,
            is_sales_limited: false,
            duration_in_months: nil,
            recurrence: nil,
            url: product.long_url(recommended_by: "discover"),
            quantity_remaining: nil
          }
        )
      end

      it "returns the URL with the offer code" do
        data = described_class.new(product:).for_web(request:, recommended_by: "discover", offer_code: "BLACKFRIDAY2025")
        expect(data[:url]).to include("code=BLACKFRIDAY2025")
      end


      it "does not return the URL of a deleted thumbnail" do
        create(:thumbnail, product:)
        result = described_class.new(product:).for_web
        expect(result[:thumbnail_url]).to be_present

        product.thumbnail.mark_deleted!
        product.reload
        result = described_class.new(product:).for_web
        expect(result[:thumbnail_url]).to eq(nil)
      end

      it "includes description when compute_description is true by default" do
        result = described_class.new(product:).for_web

        expect(result[:description]).to eq(product.plaintext_description.truncate(described_class::DESCRIPTION_MAX_LENGTH))
      end

      it "includes description when compute_description is explicitly true" do
        result = described_class.new(product:).for_web(compute_description: true)

        expect(result[:description]).to eq(product.plaintext_description.truncate(described_class::DESCRIPTION_MAX_LENGTH))
      end

      context "with a long description" do
        before { product.update!(description: "<p>#{"Fresh card magic every month. " * 20}</p>") }

        it "truncates to 100 characters by default" do
          expect(described_class.new(product:).for_web[:description].length).to eq(100)
        end

        it "keeps the requested number of characters for the featured card" do
          result = described_class.new(product:).for_web(description_max_length: described_class::FEATURED_DESCRIPTION_MAX_LENGTH)

          expect(result[:description].length).to eq(300)
          expect(result[:description]).to end_with("...")
        end
      end

      context "when the cut lands after a sentence period" do
        before { product.update!(description: "<p>#{"a" * 96}. More text follows here.</p>") }

        it "ends in a single ellipsis" do
          expect(described_class.new(product:).for_web[:description]).to eq("#{"a" * 96}...")
        end

        it "ends in a single ellipsis at the featured card limit" do
          product.update!(description: "<p>#{"a" * 296}. More text follows here.</p>")

          result = described_class.new(product:).for_web(description_max_length: described_class::FEATURED_DESCRIPTION_MAX_LENGTH)

          expect(result[:description]).to eq("#{"a" * 296}...")
        end
      end

      it "excludes description when compute_description is false" do
        result = described_class.new(product:).for_web(compute_description: false)

        expect(result).not_to have_key(:description)
      end

      context "when compute_inventory is false" do
        let(:product) { create(:product, unique_permalink: "test", name: "hello", user: creator, max_purchase_count: 10) }

        it "sets quantity_remaining to nil and is_sales_limited to false" do
          result = described_class.new(product:).for_web(compute_inventory: false)

          expect(result[:quantity_remaining]).to be_nil
          expect(result[:is_sales_limited]).to eq(false)
        end
      end

      context "when compute_inventory is true (default)" do
        let(:product) { create(:product, unique_permalink: "test", name: "hello", user: creator, max_purchase_count: 10) }

        it "computes quantity_remaining and is_sales_limited" do
          result = described_class.new(product:).for_web(compute_inventory: true)

          expect(result[:quantity_remaining]).to eq(10)
          expect(result[:is_sales_limited]).to eq(true)
        end
      end
    end

    describe "N+1 query prevention" do
      let(:creator_with_domain) do
        creator = create(:user)
        create(:custom_domain, user: creator, domain: "creator-#{SecureRandom.hex(4)}.example.com")
        creator
      end

      def capture_queries
        queries = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
          next if payload[:name] == "SCHEMA"
          next if payload[:cached]
          sql = payload[:sql]
          next unless sql.start_with?("SELECT")
          queries << sql
        end
        begin
          yield
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end
        queries
      end

      describe "shop-wide sale" do
        let(:seller) { create(:user) }
        let(:product) { create(:product, user: seller, price_cents: 2000) }
        let!(:sale) { seller.offer_codes.create!(code: "BF30", amount_percentage: 30, universal: true, products: [], auto_apply: true, sale_label: "Black Friday") }

        before { Current.reset }

        it "prices the card with the auto-applied code and carries its label" do
          props = described_class.new(product:).for_web
          expect(props).to include(price_cents: 1400, original_price_cents: 2000, sale_label: "Black Friday")
        end

        it "falls back to the default label when the code has none" do
          sale.update!(sale_label: nil)
          Current.reset
          expect(described_class.new(product:).for_web[:sale_label]).to eq("Sale")
        end

        it "omits the label when a per-product default produced the price" do
          product.update!(default_offer_code: seller.offer_codes.create!(code: "OWN10", amount_percentage: 10, products: [product]))
          props = described_class.new(product:).for_web
          expect(props).to include(price_cents: 1800, original_price_cents: 2000)
          expect(props).not_to have_key(:sale_label)
        end

        it "omits the label when the code does not discount the card price" do
          sale.update!(minimum_quantity: 2)
          Current.reset
          props = described_class.new(product:).for_web
          expect(props[:price_cents]).to eq(2000)
          expect(props).not_to have_key(:sale_label)
        end
      end

      it "resolves every seller's auto-applied code and products' own defaults in a fixed number of queries" do
        add_sellers = lambda do |count|
          Array.new(count) do |i|
            seller = create(:user)
            product = create(:product, user: seller, price_cents: 1000)
            if i.even?
              code = seller.offer_codes.create!(code: "SHOP#{seller.id}", amount_percentage: 20, universal: true, products: [], auto_apply: true)
              code.excluded_products << create(:product, user: seller)
              product.update!(default_offer_code: seller.offer_codes.create!(code: "OWN#{seller.id}", amount_percentage: 50, products: [product]))
            end
            product
          end
        end
        render_cards = lambda do |products|
          Current.reset
          cards = nil
          queries = capture_queries do
            loaded = Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: products.map(&:id)).order(:id).to_a
            cards = loaded.map { |product| described_class.new(product:).for_web(compute_description: false, compute_inventory: false) }
          end
          [cards, queries.grep(/offer_code/)]
        end

        products = add_sellers.call(2)
        cards, few = render_cards.call(products)
        expect(cards.map { _1[:price_cents] }).to eq([500, 1000])

        products += add_sellers.call(4)
        cards, many = render_cards.call(products)
        expect(cards.map { _1[:price_cents] }).to eq([500, 1000] * 3)
        expect(many.size).to eq(few.size)
      end

      # Thumbnail already passed before the cover/avatar preload landed; it stays as a
      # guard so nobody trims the shared preload graph.
      %i[thumbnail cover avatar].each do |source|
        it "does not query persisted #{source} variants while rendering cards" do
          products = Array.new(2) do
            seller = create(:user)
            product = create(:product, user: seller)
            case source
            when :thumbnail
              create(:thumbnail, product:).thumbnail_variant
            when :cover
              create(:asset_preview, link: product).generate_retina_variant!
            when :avatar
              seller.avatar.attach(io: File.open(Rails.root.join("spec/support/fixtures/smilie.png")), filename: "smilie.png", content_type: "image/png")
              seller.avatar_variant
            end
            product
          end
          expected = products.map do |product|
            described_class.new(product: product.reload).for_web(compute_description: false, compute_inventory: false)
          end
          Rails.cache.clear
          loaded = Link.where(id: products.map(&:id)).order(:id).includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).to_a
          cards = nil
          queries = capture_queries do
            ActiveRecord::Base.uncached do
              cards = loaded.map { |product| described_class.new(product:).for_web(compute_description: false, compute_inventory: false) }
            end
          end

          expect(cards).to eq(expected)
          expect(cards.all? { |card| (source == :avatar ? card.dig(:seller, :avatar_url) : card[:thumbnail_url]).present? }).to eq(true)
          expect(queries.grep(/FROM `active_storage_/)).to be_empty
        end
      end

      it "does not issue per-row queries for preloaded associations" do
        # Mix of product shapes: digital, physical (skus), variant categories,
        # rentable. Each exercises a different ASSOCIATIONS branch.
        physical = create(:physical_product, user: creator_with_domain)
        digital = create(:product, user: creator_with_domain)
        variant_category = create(:variant_category, link: digital)
        create(:variant, variant_category:)
        create(:variant, variant_category:)

        ids = [physical.id, digital.id]
        loaded_products = Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: ids).to_a
        # Pre-warm caches (e.g. CDN configs, currency rate fetches) so we do not
        # count one-shot setup queries as N+1.
        loaded_products.each do |product|
          described_class.new(product:).for_web(request:, show_seller: true, compute_description: false, compute_inventory: false)
        end

        queries = capture_queries do
          loaded_products = Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: ids).to_a
          loaded_products.each do |product|
            described_class.new(product:).for_web(request:, show_seller: true, compute_description: false, compute_inventory: false)
          end
        end

        # If any caller drops back to `.where` on a preloaded association
        # (Antipattern 1), these patterns will fire once per product.
        # Note: `custom_domains` is intentionally NOT in this list. The
        # preload itself issues `WHERE user_id = N` when all products in
        # the fixture share one creator, which matches a naive regex —
        # but with only one creator there's no N to multiply against.
        per_row_patterns = [
          [/FROM `prices`.*WHERE `prices`\.`link_id` = \d+/, "prices"],
          [/FROM `base_variants`.*WHERE.*`link_id` = \d+/, "base_variants (skus)"],
          [/FROM `variant_categories`.*WHERE.*`link_id` = \d+/, "variant_categories"],
        ]
        per_row_patterns.each do |pattern, label|
          hits = queries.grep(pattern)
          expect(hits).to be_empty,
                          "Expected no per-row #{label} queries, got #{hits.size}:\n#{hits.join("\n")}"
        end
      end

      it "does not issue per-row tier-price queries for tiered memberships" do
        recurrence_price_values = [
          { "monthly" => { enabled: true, price_cents: 5_00 }, "yearly" => { enabled: true, price_cents: 50_00 } },
          { "monthly" => { enabled: true, price_cents: 10_00 }, "yearly" => { enabled: true, price_cents: 100_00 } },
        ]
        products = Array.new(2) do
          create(:membership_product_with_preset_tiered_pricing,
                 user: creator_with_domain, recurrence_price_values:,
                 subscription_duration: "yearly")
        end

        ids = products.map(&:id)
        # Pre-warm.
        Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: ids).to_a.each do |product|
          described_class.new(product:).for_web(request:, show_seller: true, compute_description: false, compute_inventory: false)
        end

        queries = capture_queries do
          loaded = Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: ids).to_a
          loaded.each do |product|
            described_class.new(product:).for_web(request:, show_seller: true, compute_description: false, compute_inventory: false)
          end
        end

        # Antipattern 6: per-row VariantPrice / customizable_price lookups
        # under tiers. The preload `tiers: :alive_prices` plus the
        # `loaded?` guards on Link#has_customizable_price_option? and
        # Product::Prices#lowest_tier_price should batch these into the
        # initial `WHERE variant_id IN (...)` and never fire per-row.
        per_row_patterns = [
          [/FROM `prices` WHERE `prices`\.`variant_id` = \d+/, "tier prices (variant_id = N)"],
          [/FROM `base_variants`.*customizable_price/, "base_variants customizable_price"],
        ]
        per_row_patterns.each do |pattern, label|
          hits = queries.grep(pattern)
          expect(hits).to be_empty,
                          "Expected no per-row #{label} queries, got #{hits.size}:\n#{hits.join("\n")}"
        end
      end

      it "does not issue per-row bundle inventory queries when computing inventory" do
        bundles = Array.new(2) { create(:product, :bundle, user: creator_with_domain) }

        ids = bundles.map(&:id)
        # Pre-warm caches so we do not count one-shot setup queries as N+1.
        Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: ids).to_a.each do |product|
          described_class.new(product:).for_web(request:, show_seller: true, compute_description: false, compute_inventory: true)
        end

        queries = capture_queries do
          loaded = Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: ids).to_a
          loaded.each do |product|
            described_class.new(product:).for_web(request:, show_seller: true, compute_description: false, compute_inventory: true)
          end
        end

        # `Link#remaining_for_sale_count` walks `bundle_products` (and each
        # bundled product/variant) to compute the minimum bundle inventory.
        # Without preloading these, ActiveRecord fires one query per bundle in
        # the result set (`WHERE bundle_id = N`), the N+1 from GUMROAD-SQ.
        bundles.each do |bundle|
          pattern = /FROM `bundle_products`.*WHERE `bundle_products`\.`bundle_id` = #{bundle.id}\b/
          hits = queries.grep(pattern)
          expect(hits).to be_empty,
                          "Expected no per-row bundle_products queries for bundle_id=#{bundle.id}, got #{hits.size}:\n#{hits.join("\n")}"
        end
      end
      it "does not issue per-row installment plan queries while pricing cards for a buyer-local-currency visitor" do
        seller = create(:user, disable_buyer_local_currency: false)
        products = Array.new(2) { create(:product, user: seller, price_cents: 1000, price_currency_type: "usd") }
        allow(GeoIp).to receive(:lookup).and_return(
          GeoIp::Result.new(
            country_name: "France",
            country_code: "FR",
            region_name: nil,
            city_name: nil,
            postal_code: nil,
            latitude: nil,
            longitude: nil
          )
        )
        Feature.activate(:buyer_local_currency)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
        buyer_request = OpenStruct.new(remote_ip: "2.2.2.2", host: "example.com", host_with_port: "example.com",
                                       cookie_jar: {}, params: {})
        ids = products.map(&:id)
        render_cards = lambda do
          Link.includes(*ProductPresenter::ASSOCIATIONS_FOR_CARD).where(id: ids).to_a.each do |product|
            described_class.new(product:).for_web(request: buyer_request, show_seller: true, compute_description: false, compute_inventory: false)
          end
        end

        # Pre-warm the GeoIP and rate lookups so they are not counted as N+1.
        render_cards.call

        queries = capture_queries { render_cards.call }

        # CurrencyHelper#buyer_currency_unquotable_product? reads the plan shape per card.
        per_row = queries.grep(/FROM `product_installment_plans`.*WHERE `product_installment_plans`\.`link_id` = \d+/)
        expect(per_row).to be_empty,
                           "Expected no per-row product_installment_plans queries, got #{per_row.size}:\n#{per_row.join("\n")}"
      end
    end

    context "membership product" do
      let(:product) do
        recurrence_price_values = [
          {
            "monthly" => { enabled: true, price_cents: 10_00 },
            "yearly" => { enabled: true, price_cents: 100_00 }
          },
          {
            "monthly" => { enabled: true, price_cents: 2_99 },
            "yearly" => { enabled: true, price_cents: 19_99 }
          }
        ]
        create(:membership_product_with_preset_tiered_pricing, user: creator, recurrence_price_values:, subscription_duration: "yearly")
      end

      it "includes the lowest tier price for the default subscription duration" do
        data = described_class.new(product:).for_web
        expect(data[:price_cents]).to eq 19_99
      end
    end

    context "with default offer code" do
      let(:product_with_offer_code) { create(:product, unique_permalink: "test_offer", name: "hello with offer", user: creator, price_cents: 10_00) }
      let(:offer_code) { create(:offer_code, user: creator, products: [product_with_offer_code], amount_percentage: 10, amount_cents: nil) }

      before do
        product_with_offer_code.update!(default_offer_code: offer_code)
      end

      it "applies the discount to the price_cents" do
        data = described_class.new(product: product_with_offer_code).for_web
        expect(data[:price_cents]).to eq 9_00 # 1000 - 10% discount = 900
        expect(data[:original_price_cents]).to eq 10_00
      end

      it "takes the discount from the price it shows in the buyer's currency" do
        creator.update!(disable_buyer_local_currency: false)
        allow(Feature).to receive(:active?).and_call_original
        [:buyer_local_currency, Checkout::BuyerCurrencyEligibility::FEATURE_NAME, Checkout::PagePrice::FEATURE_NAME].each do |flag|
          allow(Feature).to receive(:active?).with(flag, creator).and_return(true)
        end
        allow(Checkout::PagePrice).to receive(:stored_rate).with("eur").and_return(BigDecimal("1.17"))
        allow_any_instance_of(described_class).to receive(:buyer_currency_for_ip).and_return("eur")

        data = described_class.new(product: product_with_offer_code).for_web(request:)

        # $10 is €8.55, shown as €9.
        expect(data[:buyer_local_original_price_cents]).to eq 9_00
        expect(data[:buyer_currency_display][:buyer_local_price_cents]).to eq 8_10
      end

      context "when the code is limited to options" do
        let(:category) { create(:variant_category, link: product_with_offer_code) }
        let!(:basic) { create(:variant, variant_category: category, name: "Basic") }
        let!(:pro) { create(:variant, variant_category: category, name: "Pro", price_difference_cents: 5_00) }

        it "does not quote the discount when the lowest-priced option is not eligible" do
          offer_code.update!(variants: [pro])
          data = described_class.new(product: product_with_offer_code.reload).for_web

          expect(data[:price_cents]).to eq 10_00
          expect(data).not_to have_key(:original_price_cents)
        end

        it "quotes the discount when the lowest-priced option is eligible" do
          offer_code.update!(variants: [basic])
          data = described_class.new(product: product_with_offer_code.reload).for_web

          expect(data[:price_cents]).to eq 9_00
          expect(data[:original_price_cents]).to eq 10_00
        end

        it "renders a listing whose product's default code is limited to a SKU" do
          physical = create(:physical_product, user: creator, price_cents: 10_00)
          sku = physical.skus.first || create(:sku, link: physical)
          code = create(:offer_code, user: creator, products: [physical], amount_percentage: 50, amount_cents: nil, variants: [sku])
          physical.update!(default_offer_code: code)
          loaded = Link.includes(ProductPresenter::Card::ASSOCIATIONS).find(physical.id)

          expect(described_class.new(product: loaded).for_web[:price_cents]).to eq 5_00
        end

        it "quotes the discount for a tiered membership only when its lowest tier is eligible" do
          membership = create(:membership_product_with_preset_tiered_pricing, user: creator)
          lowest_tier, other_tier = membership.tiers.sort_by { |tier| tier.prices.alive.is_buy.minimum(:price_cents) }
          code = create(:offer_code, user: creator, products: [membership], amount_percentage: 50, amount_cents: nil, variants: [other_tier])
          membership.update!(default_offer_code: code)
          base = membership.display_price_cents(for_default_duration: true)

          expect(described_class.new(product: membership.reload).for_web[:price_cents]).to eq base

          code.update!(variants: [lowest_tier])
          expect(described_class.new(product: membership.reload).for_web[:price_cents]).to eq base - (base * 0.5).round
        end

        it "quotes the discount when the code covers any of several tiers tied at the lowest price" do
          membership = create(:membership_product_with_preset_tiered_pricing, user: creator)
          lowest_tier, other_tier = membership.tiers.sort_by { |tier| tier.prices.alive.is_buy.minimum(:price_cents) }
          lowest_cents = lowest_tier.prices.alive.is_buy.minimum(:price_cents)
          other_tier.prices.alive.is_buy.update_all(price_cents: lowest_cents)
          code = create(:offer_code, user: creator, products: [membership], amount_percentage: 50, amount_cents: nil, variants: [other_tier])
          membership.update!(default_offer_code: code)
          base = membership.reload.display_price_cents(for_default_duration: true)

          expect(described_class.new(product: membership.reload).for_web[:price_cents]).to eq base - (base * 0.5).round
        end
      end

      it "does not show original price for zero discount" do
        offer_code.update!(amount_percentage: 0)
        data = described_class.new(product: product_with_offer_code).for_web
        expect(data[:price_cents]).to eq 10_00
        expect(data).not_to have_key(:original_price_cents)
      end

      it "does not apply the discount when the offer code has expired" do
        offer_code.update!(valid_at: 2.days.ago, expires_at: 1.day.ago)
        data = described_class.new(product: product_with_offer_code).for_web
        expect(data[:price_cents]).to eq 10_00
        expect(data).not_to have_key(:original_price_cents)
      end

      it "does not apply the discount when the offer code is not yet active" do
        offer_code.update!(valid_at: 1.day.from_now, expires_at: 2.days.from_now)
        data = described_class.new(product: product_with_offer_code).for_web
        expect(data[:price_cents]).to eq 10_00
        expect(data).not_to have_key(:original_price_cents)
      end

      it "does not apply existing-customer-only discounts to anonymous cards" do
        offer_code.update!(existing_customers_only: true, ownership_products: [product_with_offer_code])

        data = described_class.new(product: product_with_offer_code).for_web
        expect(data[:price_cents]).to eq 10_00
        expect(data).not_to have_key(:original_price_cents)
      end
    end
  end

  describe "#for_email" do
    it "returns the necessary properties for an email product card" do
      expect(described_class.new(product:).for_email).to eq(
        {
          name: product.name,
          thumbnail_url: ActionController::Base.helpers.image_url("native_types/thumbnails/digital.png"),
          url: short_link_url(product.general_permalink, host: "http://#{creator.username}.test.gumroad.com:31337"),
          seller: {
            name: creator.name,
            profile_url: creator.profile_url,
            avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
          },
        }
      )
    end
  end
end
