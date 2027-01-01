# frozen_string_literal: true

require "spec_helper"

describe Pages::ProductPrices do
  let(:seller) { create(:user, disable_buyer_local_currency: false) }
  let!(:product) { create(:product, user: seller, name: "Quicklauncher", price_cents: 1400, price_currency_type: "usd") }
  let(:french_ip) { "2.2.2.2" }
  let(:us_ip) { "8.8.8.8" }

  # Stubbed rather than Feature.activate'd: Flipper's adapter is Redis, which is shared with
  # every other spec process on the machine, so writing the flag globally makes these examples
  # depend on — and interfere with — unrelated runs.
  def enable_buyer_local_currency(for_seller = seller, charging: false, subscriptions: false)
    allow(Feature).to receive(:active?).and_call_original
    allow(Feature).to receive(:active?).with(:buyer_local_currency, for_seller).and_return(true)
    # Both rollout flags are stubbed in the off states too — a fall-through to and_call_original
    # reads shared Redis, where another spec process can have enabled them for the same actor.
    allow(Feature).to receive(:active?).with(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, for_seller).and_return(charging || subscriptions)
    allow(Feature).to receive(:active?).with(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, for_seller).and_return(subscriptions)
  end

  def stub_geoip(ip, country_code)
    allow(GeoIp).to receive(:lookup).with(ip).and_return(
      GeoIp::Result.new(
        country_name: country_code,
        country_code:,
        region_name: nil,
        city_name: nil,
        postal_code: nil,
        latitude: nil,
        longitude: nil
      )
    )
  end

  # The acceptance bar for localization is the native card: both surfaces must show one
  # product in one currency. The card reads the visitor from request.remote_ip.
  def native_card_props(product, ip)
    request = ActionDispatch::TestRequest.create("REMOTE_ADDR" => ip)
    ProductPresenter::Card.new(product:).for_web(request:)
  end

  describe ".build" do
    it "keys entries by the product's permalink" do
      expect(described_class.build(seller, ip: nil).keys).to eq([product.general_permalink])
    end

    it "uses the custom permalink when the product has one" do
      product.update!(custom_permalink: "quicklauncher")

      expect(described_class.build(seller, ip: nil).keys).to eq(["quicklauncher"])
    end

    it "emits the seller's own price when the visitor's currency cannot be resolved" do
      entry = described_class.build(seller, ip: nil)[product.general_permalink]

      expect(entry).to eq(price: "$14", price_cents: 1400, currency_code: "usd", localized: false)
    end

    it "emits the visitor's currency when the seller is opted in and the buyer is elsewhere" do
      enable_buyer_local_currency
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      entry = described_class.build(seller, ip: french_ip)[product.general_permalink]

      expect(entry).to eq(price: "€11.20", price_cents: 1120, currency_code: "eur", localized: true)
    end

    it "falls back to the seller's price when the creator has opted out of buyer-local currency" do
      enable_buyer_local_currency
      seller.update!(disable_buyer_local_currency: true)
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      entry = described_class.build(seller, ip: french_ip)[product.general_permalink]

      expect(entry).to eq(price: "$14", price_cents: 1400, currency_code: "usd", localized: false)
    end

    it "falls back to the seller's price when no exchange rate is cached" do
      enable_buyer_local_currency
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(nil)

      entry = described_class.build(seller, ip: french_ip)[product.general_permalink]

      expect(entry[:localized]).to be(false)
      expect(entry[:currency_code]).to eq("usd")
    end

    it "keeps the pay-what-you-want indicator on a localized price" do
      product.update!(customizable_price: true)
      enable_buyer_local_currency
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      entry = described_class.build(seller, ip: french_ip)[product.general_permalink]

      expect(entry[:price]).to eq("€11.20+")
    end

    # While charging is display-only, buyer_currency_settleable? accepts every shape, so the
    # native card localizes a membership (recurrence wording rendered client-side). This blob
    # must localize it too — with the suffix composed into the string — or one screen shows
    # the same membership in two currencies.
    it "localizes a membership, recurrence wording included, while charging is display-only" do
      membership = create(:membership_product, user: seller, price_cents: 500)
      enable_buyer_local_currency
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))
      allow_any_instance_of(ProductPresenter::Card).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      entry = described_class.build(seller, ip: french_ip)[membership.general_permalink]
      native = native_card_props(membership, french_ip)

      expect(entry.except(:options)).to eq(price: "€4 a month", price_cents: 400, currency_code: "eur", localized: true)
      expect(entry[:price_cents]).to eq(native[:buyer_local_price_cents])
      expect(entry[:currency_code]).to eq(native[:buyer_currency_display][:buyer_currency_shown])
    end

    # Once charging is enforced, a USD buyer is a case buyer_currency_settleable? accepts even
    # outside the subscriptions ramp — the charge is created in USD through the same cached
    # rate, so the converted price is the amount charged. The native card already localized
    # this; the blob kept the membership in GBP on the same screen.
    it "shows a US buyer a GBP membership in USD once charging is enforced, matching the native card" do
      membership = create(:membership_product, user: seller, price_cents: 500, price_currency_type: "gbp")
      enable_buyer_local_currency(charging: true)
      stub_geoip(us_ip, "US")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("1.25"))
      allow_any_instance_of(ProductPresenter::Card).to receive(:buyer_local_currency_rate).and_return(BigDecimal("1.25"))

      entry = described_class.build(seller, ip: us_ip)[membership.general_permalink]
      native = native_card_props(membership, us_ip)

      expect(entry.except(:options)).to eq(price: "$6.25 a month", price_cents: 625, currency_code: "usd", localized: true)
      expect(entry[:price_cents]).to eq(native[:buyer_local_price_cents])
      expect(entry[:currency_code]).to eq(native[:buyer_currency_display][:buyer_currency_shown])
    end

    # With the seller in the subscriptions ramp, checkout quotes a plain membership in the
    # buyer's own currency and renewals reuse the amount fixed at signup — so the card
    # localizes it for every buyer, and this blob must follow.
    it "localizes a membership for a non-USD buyer once the seller is in the subscriptions ramp" do
      membership = create(:membership_product, user: seller, price_cents: 500)
      enable_buyer_local_currency(charging: true, subscriptions: true)
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))
      allow_any_instance_of(ProductPresenter::Card).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      entry = described_class.build(seller, ip: french_ip)[membership.general_permalink]
      native = native_card_props(membership, french_ip)

      expect(entry.except(:options)).to eq(price: "€4 a month", price_cents: 400, currency_code: "eur", localized: true)
      expect(entry[:price_cents]).to eq(native[:buyer_local_price_cents])
      expect(entry[:currency_code]).to eq(native[:buyer_currency_display][:buyer_currency_shown])
    end

    # Outside the ramp, a non-USD buyer's membership is still charged canonical USD, so a
    # converted price would be a number no buyer pays. The card withholds the local price
    # there — so must this.
    it "keeps a membership on the seller's price for a non-USD buyer outside the subscriptions ramp" do
      membership = create(:membership_product, user: seller, price_cents: 500)
      enable_buyer_local_currency(charging: true)
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))
      allow_any_instance_of(ProductPresenter::Card).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      entry = described_class.build(seller, ip: french_ip)[membership.general_permalink]
      native = native_card_props(membership, french_ip)

      expect(entry.except(:options)).to eq(price: "$5 a month", price_cents: 500, currency_code: "usd", localized: false)
      expect(native[:buyer_currency_display][:display_mode]).to eq("default")
      expect(native[:buyer_local_price_cents]).to be_nil
    end

    it "keeps the fixed-term wording on a localized membership" do
      once = create(:membership_product, user: seller, price_cents: 500)
      once.update!(duration_in_months: 1)
      fixed = create(:membership_product, user: seller, price_cents: 700)
      fixed.update!(duration_in_months: 6)
      enable_buyer_local_currency
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      prices = described_class.build(seller, ip: french_ip)

      expect(prices[once.general_permalink][:price]).to eq("€4 once")
      expect(prices[fixed.general_permalink][:price]).to eq("€5.60 a month x 6")
    end

    # A membership lasting exactly one recurrence period charges once, and a longer fixed term
    # renews a known number of times; the native card says "once" / "a month x 6" for these,
    # and an open-ended "a month" here would misstate the buyer's commitment.
    it "labels fixed-length memberships the way the native card does" do
      once = create(:membership_product, user: seller, price_cents: 500)
      once.update!(duration_in_months: 1)
      fixed = create(:membership_product, user: seller, price_cents: 700)
      fixed.update!(duration_in_months: 6)

      prices = described_class.build(seller, ip: nil)

      expect(prices[once.general_permalink][:price]).to eq("$5 once")
      expect(prices[fixed.general_permalink][:price]).to eq("$7 a month x 6")
    end

    it "labels a membership whose seller preselects renewing as open-ended, the way the native card does" do
      membership = create(:membership_product, user: seller, price_cents: 700, duration_in_months: 6,
                                               membership_length_choice_enabled: true, membership_renews_by_default: true)
      Feature.activate_user(:membership_length_choice, seller)

      expect(described_class.build(seller, ip: nil)[membership.general_permalink][:price]).to eq("$7 a month")
      expect(native_card_props(membership, nil)[:duration_in_months]).to be_nil
    end

    # display_price_cents defaults to the cheapest amount across every enabled recurrence, while
    # the wording comes from the default recurrence. On a yearly-default membership that pairs a
    # monthly amount with "a year", so the storefront quotes a price no buyer is charged and
    # disagrees with the native card, which passes for_default_duration.
    it "quotes a tiered membership at its default recurrence, matching the native card" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller,
                                                                          subscription_duration: :yearly,
                                                                          recurrence_price_values: [
                                                                            { monthly: { enabled: true, price_cents: 4_00 },
                                                                              yearly: { enabled: true, price_cents: 40_00 } },
                                                                            { monthly: { enabled: true, price_cents: 9_00 },
                                                                              yearly: { enabled: true, price_cents: 90_00 } },
                                                                          ])

      entry = described_class.build(seller, ip: nil)[membership.general_permalink]
      native = ProductPresenter::Card.new(product: membership.reload).for_web

      expect(entry[:price_cents]).to eq(4000)
      expect(entry[:price]).to eq("$40+ a year")
      expect(entry[:price_cents]).to eq(native[:price_cents])
    end

    # discounted_price_cents reads default_offer_code for every product, so a profile whose
    # products are all discounted issues one offer-code query per product unless it is preloaded —
    # on an uncached public page rendered up to MAX_ITEMS times. The other two are the codes'
    # option scope (offer_codes_variants) and the seller's auto-applied code, each loaded once.
    it "loads the default offer codes in a fixed number of queries regardless of how many products carry one" do
      offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product])
      product.update!(default_offer_code: offer_code)
      3.times do |i|
        extra = create(:product, user: seller, price_cents: 1000)
        code = seller.offer_codes.create!(code: "off#{i}", amount_percentage: 10, products: [extra])
        extra.update!(default_offer_code: code)
      end

      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        queries << payload[:sql] if payload[:sql].include?("offer_codes") && payload[:name] != "SCHEMA"
      end
      described_class.build(seller, ip: nil)
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(queries.size).to eq(3)
    end

    it "hands spent capped defaults over to the auto-applied code without a per-product uses read" do
      seller.offer_codes.create!(code: "shop", amount_percentage: 20, universal: true, products: [], auto_apply: true)
      add_spent_default = lambda do |target|
        code = seller.offer_codes.create!(code: "own#{target.id}", amount_percentage: 50, products: [target], max_purchase_count: 1)
        target.update!(default_offer_code: code)
        create(:purchase, link: target, offer_code: code, seller:)
      end
      add_spent_default.call(product)
      count_queries = lambda do
        Current.reset
        queries = 0
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          queries += 1 unless payload[:name] == "SCHEMA"
        end
        prices = described_class.build(seller, ip: nil)
        ActiveSupport::Notifications.unsubscribe(subscriber)
        [prices, queries]
      end

      prices, few = count_queries.call
      expect(prices[product.general_permalink][:price_cents]).to eq(1120)

      3.times { add_spent_default.call(create(:product, user: seller, price_cents: 1000)) }
      prices, many = count_queries.call

      expect(prices.values.map { _1[:price_cents] }).to contain_exactly(1120, 800, 800, 800)
      expect(many).to eq(few)
    end

    it "prices every product with a shop-wide auto-applied code in a fixed number of queries" do
      seller.offer_codes.create!(code: "shop", amount_percentage: 50, universal: true, products: [], auto_apply: true)
      Current.reset

      queries = []
      count = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("offer_codes") && payload[:name] != "SCHEMA" }
      baseline = ActiveSupport::Notifications.subscribed(count, "sql.active_record") { described_class.build(seller, ip: nil) }
      expect(baseline[product.general_permalink][:price_cents]).to eq(700)
      few = queries.size

      3.times { create(:product, user: seller, price_cents: 1000) }
      queries.clear
      Current.reset
      ActiveSupport::Notifications.subscribed(count, "sql.active_record") { described_class.build(seller, ip: nil) }

      expect(queries.size).to eq(few)
    end

    it "quotes the discount only when the code covers the lowest-priced option" do
      category = create(:variant_category, link: product)
      basic = create(:variant, variant_category: category, name: "Basic")
      pro = create(:variant, variant_category: category, name: "Pro", price_difference_cents: 500)
      offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product], variants: [pro])
      product.update!(default_offer_code: offer_code)

      expect(described_class.build(seller, ip: nil)[product.general_permalink][:price_cents]).to eq(1400)

      offer_code.update!(variants: [basic])
      expect(described_class.build(seller, ip: nil)[product.general_permalink][:price_cents]).to eq(700)
    end

    it "prices a page whose default codes are limited to options, SKUs included, without a query per product" do
      count_queries = lambda do
        queries = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          queries << payload[:sql] if payload[:name] != "SCHEMA" && payload[:sql].match?(/FROM `(base_variants|variant_categories|offer_codes_variants)`/)
        end
        described_class.build(seller, ip: nil)
        ActiveSupport::Notifications.unsubscribe(subscriber)
        queries.size
      end
      scoped_product = lambda do |code|
        extra = create(:product, user: seller, price_cents: 1000)
        option = create(:variant, variant_category: create(:variant_category, link: extra))
        extra.update!(default_offer_code: seller.offer_codes.create!(code:, amount_percentage: 10, products: [extra], variants: [option]))
      end
      physical = create(:physical_product, user: seller, price_cents: 1000)
      sku = physical.skus.first || create(:sku, link: physical)
      physical.update!(default_offer_code: seller.offer_codes.create!(code: "skucode", amount_percentage: 50, products: [physical], variants: [sku]))
      scoped_product.call("opt0")
      baseline = count_queries.call

      3.times { |i| scoped_product.call("more#{i}") }

      expect(count_queries.call).to eq(baseline)
      expect(described_class.build(seller, ip: nil)[physical.general_permalink][:price_cents]).to eq(500)
    end

    it "takes the default offer code off, so the card cannot quote a price checkout would not honor" do
      offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product])
      product.update!(default_offer_code: offer_code)

      entry = described_class.build(seller, ip: nil)[product.general_permalink]

      expect(entry).to eq(price: "$7", price_cents: 700, currency_code: "usd", localized: false,
                          original_price: "$14", original_price_cents: 1400)
    end

    # The native page shows the quantity-one price undiscounted when the code needs a larger
    # quantity (ProductProps#discounted_price_cents re-guards on the actual quantity), so a
    # discounted card here would promise a price the default buy click does not get.
    it "leaves a quantity-minimum code on, matching the native page's quantity-one price" do
      offer_code = seller.offer_codes.create!(code: "bulk", amount_percentage: 50, products: [product],
                                              minimum_quantity: 2)
      product.update!(default_offer_code: offer_code)

      entry = described_class.build(seller, ip: nil)[product.general_permalink]

      expect(entry[:price_cents]).to eq(1400)
      expect(entry).not_to have_key(:original_price)
    end

    # One grouped purchases aggregate for ALL capped default codes on the page — distinct or
    # shared — is what keeps the uses check affordable when every product on a 100-item embed
    # carries its own code.
    it "resolves every capped default code's remaining uses in one query" do
      extras = create_list(:product, 2, user: seller, price_cents: 1000)
      shared = seller.offer_codes.create!(code: "cap", amount_percentage: 10,
                                          products: [product, extras.first], max_purchase_count: 5)
      distinct = seller.offer_codes.create!(code: "cap2", amount_percentage: 10,
                                            products: [extras.last], max_purchase_count: 5)
      [product, extras.first].each { _1.update!(default_offer_code: shared) }
      extras.last.update!(default_offer_code: distinct)

      sums = 0
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        sums += 1 if payload[:sql].include?("SUM") && payload[:sql].include?("purchases")
      end
      described_class.build(seller, ip: nil)
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(sums).to eq(1)
    end

    # Purchase::CreateService raises when the eligible cart is below the code's minimum amount,
    # so a one-product quote may only show the discount when that product alone clears it.
    it "honors a spend minimum: skipped below it, applied at or above it" do
      offer_code = seller.offer_codes.create!(code: "spend", amount_percentage: 50, products: [product],
                                              minimum_amount_cents: 5000)
      product.update!(default_offer_code: offer_code)

      expect(described_class.build(seller, ip: nil)[product.general_permalink][:price_cents]).to eq(1400)

      offer_code.update!(minimum_amount_cents: 1400)
      expect(described_class.build(seller, ip: nil)[product.general_permalink][:price_cents]).to eq(700)
    end

    # The default association is a plain belongs_to, so drifted states stay loaded: a code
    # soft-deleted around the write-time guard, or a fixed-cents code left behind by a product
    # currency change. Checkout's find_offer_code refuses both, so the quote must too.
    it "ignores a soft-deleted default code" do
      offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product])
      product.update!(default_offer_code: offer_code)
      offer_code.update_columns(deleted_at: Time.current)

      expect(described_class.build(seller, ip: nil)[product.general_permalink][:price_cents]).to eq(1400)
    end

    it "ignores a fixed discount whose currency no longer matches the product" do
      offer_code = seller.offer_codes.create!(code: "five", amount_cents: 500, currency_type: "usd", products: [product])
      product.update!(default_offer_code: offer_code)
      offer_code.update_columns(currency_type: "eur")

      expect(described_class.build(seller, ip: nil)[product.general_permalink][:price_cents]).to eq(1400)
    end

    # However high the cap, the check reads redemptions actually made, so a spent code is
    # spent at any cap size. A cap large enough to look like "unlimited" is not a licence to
    # quote a price checkout rejects.
    it "leaves an exhausted default offer code on the shelf however large its cap" do
      offer_code = seller.offer_codes.create!(code: "big", amount_percentage: 50, products: [product],
                                              max_purchase_count: 10_001)
      product.update!(default_offer_code: offer_code)
      create(:purchase, link: product, offer_code:, seller:, quantity: 10_001)

      entry = described_class.build(seller, ip: nil)[product.general_permalink]

      expect(entry[:price_cents]).to eq(1400)
      expect(entry).not_to have_key(:original_price)
    end

    it "keeps the discount on a high-capped code with uses remaining" do
      offer_code = seller.offer_codes.create!(code: "big", amount_percentage: 50, products: [product],
                                              max_purchase_count: 10_001)
      product.update!(default_offer_code: offer_code)

      expect(described_class.build(seller, ip: nil)[product.general_permalink][:price_cents]).to eq(700)
    end

    # Checkout rejects a code whose use cap is spent, so subtracting it here would advertise a
    # sale price and strikethrough the buyer is never charged.
    it "leaves an exhausted default offer code on the shelf" do
      offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product],
                                              max_purchase_count: 2)
      product.update!(default_offer_code: offer_code)
      create_list(:purchase, 2, link: product, offer_code:, seller:)

      entry = described_class.build(seller, ip: nil)[product.general_permalink]

      expect(entry[:price_cents]).to eq(1400)
      expect(entry).not_to have_key(:original_price)
    end

    it "leaves an existing-customers-only code on, since a first-time visitor does not get it" do
      owned = create(:product, user: seller)
      offer_code = seller.offer_codes.create!(code: "loyal", amount_percentage: 50, products: [product],
                                              existing_customers_only: true, ownership_products: [owned])
      product.update!(default_offer_code: offer_code)

      entry = described_class.build(seller, ip: nil)[product.general_permalink]

      expect(entry[:price_cents]).to eq(1400)
      # An ignored code is not a sale: no original price, or a page would strike through the
      # very number it is charging.
      expect(entry).not_to have_key(:original_price)
    end

    it "localizes the discounted price, and the original it is marked down from, through one rate" do
      offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product])
      product.update!(default_offer_code: offer_code)
      enable_buyer_local_currency
      stub_geoip(french_ip, "FR")
      allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

      entry = described_class.build(seller, ip: french_ip)[product.general_permalink]

      expect(entry).to eq(price: "€5.60", price_cents: 560, currency_code: "eur", localized: true,
                          original_price: "€11.20", original_price_cents: 1120)
    end

    it "shows the prices the checkout charges when the seller's pages use them" do
      offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product])
      product.update_columns(price_cents: 25_00)
      product.default_price.update_columns(price_cents: 25_00)
      product.update!(default_offer_code: offer_code)
      enable_buyer_local_currency(charging: true)
      allow(Feature).to receive(:active?).with(Checkout::PagePrice::FEATURE_NAME, seller).and_return(true)
      allow(Checkout::PagePrice).to receive(:stored_rate).with("eur").and_return(BigDecimal("1.25"))
      stub_geoip(french_ip, "FR")

      # $12.50 is EUR 10.00 and $25.00 is EUR 20.00 at 1.25 dollars per euro. The first gets
      # the ending of $12.50 when that is close enough.
      page_price = CurrencyHelper.instance_method(:buyer_currency_page_price).bind_call(described_class.new(seller, ip: french_ip), product:, buyer_currency: "eur")
      entry = described_class.build(seller, ip: french_ip)[product.general_permalink]

      expect(entry).to include(localized: true, currency_code: "eur",
                               price_cents: page_price.amount_cents(12_50),
                               original_price_cents: page_price.amount_cents(25_00))
      expect(entry[:original_price_cents]).to eq(20_00)
    end

    describe "options" do
      let(:tier_prices) do
        [
          { monthly: { enabled: true, price_cents: 4_00 }, yearly: { enabled: true, price_cents: 40_00 } },
          { monthly: { enabled: true, price_cents: 9_00 }, yearly: { enabled: true, price_cents: 90_00 } },
        ]
      end

      def add_versions(to_product)
        category = create(:variant_category, link: to_product)
        basic = create(:variant, variant_category: category, name: "Basic")
        pro = create(:variant, variant_category: category, name: "Pro", price_difference_cents: 600)
        [basic, pro]
      end

      it "prices every tier at the default recurrence, in option order" do
        membership = create(:membership_product_with_preset_tiered_pricing, user: seller, subscription_duration: :yearly,
                                                                            recurrence_price_values: tier_prices)
        first_tier, second_tier = membership.tiers.sort_by(&:id)

        entry = described_class.build(seller, ip: nil)[membership.general_permalink]

        expect(entry.except(:options)).to eq(price: "$40+ a year", price_cents: 4000, currency_code: "usd", localized: false)
        expect(entry[:options]).to eq([
                                        { id: first_tier.external_id, name: "First Tier", price: "$40 a year", price_cents: 4000, currency_code: "usd", localized: false },
                                        { id: second_tier.external_id, name: "Second Tier", price: "$90 a year", price_cents: 9000, currency_code: "usd", localized: false },
                                      ])
      end

      it "omits a tier with no price at the default recurrence" do
        membership = create(:membership_product_with_preset_tiered_pricing, user: seller, subscription_duration: :yearly,
                                                                            recurrence_price_values: tier_prices)
        membership.tiers.find_by!(name: "Second Tier").alive_prices.find_by!(recurrence: "yearly").mark_deleted!

        entry = described_class.build(seller, ip: nil)[membership.general_permalink]

        expect(entry[:options].map { _1[:name] }).to eq(["First Tier"])
      end

      it "prices each version as the base price plus its difference" do
        basic, pro = add_versions(product)

        entry = described_class.build(seller, ip: nil)[product.general_permalink]

        expect(entry.except(:options)).to eq(price: "$14", price_cents: 1400, currency_code: "usd", localized: false)
        expect(entry[:options]).to eq([
                                        { id: basic.external_id, name: "Basic", price: "$14", price_cents: 1400, currency_code: "usd", localized: false },
                                        { id: pro.external_id, name: "Pro", price: "$20", price_cents: 2000, currency_code: "usd", localized: false },
                                      ])
      end

      it "discounts only the options an option-scoped default code covers" do
        _basic, pro = add_versions(product)
        offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product], variants: [pro])
        product.update!(default_offer_code: offer_code)

        entry = described_class.build(seller, ip: nil)[product.general_permalink]

        expect(entry.except(:options)).to eq(price: "$14", price_cents: 1400, currency_code: "usd", localized: false)
        expect(entry[:options].first).not_to have_key(:original_price)
        expect(entry[:options].first[:price_cents]).to eq(1400)
        expect(entry[:options].second).to include(price: "$10", price_cents: 1000, original_price: "$20", original_price_cents: 2000)
      end

      it "discounts every option under an unscoped default code" do
        add_versions(product)
        offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product])
        product.update!(default_offer_code: offer_code)

        options = described_class.build(seller, ip: nil)[product.general_permalink][:options]

        expect(options.map { _1.slice(:price, :original_price) }).to eq([{ price: "$7", original_price: "$14" }, { price: "$10", original_price: "$20" }])
      end

      it "localizes each option and its original price through the product's rate" do
        _basic, pro = add_versions(product)
        offer_code = seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product], variants: [pro])
        product.update!(default_offer_code: offer_code)
        enable_buyer_local_currency
        stub_geoip(french_ip, "FR")
        allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

        entry = described_class.build(seller, ip: french_ip)[product.general_permalink]

        expect(entry.except(:options)).to eq(price: "€11.20", price_cents: 1120, currency_code: "eur", localized: true)
        expect(entry[:options].map { _1.except(:id) }).to eq([
                                                               { name: "Basic", price: "€11.20", price_cents: 1120, currency_code: "eur", localized: true },
                                                               { name: "Pro", price: "€8", price_cents: 800, currency_code: "eur", localized: true,
                                                                 original_price: "€16", original_price_cents: 1600 },
                                                             ])
      end

      it "localizes a tier's price with its recurrence wording" do
        membership = create(:membership_product_with_preset_tiered_pricing, user: seller, recurrence_price_values: tier_prices)
        membership.tiers.find_by!(name: "Second Tier").update!(customizable_price: true)
        enable_buyer_local_currency
        stub_geoip(french_ip, "FR")
        allow_any_instance_of(described_class).to receive(:buyer_local_currency_rate).and_return(BigDecimal("0.8"))

        options = described_class.build(seller, ip: french_ip)[membership.general_permalink][:options]

        expect(options.map { _1[:price] }).to eq(["€3.20 a month", "€7.20+ a month"])
      end

      it "adds an options key only to the products that have options" do
        versioned = create(:product, user: seller)
        add_versions(versioned)

        prices = described_class.build(seller, ip: nil)

        expect(prices[versioned.general_permalink]).to have_key(:options)
        expect(prices[product.general_permalink]).not_to have_key(:options)
      end

      it "prices the only option of a single-tier membership and of a product with one version" do
        membership = create(:membership_product, user: seller, price_cents: 500)
        version = create(:variant, variant_category: create(:variant_category, link: product), name: "Pro", price_difference_cents: 600)

        prices = described_class.build(seller, ip: nil)

        tier = membership.reload.option_records.sole
        expect(prices[membership.general_permalink][:options]).to eq([
                                                                       { id: tier.external_id, name: membership.name, price: "$5 a month", price_cents: 500, currency_code: "usd", localized: false },
                                                                     ])
        expect(prices[product.general_permalink][:options]).to eq([
                                                                    { id: version.external_id, name: "Pro", price: "$20", price_cents: 2000, currency_code: "usd", localized: false },
                                                                  ])
      end

      it "prices each SKU as the base price plus its difference" do
        physical = create(:physical_product, user: seller, price_cents: 1000)
        small = create(:sku, link: physical, name: "Small")
        large = create(:sku, link: physical, name: "Large", price_difference_cents: 500)

        options = described_class.build(seller, ip: nil)[physical.general_permalink][:options]

        expect(options).to eq([
                                { id: small.external_id, name: "Small", price: "$10", price_cents: 1000, currency_code: "usd", localized: false },
                                { id: large.external_id, name: "Large", price: "$15", price_cents: 1500, currency_code: "usd", localized: false },
                              ])
      end

      it "names an Untitled version after the product, as the buy button does" do
        category = create(:variant_category, link: product)
        create(:variant, variant_category: category, name: "Untitled")
        create(:variant, variant_category: category, name: "Pro", price_difference_cents: 600)

        options = described_class.build(seller, ip: nil)[product.general_permalink][:options]

        expect(options.map { _1[:name] }).to eq(product.options.map { _1[:name] })
        expect(options.map { _1[:name] }).to eq(["Quicklauncher", "Pro"])
      end

      it "issues the same number of queries however many tiered and versioned products the page holds" do
        count_queries = lambda do
          queries = 0
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            queries += 1 unless payload[:name] == "SCHEMA"
          end
          described_class.build(seller, ip: nil)
          ActiveSupport::Notifications.unsubscribe(subscriber)
          queries
        end
        add_scoped_versions = lambda do |code|
          extra = create(:product, user: seller, price_cents: 1000)
          _basic, pro = add_versions(extra)
          extra.update!(default_offer_code: seller.offer_codes.create!(code:, amount_percentage: 10, products: [extra], variants: [pro]))
        end
        add_skus = lambda do
          physical = create(:physical_product, user: seller, price_cents: 1000)
          create(:sku, link: physical, name: "Small")
          create(:sku, link: physical, name: "Large", price_difference_cents: 500)
        end

        create(:membership_product_with_preset_tiered_pricing, user: seller, recurrence_price_values: tier_prices)
        add_scoped_versions.call("opt0")
        add_skus.call
        baseline = count_queries.call
        3.times do |i|
          create(:membership_product_with_preset_tiered_pricing, user: seller, recurrence_price_values: tier_prices)
          add_scoped_versions.call("more#{i}")
          add_skus.call
        end

        expect(count_queries.call).to eq(baseline)
        expect(described_class.build(seller, ip: nil).values.count { _1[:options]&.size == 2 }).to eq(12)
      end
    end

    it "skips deleted, archived and draft products, matching the gumroad-data payload" do
      create(:product, user: seller, deleted_at: Time.current)
      create(:product, user: seller, archived: true)
      create(:product, user: seller, draft: true)

      expect(described_class.build(seller, ip: nil).keys).to eq([product.general_permalink])
    end

    it "caps the payload at the same limit as the gumroad-data payload" do
      stub_const("Pages::ProfileData::MAX_ITEMS", 2)
      create_list(:product, 2, user: seller)

      expect(described_class.build(seller, ip: nil).size).to eq(2)
    end

    it "slices in lockstep with the gumroad-data payload's product slices (gumroad-private#1691)" do
      products = [product] + 4.times.map { |i| create(:product, user: seller, name: "Paged #{i}", created_at: Time.utc(2026, 1, 1) + i.minutes) }

      page_names = Pages::ProfileData.products(seller, offset: 2, limit: 2).pluck(:name)
      price_keys = described_class.build(seller, ip: nil, offset: 2, limit: 2).keys

      expect(price_keys.length).to eq(2)
      expect(price_keys).to eq(products.select { |p| page_names.include?(p.name) }.sort_by { |p| -p.created_at.to_i }.map(&:general_permalink))
    end

    it "quotes a multi-tier membership at its cheapest tier, as the native card does, when the first tier is dearer" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller, subscription_duration: :monthly,
                                                                          recurrence_price_values: [
                                                                            { monthly: { enabled: true, price_cents: 99_00 } },
                                                                            { monthly: { enabled: true, price_cents: 29_00 } },
                                                                          ])

      entry = described_class.build(seller, ip: nil)[membership.general_permalink]

      expect(entry.except(:options)).to eq(price: "$29+ a month", price_cents: 2900, currency_code: "usd", localized: false)
      expect(entry[:price]).to eq(membership.reload.price_formatted_verbose(for_default_duration: true, discounted: true))
    end

    # Formatting a tiered membership reads default_tier, a separate has-one-through that the
    # tiers preload does not populate. Pinning total queries as constant across catalogue sizes
    # catches that N+1 and any future per-product read this uncached public path grows.
    it "issues the same number of queries however many tiered memberships the catalogue holds" do
      count_queries = lambda do
        # One request's worth of per-request memos (the seller's auto-apply code) each time.
        Current.reset
        queries = 0
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          queries += 1 unless payload[:name] == "SCHEMA"
        end
        described_class.build(seller, ip: nil)
        ActiveSupport::Notifications.unsubscribe(subscriber)
        queries
      end

      create(:membership_product, user: seller)
      baseline = count_queries.call
      create_list(:membership_product, 3, user: seller)

      expect(count_queries.call).to eq(baseline)
    end

    it "geolocates the visitor once regardless of catalogue size" do
      enable_buyer_local_currency
      stub_geoip(french_ip, "FR")
      create_list(:product, 3, user: seller)

      described_class.build(seller, ip: french_ip)

      expect(GeoIp).to have_received(:lookup).once
    end

    # Pages::ProfileData wraps its payload in a per-seller Rails.cache.fetch; this service must
    # not, or a visitor's price could be served to another visitor. Pinning the absence of the
    # cache rather than the observable freshness, because a price edit rotates the profile cache
    # key anyway and so proves nothing about where the prices were built.
    it "reads no cache, so a per-visitor price can never be served to a different visitor" do
      expect(Rails.cache).not_to receive(:fetch)

      described_class.build(seller, ip: nil)
    end
  end
end
