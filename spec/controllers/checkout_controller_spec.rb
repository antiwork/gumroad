# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe CheckoutController, type: :controller, inertia: true do
  let!(:seller) { create(:named_seller) }

  describe "GET show" do
    describe "checkout page view tracking" do
      let(:browser_guid) { SecureRandom.uuid }
      let(:product) { create(:product) }

      before do
        $redis.scan_each(match: "checkout_page_view:*") { $redis.del(_1) }
        cookies[:_gumroad_guid] = browser_guid
        create(:cart, :guest, browser_guid:).tap { create(:cart_product, cart: _1, product:) }
      end

      def recorded
        ElasticsearchIndexerWorker.jobs.count { _1["args"].last["class_name"] == "CheckoutPageView" }
      end

      it "records a full page load" do
        get :show

        expect(recorded).to eq(1)
      end

      it "does not record a partial reload" do
        request.headers["X-Inertia-Partial-Data"] = "checkout_payment"
        get :show

        expect(recorded).to eq(0)
      end

      it "does not record bots" do
        request.headers["User-Agent"] = "Googlebot/2.1"
        get :show

        expect(recorded).to eq(0)
      end

      it "still renders when recording fails" do
        allow($redis).to receive(:set).and_raise(Redis::CannotConnectError)
        expect(ErrorNotifier).to receive(:notify)

        get :show

        expect(response).to be_successful
      end
    end

    describe "payment_failed" do
      it "is true on the visit after a payment return failed" do
        get :show, flash: { payment_failed: true }
        expect(inertia.props[:payment_failed]).to be(true)
      end

      it "is false on any other visit" do
        get :show
        expect(inertia.props[:payment_failed]).to be(false)
      end
    end

    describe "an affiliate that the seller's website remembers" do
      let(:product) { create(:product) }
      let(:direct) { create(:direct_affiliate, seller: product.user, products: [product]) }
      let(:global) { create(:user).global_affiliate }

      def credited(affiliate, clicked_at)
        get :show, params: { product: product.unique_permalink, affiliate_id: affiliate.external_id_numeric, affiliate_clicked_at: clicked_at.to_i }
        inertia.props[:checkout][:add_products].sole[:affiliate_id]
      end

      it "counts as long as our cookie for that kind of affiliate" do
        expect(credited(direct, 29.days.ago)).to eq(direct.external_id_numeric.to_s)
        expect(credited(direct, 31.days.ago)).to be_nil
        expect(credited(global, 6.days.ago)).to eq(global.external_id_numeric.to_s)
        expect(credited(global, 8.days.ago)).to be_nil
      end
    end

    describe "cart_share_url" do
      let(:browser_guid) { SecureRandom.uuid }

      before { cookies[:_gumroad_guid] = browser_guid }

      it "is a cart_id link that resolves to the browser's cart and expires" do
        cart = create(:cart, :guest, browser_guid:)
        create(:cart_product, cart:, product: create(:product))

        get :show

        url = URI.parse(inertia.props[:cart_share_url])
        expect(url.path).to eq("/checkout")
        token = Rack::Utils.parse_query(url.query).fetch("cart_id")
        expect(Cart.find_by_secure_external_id(token, scope: "cart_login")).to eq(cart)
        travel_to(CheckoutController::CART_SHARE_URL_TTL.from_now + 1.minute) do
          expect(Cart.find_by_secure_external_id(token, scope: "cart_login")).to be_nil
        end
      end

      it "is nil when the browser has no cart" do
        get :show

        expect(inertia.props[:cart_share_url]).to be_nil
      end

      it "is nil when the cart has no lines" do
        create(:cart, :guest, browser_guid:)

        get :show

        expect(inertia.props[:cart_share_url]).to be_nil
      end

      it "comes back on the partial reload the cart save makes" do
        create(:cart, :guest, browser_guid:).tap { create(:cart_product, cart: _1, product: create(:product)) }
        request.headers["X-Inertia-Partial-Component"] = "Checkout/Show"
        request.headers["X-Inertia-Partial-Data"] = "cart,cart_share_url"

        get :show

        expect(inertia.props[:cart_share_url]).to include("cart_id=")
      end
    end

    it "return inertia component with correct props and force enables analytics" do
      browser_guid = SecureRandom.uuid
      cookies[:_gumroad_guid] = browser_guid
      create(:cart, :guest, browser_guid: browser_guid).tap do |cart|
        create(:cart_product, cart: cart, product: create(:product))
      end

      get :show

      expect(response).to be_successful
      expect(inertia.component).to eq("Checkout/Show")
      expect(inertia.props[:cart]).to eq(CartPresenter.new(logged_in_user: nil, ip: request.remote_ip, browser_guid: browser_guid).cart_props)
      # Its own top-level prop, not a key of `checkout`: it is derived from the cart, so the page
      # re-requests it alone after every cart edit (see the debounced save in Checkout/Show.tsx).
      expect(inertia.props[:checkout_payment]).to eq(
        integration: Checkout::StripePaymentPresenter::STRIPE_CARD_ELEMENT_INTEGRATION,
        fallback_reason: "stripe_payment_element_flag_disabled",
        disable_wallets: false,
        request_apple_pay_merchant_tokens: false,
        payment_element_wallets: false,
        flat_payment_methods: false,
        india_card_mandate_reliability: false,
        stripe_link_enabled: true,
        elements_options: nil,
      )
      expect(inertia.props[:checkout]).to eq({
                                               add_products: [],
                                               address: nil,
                                               ca_provinces: Compliance::Countries.subdivisions_for_select(Compliance::Countries::CAN.alpha2).map(&:first),
                                               cart_save_debounce_ms: CheckoutPresenter::CART_SAVE_DEBOUNCE_DURATION_IN_SECONDS.in_milliseconds,
                                               clear_cart: false,
                                               countries: Compliance::Countries.for_select.to_h,
                                               country: nil,
                                               default_tip_option: 0,
                                               discover_url: discover_url(protocol: PROTOCOL, host: DISCOVER_DOMAIN),
                                               gift: nil,
                                               max_allowed_cart_products: Cart::MAX_ALLOWED_CART_PRODUCTS,
                                               paypal_client_id: PAYPAL_PARTNER_CLIENT_ID,
                                               recaptcha_before_card_setup: false,
                                               recaptcha_challenge_key: CheckoutRecaptcha.challenge_site_key,
                                               recaptcha_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"),
                                               recaptcha_score_based: false,
                                               saved_credit_card: nil,
                                               state: nil,
                                               tip_options: [0, 15, 20, 25],
                                               us_states: STATES,
                                             })
      expect(inertia.props[:recommended_products]).to be_nil
      expect(inertia.props[:stripe_fonts_css_source]).to eq(SellerProfile.seller_fonts_css_source)
      meta_by_property = inertia.props[:_inertia_meta].filter_map { |t| [t[:property], t[:content]] if t[:property] }.to_h
      expect(meta_by_property).to include(
        "gr:google_analytics:enabled" => "true",
        "gr:fb_pixel:enabled" => "true",
        "gr:tiktok_pixel:enabled" => "true",
        "gr:logged_in_user:id" => "",
        "gr:page:type" => ""
      )
    end

    describe "third-party analytics opt-out" do
      let(:browser_guid) { SecureRandom.uuid }
      let(:other_seller) { create(:user) }

      def google_analytics_enabled
        inertia.props[:_inertia_meta].find { _1[:property] == "gr:google_analytics:enabled" }[:content]
      end

      def cart_with(*products)
        cookies[:_gumroad_guid] = browser_guid
        create(:cart, :guest, browser_guid:).tap { |cart| products.each { create(:cart_product, cart:, product: _1) } }
      end

      before { allow(Rails.env).to receive(:production?).and_return(true) }

      it "loads no analytics when the cart's seller opted out" do
        product = create(:product, user: seller)
        seller.update!(disable_third_party_analytics: true)
        cart_with(product)

        get :show

        expect(google_analytics_enabled).to eq("false")
      end

      it "loads no analytics when any seller in a multi-seller cart opted out" do
        other_seller.update!(disable_third_party_analytics: true)
        cart_with(create(:product, user: seller), create(:product, user: other_seller))

        get :show

        expect(google_analytics_enabled).to eq("false")
      end

      it "ignores an opted-out seller in the saved cart when a gift-wishlist arrival clears it" do
        seller.update!(disable_third_party_analytics: true)
        cart_with(create(:product, user: seller))
        wishlist_product = create(:wishlist_product, wishlist: create(:wishlist), product: create(:product, user: other_seller))

        get :show, params: { gift_wishlist_product: wishlist_product.external_id }

        expect(google_analytics_enabled).to eq("true")
      end

      it "ignores an opted-out seller's arriving product that the full cart rejects" do
        stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 1)
        other_seller.update!(disable_third_party_analytics: true)
        cart_with(create(:product, user: seller))

        get :show, params: { product: create(:product, user: other_seller).unique_permalink }

        expect(google_analytics_enabled).to eq("true")
      end

      it "counts an arrival that fits once a membership arrival collapses the saved cart's tiers" do
        stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 2)
        other_seller.update!(disable_third_party_analytics: true)
        membership = create(:membership_product_with_preset_tiered_pricing, user: seller, recurrence_price_values: 3.times.map { { "monthly" => { enabled: true, price_cents: 3_00 } } })
        first_tier, second_tier, third_tier = membership.tiers
        cart = cart_with
        create(:cart_product, cart:, product: membership, option: first_tier)
        create(:cart_product, cart:, product: membership, option: second_tier)
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: membership, variant: third_tier, recurrence: BasePrice::Recurrence::MONTHLY)
        create(:wishlist_product, wishlist:, product: create(:product, user: other_seller))

        get :show, params: { wishlist: wishlist.external_id }

        expect(google_analytics_enabled).to eq("false")
      end

      it "counts an arrival that fits because it replaces a saved line whose option the page re-resolves" do
        stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 2)
        other_seller.update!(disable_third_party_analytics: true)
        product = create(:product, user: seller)
        category = create(:variant_category, link: product)
        removed_variant = create(:variant, variant_category: category)
        fallback_variant = create(:variant, variant_category: category)
        cart = cart_with
        create(:cart_product, cart:, product:, option: removed_variant)
        removed_variant.update!(deleted_at: Time.current)
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product:, variant: fallback_variant)
        create(:wishlist_product, wishlist:, product: create(:product, user: other_seller))

        get :show, params: { wishlist: wishlist.external_id }

        expect(cart.visible_cart_products.map(&:option)).to eq([removed_variant])
        expect(inertia.props[:cart][:items].map { _1[:option_id] }).to eq([fallback_variant.external_id])
        expect(google_analytics_enabled).to eq("false")
      end

      it "keeps analytics on when no seller in the cart opted out" do
        cart_with(create(:product, user: seller), create(:product, user: other_seller))

        get :show

        expect(google_analytics_enabled).to eq("true")
      end

      it "loads no analytics when a logged-in buyer's cart has an opted-out seller" do
        buyer = create(:user)
        create(:cart, user: buyer).tap { create(:cart_product, cart: _1, product: create(:product, user: other_seller)) }
        other_seller.update!(disable_third_party_analytics: true)
        sign_in buyer

        get :show

        expect(google_analytics_enabled).to eq("false")
      end

      it "loads no analytics when a wishlist arrival adds an opted-out seller's product" do
        other_seller.update!(disable_third_party_analytics: true)
        cart_with(create(:product, user: seller))
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: create(:product, user: other_seller))

        get :show, params: { wishlist: wishlist.external_id }

        expect(google_analytics_enabled).to eq("false")
      end

      it "loads no analytics when a gift-wishlist arrival's seller opted out" do
        seller.update!(disable_third_party_analytics: true)
        cart_with(create(:product, user: other_seller))
        wishlist_product = create(:wishlist_product, wishlist: create(:wishlist), product: create(:product, user: seller))

        get :show, params: { gift_wishlist_product: wishlist_product.external_id }

        expect(google_analytics_enabled).to eq("false")
      end

      it "loads no analytics on the partial reload the frontend makes after a cart edit" do
        # The inertia matcher captures only full renders, so inspect the partial response body.
        other_seller.update!(disable_third_party_analytics: true)
        cart_with(create(:product, user: seller), create(:product, user: other_seller))
        request.headers["X-Inertia"] = "true"
        request.headers["X-Inertia-Partial-Component"] = "Checkout/Show"
        request.headers["X-Inertia-Partial-Data"] = "cart,flash,checkout_payment,checkout_style"

        get :show

        meta = response.parsed_body.dig("props", "_inertia_meta").find { _1["property"] == "gr:google_analytics:enabled" }
        expect(meta["content"]).to eq("false")
      end

      it "loads no analytics on a recommendations reload sent before the cart save that adds an opted-out seller" do
        other_seller.update!(disable_third_party_analytics: true)
        saved_product = create(:product, user: seller)
        cart_with(saved_product)
        added_product = create(:product, user: other_seller)
        allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).and_return([])
        request.headers["X-Inertia"] = "true"
        request.headers["X-Inertia-Partial-Component"] = "Checkout/Show"
        request.headers["X-Inertia-Partial-Data"] = "recommended_products"

        get :show, params: { cart_product_ids: [saved_product.external_id, added_product.external_id] }

        meta = response.parsed_body.dig("props", "_inertia_meta").find { _1["property"] == "gr:google_analytics:enabled" }
        expect(meta["content"]).to eq("false")
      end
    end

    it "names the product and the real state when a membership link's only tier is closed to new buyers" do
      membership = create(:membership_product, user: seller)
      tier = membership.tiers.first
      Feature.activate_user(:close_membership_tier_to_new_buyers, seller)
      tier.update!(closed_to_new_purchases: true)

      get :show, params: { product: membership.unique_permalink, option: tier.external_id }

      expect(inertia.props[:sold_out_arrival]).to eq(
        message: "#{membership.name} isn't open to new members right now.",
        url: membership.long_url,
      )
      expect(inertia.props[:checkout][:add_products]).to be_empty
    end

    it "names the product and the real state when the tier a membership link names has sold out" do
      membership = create(:membership_product, user: seller)
      tier = membership.tiers.first
      tier.update!(max_purchase_count: 0)

      get :show, params: { product: membership.unique_permalink, option: tier.external_id }

      expect(inertia.props[:sold_out_arrival]).to eq(
        message: "#{membership.name} is sold out.",
        url: membership.long_url,
      )
      expect(inertia.props[:checkout][:add_products]).to be_empty
    end

    it "says the product is sold out when no option is named and every tier is out of inventory" do
      membership = create(:membership_product, user: seller)
      membership.tiers.first.update!(max_purchase_count: 0)

      get :show, params: { product: membership.unique_permalink }

      expect(inertia.props[:sold_out_arrival]).to eq(message: "#{membership.name} is sold out.", url: membership.long_url)
    end

    it "names the requested tier when only that tier has sold out and another has inventory" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller)
      sold_out = membership.tiers.first
      sold_out.update!(max_purchase_count: 0)

      get :show, params: { product: membership.unique_permalink, option: sold_out.external_id }

      expect(inertia.props[:sold_out_arrival][:message]).to eq("#{membership.name} (#{sold_out.name}) is sold out.")
    end

    it "says nothing about a sold-out arrival when the link adds a product" do
      product = create(:product, user: seller)

      get :show, params: { product: product.unique_permalink }

      expect(inertia.props[:sold_out_arrival]).to be_nil
      expect(inertia.props[:checkout][:add_products]).to be_present
    end

    it "adds every product a link lists" do
      products = create_list(:product, 3, user: seller)
      permalinks = products.map(&:unique_permalink)

      get :show, params: { product: permalinks }

      expect(inertia.props[:checkout][:add_products].map { _1[:product][:permalink] }).to eq(permalinks)
      expect(inertia.props[:sold_out_arrival]).to be_nil
    end

    it "tells the page to drop the saved cart when the link says clear_cart=true" do
      Feature.activate(:checkout_link_clear_cart)
      product = create(:product, user: seller)

      get :show, params: { product: product.unique_permalink, clear_cart: "true" }
      expect(inertia.props[:checkout][:clear_cart]).to be(true)

      get :show, params: { product: product.unique_permalink }
      expect(inertia.props[:checkout][:clear_cart]).to be(false)
    end

    it "tells the page to read several discount codes only while the feature is on" do
      get :show
      expect(inertia.props[:several_link_codes]).to be(false)

      Feature.activate(:checkout_link_several_codes)
      get :show
      expect(inertia.props[:several_link_codes]).to be(true)
    end

    it "tells the page to show a completed purchase only while the feature is on" do
      get :show
      expect(inertia.props[:completed_purchase_notice]).to be(false)

      Feature.activate(:checkout_completed_purchase_notice)
      get :show
      expect(inertia.props[:completed_purchase_notice]).to be(true)
    end

    it "offers the action that opens a product's files only while the feature is on" do
      get :show
      expect(inertia.props[:open_files_action]).to be(false)

      Feature.activate(:library_open_files)
      get :show
      expect(inertia.props[:open_files_action]).to be(true)
    end

    it "lets an emptied cart lead back to the store only while the feature is on" do
      get :show
      expect(inertia.props[:empty_cart_store_link]).to be(false)

      Feature.activate(:checkout_empty_cart_store_link)
      get :show
      expect(inertia.props[:empty_cart_store_link]).to be(true)
    end

    it "prefills the name and country a link gives" do
      Feature.activate(:checkout_link_buyer_prefill)

      get :show, params: { full_name: "Jane Doe", country: "de" }

      expect(inertia.props[:checkout]).to include(full_name: "Jane Doe", country: "DE")
    end

    it "skips what a product list cannot add" do
      product = create(:product, user: seller)

      get :show, params: { product: ["no-such-product", product.unique_permalink, product.unique_permalink, ""] }

      expect(response).to be_successful
      expect(inertia.props[:checkout][:add_products].map { _1[:product][:permalink] }).to eq([product.unique_permalink])
    end

    it "does not raise when checkout params contain nested values" do
      get :show, params: { product: { foo: "bar" }, username: { baz: "qux" }, wishlist: { id: "1" } }

      expect(response).to be_successful
    end

    describe "in a frame on the seller's site" do
      let(:browser_guid) { SecureRandom.uuid }
      let(:product) { create(:product, user: seller) }
      let(:saved_product) { create(:product) }
      let!(:saved_cart) { create(:cart, :guest, browser_guid:).tap { create(:cart_product, cart: _1, product: saved_product) } }

      before do
        cookies[:_gumroad_guid] = browser_guid
        Feature.activate_user(:embedded_checkout, seller)
        seller.update!(embedded_checkout_sites: ["https://example.com"])
      end

      it "opens with the link's product alone and leaves the buyer's saved cart as it is" do
        get :show, params: { product: product.unique_permalink, embed: "true" }

        expect(inertia.props[:embed]).to be(true)
        expect(inertia.props[:checkout][:add_products].map { _1[:product][:permalink] }).to eq([product.unique_permalink])
        expect(inertia.props[:cart][:items]).to eq([])
        expect(inertia.props[:cart_share_url]).to be_nil
        expect(saved_cart.reload).to be_alive
        expect(saved_cart.alive_cart_products.map(&:product)).to eq([saved_product])
      end

      it "takes the payment in the page, because a bank cannot send the buyer back into the frame" do
        saved_cart.mark_deleted!
        %i[stripe_payment_element_checkout stripe_payment_element_client_confirm].each { Feature.activate_user(_1, seller) }
        integrations = ["false", "true"].map do |embed|
          get :show, params: { product: product.unique_permalink, embed: }
          inertia.props[:checkout_payment][:integration]
        end

        expect(integrations).to eq(%w[payment_element_client_confirm payment_element])
      end

      it "says in the frame that the membership is sold out" do
        membership = create(:membership_product, user: seller)
        membership.tiers.first.update!(max_purchase_count: 0)

        get :show, params: { product: membership.unique_permalink, embed: "true" }

        expect(inertia.props[:embed]).to be(true)
        expect(inertia.props[:sold_out_arrival][:message]).to eq("#{membership.name} is sold out.")
        expect(inertia.props[:cart][:items]).to eq([])
      end

      it "opens the usual checkout, saved cart included, without the parameter or the seller's flag" do
        other_product = create(:product)
        wishlist = create(:wishlist).tap { create(:wishlist_product, wishlist: _1, product:) }

        [
          { product: product.unique_permalink },
          { product: product.unique_permalink, embed: "false" },
          { product: other_product.unique_permalink, embed: "true" },
          { product: [product.unique_permalink, other_product.unique_permalink], embed: "true" },
          { product: "no-such-product", embed: "true" },
          { wishlist: wishlist.external_id, embed: "true" },
          { embed: "true" },
        ].each do |params|
          get(:show, params:)

          expect(inertia.props[:embed]).to be(false), params.to_s
          expect(inertia.props[:cart][:items].map { _1[:product][:permalink] }).to eq([saved_product.unique_permalink]), params.to_s
          expect(inertia.props[:cart_share_url]).to be_present, params.to_s
        end
      end
    end

    describe "checkout_style prop" do
      let(:browser_guid) { SecureRandom.uuid }
      let(:branded_seller) do
        create(:user).tap do |seller|
          seller.seller_profile.update!(highlight_color: "#009a49", background_color: "#f8efe3", font: "Roboto Mono")
        end
      end

      before { cookies[:_gumroad_guid] = browser_guid }

      def cart_with(*products)
        create(:cart, :guest, browser_guid:).tap do |cart|
          products.each { create(:cart_product, cart:, product: _1) }
        end
      end

      it "carries the seller's palette when every product in the cart is theirs" do
        cart_with(create(:product, user: branded_seller), create(:product, user: branded_seller))

        get :show

        checkout_style = inertia.props[:checkout_style]
        expect(checkout_style[:css]).to eq(branded_seller.seller_profile.custom_styles)
        expect(checkout_style[:seller_id]).to eq(branded_seller.external_id)
      end

      it "sends the whole palette, not just the accent" do
        cart_with(create(:product, user: branded_seller))

        get :show

        checkout_style = inertia.props[:checkout_style]
        styles = checkout_style[:css]
        # SassC keeps a space inside compressed custom-property values.
        expect(styles).to include("--accent: 0 154 73")
        expect(styles).to include("--body-bg: #f8efe3")
        expect(styles).to include(%(--font-family: "Roboto Mono"))
        expect(styles).to include("body{background-color:#f8efe3")
        expect(checkout_style[:theme]).to eq({
                                               accent_color: "#009a49",
                                               indicator_color: "#009a49",
                                               background_color: "#f8efe3",
                                               text_color: "#000000",
                                               danger_color: "#9b1c12",
                                               font_family: %("Roboto Mono", "ABC Favorit", monospace),
                                               border_radius: "0.25rem",
                                             })
      end

      it "sends the seller's radius as a literal length for Stripe's appearance variables" do
        seller = create(:user).tap { _1.seller_profile.update!(border_radius: "large") }
        cart_with(create(:product, user: seller))

        get :show

        expect(inertia.props.dig(:checkout_style, :theme, :border_radius)).to eq("1rem")
      end

      it "floors the indicator colour when the seller's accent is invisible on their background" do
        seller = create(:user).tap { _1.seller_profile.update!(highlight_color: "#ffffff", background_color: "#ffffff") }
        cart_with(create(:product, user: seller))

        get :show

        theme = inertia.props.dig(:checkout_style, :theme)
        expect(theme[:accent_color]).to eq("#ffffff")
        expect(ContrastColor.ratio_between(theme[:indicator_color], "#ffffff"))
          .to be >= ContrastColor::WCAG_AA_NON_TEXT
      end

      it "sends no styles for a cart spanning two sellers" do
        cart_with(create(:product, user: branded_seller), create(:product, user: create(:user)))

        get :show

        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "sends no styles when there is no cart and no product parameter" do
        get :show

        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "sends no styles for an empty cart" do
        cart_with

        get :show

        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "carries the seller's palette for a direct product arrival with no saved cart" do
        product = create(:product, user: branded_seller)

        get :show, params: { product: product.unique_permalink }

        expect(inertia.props.dig(:checkout_style, :css)).to eq(branded_seller.seller_profile.custom_styles)
      end

      it "sends no styles when the arriving product's seller differs from the saved cart's" do
        cart_with(create(:product, user: branded_seller))
        arriving = create(:product, user: create(:user))

        get :show, params: { product: arriving.unique_permalink }

        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "still carries the palette when the arriving product's seller matches the saved cart's" do
        cart_with(create(:product, user: branded_seller))
        arriving = create(:product, user: branded_seller)

        get :show, params: { product: arriving.unique_permalink }

        expect(inertia.props.dig(:checkout_style, :css)).to eq(branded_seller.seller_profile.custom_styles)
      end

      it "ignores an arriving product when the existing cart already fills the product limit" do
        stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 1)
        cart_with(create(:product, user: branded_seller))
        arriving = create(:product, user: create(:user))

        get :show, params: { product: arriving.unique_permalink }

        expect(inertia.props.dig(:checkout_style, :css)).to eq(branded_seller.seller_profile.custom_styles)
      end

      it "carries the seller's palette for products added from a wishlist" do
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: create(:product, user: branded_seller))
        create(:wishlist_product, wishlist:, product: create(:product, user: branded_seller))

        get :show, params: { wishlist: wishlist.external_id }

        expect(inertia.props.dig(:checkout_style, :css)).to eq(branded_seller.seller_profile.custom_styles)
      end

      it "follows the wishlist, not the product parameter, when both are present" do
        arriving = create(:product, user: create(:user))
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: create(:product, user: branded_seller))

        get :show, params: { product: arriving.unique_permalink, wishlist: wishlist.external_id }

        expect(inertia.props.dig(:checkout_style, :css)).to eq(branded_seller.seller_profile.custom_styles)
      end

      it "ignores the product parameter's seller when a wishlist replaces it" do
        arriving = create(:product, user: branded_seller)
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: create(:product, user: create(:user)))

        get :show, params: { product: arriving.unique_permalink, wishlist: wishlist.external_id }

        expect(inertia.props.dig(:checkout_style, :css)).not_to eq(branded_seller.seller_profile.custom_styles)
      end

      it "sends no styles when wishlist products differ from the saved cart's seller" do
        cart_with(create(:product, user: branded_seller))
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: create(:product, user: create(:user)))

        get :show, params: { wishlist: wishlist.external_id }

        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "sends no styles when an oversized wishlist leaves the checkout empty" do
        stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 1)
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: create(:product, user: branded_seller))
        create(:wishlist_product, wishlist:, product: create(:product, user: branded_seller))

        get :show, params: { wishlist: wishlist.external_id }

        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "sends no styles when a membership arrival collapses the saved cart's tiers to fit another seller's product" do
        stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 2)
        membership = create(:membership_product_with_preset_tiered_pricing, user: branded_seller, recurrence_price_values: 3.times.map { { "monthly" => { enabled: true, price_cents: 3_00 } } })
        first_tier, second_tier, third_tier = membership.tiers
        cart = cart_with
        create(:cart_product, cart:, product: membership, option: first_tier)
        create(:cart_product, cart:, product: membership, option: second_tier)
        wishlist = create(:wishlist)
        create(:wishlist_product, wishlist:, product: membership, variant: third_tier, recurrence: BasePrice::Recurrence::MONTHLY)
        create(:wishlist_product, wishlist:, product: create(:product, user: create(:user)))

        get :show, params: { wishlist: wishlist.external_id }

        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "ignores the saved cart when a gift-wishlist arrival clears it" do
        cart_with(create(:product, user: create(:user)))
        wishlist_product = create(
          :wishlist_product,
          wishlist: create(:wishlist),
          product: create(:product, user: branded_seller)
        )

        get :show, params: { gift_wishlist_product: wishlist_product.external_id }

        expect(inertia.props.dig(:checkout_style, :css)).to eq(branded_seller.seller_profile.custom_styles)
      end

      describe "with a checkout design of its own" do
        let(:design) { { enabled: true, font: "Inter", background_color: "#101010", highlight_color: "#00aaff", border_radius: "large", spacing: "spacious" } }

        before do
          Feature.activate_user(CheckoutDesign::FEATURE, branded_seller)
          branded_seller.update!(checkout_design: design)
        end

        it "puts the design over the store theme and leaves the storefront's styles alone" do
          store_styles = branded_seller.seller_profile.custom_styles
          cart_with(create(:product, user: branded_seller))

          get :show

          style = inertia.props[:checkout_style]
          expect(style[:css]).to include("--accent: 0 170 255", "--body-bg: #101010", "--radius: 1rem")
          expect(style[:theme]).to include(background_color: "#101010", text_color: "#ffffff", border_radius: "1rem", spacing: "0.28rem")
          expect(style[:theme][:font_family]).to start_with('"Inter"')
          expect(User.find(branded_seller.id).seller_profile.custom_styles).to eq(store_styles)
        end

        it "follows a change to the design at once" do
          cart_with(create(:product, user: branded_seller))
          get :show
          branded_seller.update!(checkout_design: design.merge(highlight_color: "#ff0000"))

          get :show

          expect(inertia.props.dig(:checkout_style, :css)).to include("--accent: 255 0 0")
        end

        it "follows a change to the store theme where the design has no value of its own" do
          branded_seller.update!(checkout_design: design.merge(font: nil, background_color: nil))
          branded_seller.seller_profile.update!(font: "Domine", background_color: "#fff8e7", highlight_color: "#ff0000")
          cart_with(create(:product, user: branded_seller))

          get :show

          style = inertia.props[:checkout_style]
          expect(style[:css]).to include("--body-bg: #fff8e7", "--accent: 0 170 255", "--radius: 1rem")
          expect(style[:theme]).to include(background_color: "#fff8e7", accent_color: "#00aaff")
          expect(style[:theme][:font_family]).to start_with('"Domine"')
        end

        it "follows the store theme when the feature is off" do
          Feature.deactivate_user(CheckoutDesign::FEATURE, branded_seller)
          cart_with(create(:product, user: branded_seller))

          get :show

          expect(inertia.props.dig(:checkout_style, :css)).to eq(branded_seller.seller_profile.custom_styles)
          expect(inertia.props.dig(:checkout_style, :theme)).not_to have_key(:spacing)
        end

        it "sends no styles when another seller's product is in the cart" do
          cart_with(create(:product, user: branded_seller), create(:product, user: create(:user)))

          get :show

          expect(inertia.props[:checkout_style]).to be_nil
        end
      end

      it "sends no styles when the stored colour contains injected SCSS" do
        seller = create(:user)
        # seller_profile is built but unsaved until its first write.
        seller.seller_profile.tap(&:save!).update_column(
          :highlight_color,
          "#ffffff\n)}; } body { display:none !important; } :root { --x: \#{split-color(#ffffff"
        )
        cart_with(create(:product, user: seller))

        get :show

        expect(response).to be_successful
        expect(inertia.props[:checkout_style]).to be_nil
      end

      it "recomputes the palette on the partial request the frontend makes when the cart changes" do
        # The inertia matcher captures only full renders, so inspect the partial response body.
        cart_with(create(:product, user: branded_seller))
        request.headers["X-Inertia"] = "true"
        request.headers["X-Inertia-Partial-Component"] = "Checkout/Show"
        request.headers["X-Inertia-Partial-Data"] = "cart,flash,checkout_style"

        get :show

        expect(response.parsed_body["props"]).to include("checkout_style")
        expect(response.parsed_body.dig("props", "checkout_style", "css")).to include("--accent: 0 154 73")
      end
    end

    describe "process_cart_id_param check" do
      let(:user) { create(:user) }
      let(:cart) { create(:cart, user:) }
      let(:secure_id) { cart.secure_external_id(scope: "cart_login") }

      context "when user is logged in" do
        before do
          sign_in user
        end

        it "does not redirect when cart_id is blank" do
          get :show

          expect(response).to be_successful
          expect(inertia.props[:_inertia_meta]).to include(
            satisfy { |tag| tag[:property] == "gr:logged_in_user:id" && tag[:content] == user.external_id }
          )
        end

        it "redirects to the same path removing the `cart_id` query param" do
          guest_cart = create(:cart, :guest)
          get :show, params: { cart_id: guest_cart.secure_external_id(scope: "cart_login") }

          expect(response).to redirect_to(checkout_path(referrer: UrlService.discover_domain_with_protocol))
        end
      end

      context "when user is not logged in" do
        it "does not redirect when `cart_id` is blank" do
          get :show

          expect(response).to be_successful
        end

        it "redirects to the same path when `cart_id` is not found" do
          get :show, params: { cart_id: "no-such-cart" }

          expect(response).to redirect_to(checkout_path(referrer: UrlService.discover_domain_with_protocol))
        end

        it "redirects to the same path when an OLD/INSECURE external_id is used" do
          harvested_id = build(:product, id: cart.id).external_id

          get :show, params: { cart_id: harvested_id }

          expect(response).to redirect_to(checkout_path(referrer: UrlService.discover_domain_with_protocol))
          expect(response.location).not_to include("email=")
        end

        it "redirects to the same path when the cart for `cart_id` is deleted" do
          cart.mark_deleted!

          get :show, params: { cart_id: secure_id }

          expect(response).to redirect_to(checkout_path(referrer: UrlService.discover_domain_with_protocol))
        end

        context "when the cart matching the `cart_id` query param belongs to a user" do
          it "redirects to the login page path with `next` param set to the checkout path" do
            get :show, params: { cart_id: secure_id }

            expect(response).to redirect_to(login_url(next: checkout_path(referrer: UrlService.discover_domain_with_protocol), email: cart.user.email))
          end
        end

        context "when the cart matching the `cart_id` query param has the `browser_guid` same as the current `_gumroad_guid` cookie value"  do
          it "redirects to the same path without modifying the cart" do
            browser_guid = SecureRandom.uuid
            cookies[:_gumroad_guid] = browser_guid
            cart = create(:cart, :guest, browser_guid:)
            valid_id = cart.secure_external_id(scope: "cart_login")

            expect do
              expect do
                get :show, params: { cart_id: valid_id }
              end.not_to change { Cart.alive.count }
            end.not_to change { cart.reload }

            expect(response).to redirect_to(checkout_path(referrer: UrlService.discover_domain_with_protocol))
          end
        end

        context "when the cart matching the `cart_id` query param has the `browser_guid` different from the current `_gumroad_guid` cookie value" do
          it "merges the current guest cart with the cart matching the `cart_id` query param" do
            product1 = create(:product)
            product2 = create(:product)

            cart = create(:cart, :guest, browser_guid: SecureRandom.uuid)
            create(:cart_product, cart:, product: product1)

            browser_guid = SecureRandom.uuid
            cookies[:_gumroad_guid] = browser_guid
            current_guest_cart = create(:cart, :guest, browser_guid:, email: "john@example.com")
            create(:cart_product, cart: current_guest_cart, product: product2)

            valid_id = cart.secure_external_id(scope: "cart_login")

            expect do
              get :show, params: { cart_id: valid_id }
            end.to change { Cart.alive.count }.from(2).to(1)

            expect(response).to redirect_to(checkout_path(referrer: UrlService.discover_domain_with_protocol))
            expect(Cart.alive.sole.id).to eq(cart.id)
            expect(current_guest_cart.reload).to be_deleted
            expect(cart.reload.email).to eq("john@example.com")
            expect(cart.alive_cart_products.pluck(:product_id)).to match_array([product1.id, product2.id])
          end
        end
      end
    end

    describe "for partial visits" do
      let(:recommender_model_name) { RecommendedProductsService::MODEL_SALES }
      let(:cart_product) { create(:product) }
      let(:products) { create_list(:product, 5) }
      let(:products_relation) { Link.where(id: products.map(&:id)) }
      let(:product_cards) do
        products[0..2].map do |product|
          ProductPresenter.card_for_web(
            product:,
            request:,
            recommended_by:,
            recommender_model_name:,
            target:,
          )
        end
      end

      before do
        request.headers["X-Inertia"] = "true"
        request.headers["X-Inertia-Partial-Component"] = "Checkout/Show"
        request.headers["X-Inertia-Partial-Data"] = "recommended_products"
        products.last.update!(deleted_at: Time.current)
        products.second_to_last.update!(archived: true)
      end

      let(:recommended_by) { RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION }
      let(:target) { Product::Layout::PROFILE }

      let(:purchaser) { create(:user) }
      let!(:purchase) { create(:purchase, purchaser:) }

      before do
        products.first.update!(user: purchase.link.user)
        cart_product.update!(user: purchase.link.user)
        index_model_records(Link)
        sign_in purchaser
      end

      it "calls CheckoutService and returns product cards" do
        expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 5,
          recommendation_type: nil,
          prefer_paid_products: true,
        ).and_call_original
        expect(RecommendedProductsService).to receive(:fetch).with(
          {
            model: RecommendedProductsService::MODEL_SALES,
            ids: [cart_product.id, purchase.link.id],
            exclude_ids: [cart_product.id, purchase.link.id],
            number_of_results: RecommendedProducts::BaseService::NUMBER_OF_RESULTS,
            user_ids: [cart_product.user.id],
          }
        ).and_return(Link.where(id: products.first.id))

        get :show, params: { cart_product_ids: [cart_product.external_id], on_discover_page: "false", limit: "5" }, session: { recommender_model_name: }

        expect(response).to be_successful
        expect(inertia.component).to eq("Checkout/Show")
        expect(inertia.props.deep_symbolize_keys[:recommended_products]).to eq([product_cards.first.merge(co_purchase: true)])
      end

      it "falls back to the default limit when limit is not a single integer" do
        expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(hash_including(limit: 6)).and_return([])

        get :show, params: { cart_product_ids: [cart_product.external_id], on_discover_page: "false", limit: ["5"] }, session: { recommender_model_name: }

        expect(response).to be_successful
      end

      it "falls back to the default limit when limit is zero or negative" do
        expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(hash_including(limit: 6)).and_return([]).twice

        get :show, params: { cart_product_ids: [cart_product.external_id], on_discover_page: "false", limit: "-1" }, session: { recommender_model_name: }

        expect(response).to be_successful

        get :show, params: { cart_product_ids: [cart_product.external_id], on_discover_page: "false", limit: "0" }, session: { recommender_model_name: }

        expect(response).to be_successful
      end

      it "returns empty array when recommendations time out" do
        allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).and_raise(Timeout::Error)

        get :show, params: { cart_product_ids: [cart_product.external_id], on_discover_page: "false", limit: "5" }, session: { recommender_model_name: }

        expect(response).to be_successful
        expect(inertia.component).to eq("Checkout/Show")
        expect(inertia.props.deep_symbolize_keys[:recommended_products]).to eq([])
      end

      it "returns empty array when search is too slow" do
        allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).and_raise(WebSearchLimits::BudgetExceeded)

        get :show, params: { cart_product_ids: [cart_product.external_id], on_discover_page: "false", limit: "5" }, session: { recommender_model_name: }

        expect(response).to be_successful
        expect(inertia.component).to eq("Checkout/Show")
        expect(inertia.props.deep_symbolize_keys[:recommended_products]).to eq([])
      end

      describe "recommendation experiments" do
        let(:experiment) { RecommendedProducts::CheckoutExperiment }
        let(:fetch_params) { { cart_product_ids: [cart_product.external_id], on_discover_page: "false", limit: "5" } }

        def guid_in_arm(treatment:, &block)
          (1..500).map { "guid-#{_1}" }.find { block.call(_1) == treatment }
        end

        before { allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).and_return([]) }

        it "keeps paid-first ordering and records no exposure while both flags are off" do
          expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(hash_including(prefer_paid_products: true))

          expect { get :show, params: fetch_params, session: { recommender_model_name: } }.not_to change(Event, :count)
        end

        context "with the ordering flag on" do
          before { Feature.activate(experiment::ORDERING) }

          it "uses co-purchase ordering for a treatment buyer" do
            cookies[:_gumroad_guid] = guid_in_arm(treatment: true) { experiment.co_purchase_ordering_treatment?(_1) }

            expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(hash_including(prefer_paid_products: false))

            get :show, params: fetch_params, session: { recommender_model_name: }
          end

          it "keeps paid-first ordering for a control buyer" do
            cookies[:_gumroad_guid] = guid_in_arm(treatment: false) { experiment.co_purchase_ordering_treatment?(_1) }

            expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(hash_including(prefer_paid_products: true))

            get :show, params: fetch_params, session: { recommender_model_name: }
          end

          it "records one exposure per buyer per window" do
            cookies[:_gumroad_guid] = "exposure-guid"

            expect do
              2.times { get :show, params: fetch_params, session: { recommender_model_name: } }
            end.to change { Event.where(event_name: Event::NAME_CHECKOUT_RECOMMENDATIONS_VIEW, browser_guid: "exposure-guid").count }.by(1)
          end
        end

        context "with the phone placement flag on" do
          before do
            Feature.activate(experiment::PHONE_PLACEMENT)
            request.headers["X-Inertia-Partial-Data"] = "recommendations_above_payment_form"
          end

          [true, false].each do |treatment|
            it "sends recommendations_above_payment_form=#{treatment} to a #{treatment ? "treatment" : "control"} buyer" do
              cookies[:_gumroad_guid] = guid_in_arm(treatment:) { experiment.phone_placement_treatment?(_1) }

              get :show, params: fetch_params

              expect(inertia.props.deep_symbolize_keys[:recommendations_above_payment_form]).to be(treatment)
            end
          end
        end
      end

      it "treats hash-form cart_product_ids as empty instead of raising" do
        expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(
          purchaser:,
          cart_product_ids: [],
          recommender_model_name:,
          limit: 5,
          recommendation_type: nil,
          prefer_paid_products: true,
        ).and_return([])

        get :show, params: { cart_product_ids: { "0" => "somevalue", "1" => "anothervalue" }, on_discover_page: "false", limit: "5" }, session: { recommender_model_name: }

        expect(response).to be_successful
        expect(inertia.component).to eq("Checkout/Show")
        expect(inertia.props.deep_symbolize_keys[:recommended_products]).to eq([])
      end

      it "ignores a cart product id that cannot be decrypted" do
        expect(RecommendedProducts::CheckoutService).to receive(:fetch_for_cart).with(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 5,
          recommendation_type: nil,
          prefer_paid_products: true,
        ).and_return([])

        get :show, params: { cart_product_ids: ["bogus", cart_product.external_id], on_discover_page: "false", limit: "5" }, session: { recommender_model_name: }

        expect(response).to be_successful
        expect(inertia.component).to eq("Checkout/Show")
        expect(inertia.props.deep_symbolize_keys[:recommended_products]).to eq([])
      end
    end
  end

  describe "PATCH update" do
    before do
      request.headers["X-Inertia"] = "true"
      request.headers["X-Inertia-Partial-Component"] = "Checkout/Show"
      request.headers["X-Inertia-Partial-Data"] = "cart, flash"
    end

    context "when user is signed in" do
      before do
        sign_in(seller)
      end

      it "keeps the trial and Stripe setup mode when the member chooses a new subscription" do
        membership = create(:membership_product, :with_free_trial_enabled, user: create(:named_user))
        Feature.activate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME, membership.user)
        subscription = create(:subscription, link: membership, user: seller, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, free_trial_ends_at: 1.day.ago)
        create(:free_trial_membership_purchase, link: membership, purchaser: seller, subscription:)
        request.headers["X-Inertia-Partial-Data"] = "cart,checkout_payment"
        item = { product: { id: membership.external_id }, price: 1000, quantity: 1, recurrence: "monthly", referrer: "direct" }

        [true, false].each do |force_new_subscription|
          patch :update, params: { cart: { items: [item.merge(force_new_subscription:)] } }, as: :json

          props = response.parsed_body.fetch("props")
          line = props.dig("cart", "items").sole
          expect(line["force_new_subscription"]).to eq(force_new_subscription)
          expect(line["restart_intent"]).to be_nil
          expect(line.dig("product", "restart_url")).to eq(force_new_subscription ? nil : manage_subscription_path(subscription.external_id))
          expect(line.dig("product", "restarts_lapsed_membership")).to eq(force_new_subscription ? nil : true)
          expect(props.dig("checkout_payment", "elements_options", "stripe_elements_mode")).to eq(force_new_subscription ? "setup" : "payment")
        end
      end

      it "creates an empty cart" do
        expect do
          patch :update, params: { cart: { items: [], discountCodes: [] } }, as: :json
        end.to change(Cart, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")

        expect(controller.logged_in_user.carts.alive).to be_present
      end

      it "creates and populates a cart" do
        product = create(:product)
        call_start_time = Time.current.round

        expect do
          patch :update, params: {
            cart: {
              email: "john@example.com",
              returnUrl: "https://example.com",
              rejectPppDiscount: false,
              discountCodes: [{ code: "BLACKFRIDAY", fromUrl: false }],
              items: [{
                product: { id: product.external_id },
                price: product.price_cents,
                quantity: 1,
                rent: false,
                referrer: "direct",
                call_start_time: call_start_time.iso8601,
                url_parameters: {}
              }]
            }
          }, as: :json
        end.to change(Cart, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")

        cart = controller.logged_in_user.alive_cart
        expect(cart).to have_attributes(
          email: seller.email,
          return_url: "https://example.com",
          reject_ppp_discount: false,
          discount_codes: [{ "code" => "BLACKFRIDAY", "fromUrl" => false }]
        )
        expect(cart.ip_address).to be_present
        expect(cart.browser_guid).to be_present
        expect(cart.cart_products.sole).to have_attributes(
          product:,
          price: product.price_cents,
          quantity: 1,
          rent: false,
          referrer: "direct",
          call_start_time:,
          url_parameters: {},
          pay_in_installments: false
        )
      end

      it "stores the buyer's membership length choice only while the seller offers it" do
        product = create(:membership_product, user: seller, duration_in_months: 6, membership_length_choice_enabled: true)
        item = {
          product: { id: product.external_id }, option_id: product.tiers.first.external_id, price: 500, quantity: 1,
          recurrence: "monthly", rent: false, referrer: "direct", url_parameters: {}, renews_after_duration: true
        }
        save_cart = -> { patch :update, params: { cart: { items: [item], discountCodes: [] } }, as: :json }

        save_cart.call
        expect(controller.logged_in_user.alive_cart.cart_products.alive.sole.renews_after_duration).to be(false)

        Feature.activate_user(:membership_length_choice, seller)
        save_cart.call
        expect(controller.logged_in_user.alive_cart.cart_products.alive.sole.renews_after_duration).to be(true)
      end

      it "does not store a collaborator id sent as a cart item's affiliate" do
        product = create(:product, user: seller)
        collaborator = create(:collaborator)

        patch :update, params: {
          cart: {
            items: [{
              product: { id: product.external_id },
              price: product.price_cents,
              quantity: 1,
              rent: false,
              referrer: "direct",
              url_parameters: {},
              affiliate_id: collaborator.external_id_numeric
            }]
          }
        }, as: :json

        expect(response).to have_http_status(:ok)
        expect(controller.logged_in_user.alive_cart.cart_products.sole.affiliate).to be_nil
      end

      it "updates an existing cart" do
        product1 = create(:membership_product_with_preset_tiered_pwyw_pricing, user: seller)
        product2 = create(:product, user: seller)
        product3 = create(:product, user: seller, price_cents: 1000)
        product3_offer = create(:upsell, product: product3, seller:)
        create(:product_installment_plan, link: product3)
        affiliate = create(:direct_affiliate)

        cart = create(:cart, user: controller.logged_in_user, return_url: "https://example.com")
        create(
          :cart_product,
          cart: cart,
          product: product1,
          option: product1.variants.first,
          recurrence: BasePrice::Recurrence::MONTHLY,
          call_start_time: 1.week.from_now.round
        )
        create(:cart_product, cart: cart, product: product2)

        new_call_start_time = 2.weeks.from_now.round
        expect do
          patch :update, params: {
            cart: {
              returnUrl: nil,
              items: [
                {
                  product: { id: product1.external_id },
                  option_id: product1.variants.first.external_id,
                  recurrence: BasePrice::Recurrence::YEARLY,
                  price: 999,
                  quantity: 2,
                  rent: false,
                  referrer: "direct",
                  call_start_time: new_call_start_time.iso8601,
                  url_parameters: {},
                  pay_in_installments: false
                },
                {
                  product: { id: product3.external_id },
                  price: product3.price_cents,
                  quantity: 1,
                  rent: false,
                  referrer: "google.com",
                  url_parameters: { utm_source: "google" },
                  affiliate_id: affiliate.external_id_numeric,
                  recommended_by: RecommendationType::GUMROAD_PRODUCTS_FOR_YOU_RECOMMENDATION,
                  recommender_model_name: RecommendedProductsService::MODEL_SALES,
                  accepted_offer: { id: product3_offer.external_id, original_product_id: product3.external_id },
                  pay_in_installments: true
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change(Cart, :count)

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")

        cart.reload
        expect(cart.return_url).to be_nil
        expect(cart.cart_products.size).to eq 3
        expect(cart.cart_products.first).to have_attributes(
          product: product1,
          option: product1.variants.first,
          recurrence: BasePrice::Recurrence::YEARLY,
          price: 999,
          quantity: 2,
          rent: false,
          referrer: "direct",
          call_start_time: new_call_start_time,
          url_parameters: {},
          pay_in_installments: false
        )
        expect(cart.cart_products.second).to be_deleted
        expect(cart.cart_products.third).to have_attributes(
          product: product3,
          price: product3.price_cents,
          quantity: 1,
          rent: false,
          referrer: "google.com",
          url_parameters: { "utm_source" => "google" },
          affiliate:,
          recommended_by: RecommendationType::GUMROAD_PRODUCTS_FOR_YOU_RECOMMENDATION,
          recommender_model_name: RecommendedProductsService::MODEL_SALES,
          accepted_offer: product3_offer,
          accepted_offer_details: { "original_product_id" => product3.external_id, "original_variant_id" => nil },
          pay_in_installments: true
        )
      end

      it "clears a stale accepted offer when the cart item is submitted without one" do
        original_product = create(:product, user: seller)
        offered_product = create(:product, user: seller)
        cross_sell = create(
          :upsell,
          seller:,
          product: offered_product,
          selected_products: [original_product],
          cross_sell: true
        )
        cart = create(:cart, user: controller.logged_in_user)
        cart_product = create(
          :cart_product,
          cart:,
          product: offered_product,
          accepted_offer: cross_sell,
          accepted_offer_details: { original_product_id: original_product.external_id, original_variant_id: nil }
        )

        patch :update, params: {
          cart: {
            items: [{
              product: { id: offered_product.external_id },
              price: offered_product.price_cents,
              quantity: 1,
              rent: false,
              referrer: "direct",
              url_parameters: {},
              accepted_offer: nil
            }],
            discountCodes: []
          }
        }, as: :json

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
        expect(cart_product.reload).to have_attributes(accepted_offer: nil, accepted_offer_details: {})
      end

      it "forces the cart email to the signed-in user's email regardless of the submitted email" do
        cart = create(:cart, user: seller, email: "stale@example.com")

        patch :update, params: { cart: { email: "stale@example.com", items: [], discountCodes: [] } }, as: :json

        expect(response).to have_http_status(:ok)
        expect(cart.reload.email).to eq(seller.email)
      end

      it "updates `browser_guid` with the value of the `_gumroad_guid` cookie" do
        cart = create(:cart, user: seller, browser_guid: "123")
        cookies[:_gumroad_guid] = "456"
        expect do
          patch :update, params: { cart: { email: "john@example.com", items: [], discountCodes: [] } }, as: :json
        end.not_to change { Cart.count }
        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
        expect(cart.reload.browser_guid).to eq("456")
      end

      it "does not change products that are already deleted" do
        product = create(:product)

        cart = create(:cart, user: controller.logged_in_user, return_url: "https://example.com")
        deleted_cart_product = create(:cart_product, cart: cart, product: product, deleted_at: 1.minute.ago)

        expect do
          patch :update, params: {
            cart: {
              returnUrl: nil,
              items: [
                {
                  product: { id: product.external_id },
                  option_id: nil,
                  recurrence: nil,
                  price: 999,
                  quantity: 1,
                  rent: false,
                  referrer: "direct",
                  url_parameters: {}
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change { deleted_cart_product.reload.updated_at }

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")

        cart.reload
        expect(cart.cart_products.deleted.sole).to eq(deleted_cart_product)
        expect(cart.cart_products.alive.sole).to have_attributes(
          product:,
          option: nil,
          recurrence: nil,
          price: 999,
          quantity: 1,
          rent: false,
          referrer: "direct",
          url_parameters: {},
          deleted_at: nil
        )
      end

      # Regression: some clients post a cart item that omits `url_parameters` (and `referrer`)
      # entirely. Assigning nil over the empty-hash default made the JSON-schema validation fail,
      # which aborted the whole transaction and left the buyer with a "something went wrong" toast
      # and an empty cart on every save attempt.
      it "saves a new cart product when the item omits url_parameters" do
        product = create(:product)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: product.external_id },
                  option_id: nil,
                  recurrence: nil,
                  price: 100,
                  quantity: 1,
                  rent: false,
                  referrer: "direct"
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.to change(CartProduct, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
        expect(flash[:alert]).to be_nil
        expect(CartProduct.last).to have_attributes(product:, url_parameters: {}, referrer: "direct")
      end

      # Regression: a client that serializes its absent URL params as empty strings sends `rent: ""`.
      # A boolean attribute casts that to nil, which the NOT NULL column rejects, and the raise rolls
      # back the whole cart save.
      it "saves a cart product when the item sends a blank rent" do
        product = create(:product)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: product.external_id },
                  option_id: nil,
                  recurrence: nil,
                  price: 100,
                  quantity: 1,
                  rent: "",
                  referrer: "direct",
                  url_parameters: {}
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.to change(CartProduct, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(flash[:alert]).to be_nil
        expect(CartProduct.last.rent).to be(false)
      end

      it "saves a stringified rent as a rental" do
        product = create(:product)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: product.external_id },
                  option_id: nil,
                  recurrence: nil,
                  price: 100,
                  quantity: 1,
                  rent: "true",
                  referrer: "direct",
                  url_parameters: {}
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.to change(CartProduct, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(CartProduct.last.rent).to be(true)
      end

      it "keeps the stored url_parameters and referrer when the item omits them" do
        product = create(:product)
        cart = create(:cart, user: controller.logged_in_user)
        create(:cart_product, cart:, product:, url_parameters: { "utm_source" => "google" }, referrer: "https://example.com")

        patch :update, params: {
          cart: {
            items: [
              {
                product: { id: product.external_id },
                option_id: nil,
                recurrence: nil,
                price: 100,
                quantity: 1,
                rent: false
              }
            ],
            discountCodes: []
          }
        }, as: :json

        expect(response).to have_http_status(:ok)
        expect(flash[:alert]).to be_nil
        expect(cart.cart_products.alive.sole).to have_attributes(
          url_parameters: { "utm_source" => "google" },
          referrer: "https://example.com"
        )
      end

      it "removes an existing cart product when its quantity is zero" do
        product1 = create(:product, user: seller)
        product2 = create(:product, user: seller)

        cart = create(:cart, user: controller.logged_in_user)
        cart_product1 = create(:cart_product, cart:, product: product1)
        create(:cart_product, cart:, product: product2)

        patch :update, params: {
          cart: {
            items: [
              {
                product: { id: product1.external_id },
                price: product1.price_cents,
                quantity: 0,
                rent: false,
                referrer: "direct",
                url_parameters: {}
              },
              {
                product: { id: product2.external_id },
                price: product2.price_cents,
                quantity: 1,
                rent: false,
                referrer: "direct",
                url_parameters: {}
              }
            ],
            discountCodes: []
          }
        }, as: :json

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")

        cart.reload
        expect(cart_product1.reload).to be_deleted
        expect(cart.alive_cart_products.sole.product).to eq(product2)
      end

      it "soft-deletes a stale cart product with an invalid quantity left over from legacy data" do
        product1 = create(:product, user: seller)
        product2 = create(:product, user: seller)

        cart = create(:cart, user: controller.logged_in_user)
        legacy_cart_product = create(:cart_product, cart:, product: product1)
        # Simulate a legacy/corrupt record that predates the `quantity > 0` validation.
        legacy_cart_product.update_column(:quantity, 0)

        patch :update, params: {
          cart: {
            items: [
              {
                product: { id: product2.external_id },
                price: product2.price_cents,
                quantity: 1,
                rent: false,
                referrer: "direct",
                url_parameters: {}
              }
            ],
            discountCodes: []
          }
        }, as: :json

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
        expect(flash[:alert]).to be_nil

        cart.reload
        expect(legacy_cart_product.reload).to be_deleted
        expect(cart.alive_cart_products.sole.product).to eq(product2)
      end

      it "does not create a cart product when its quantity is zero" do
        product = create(:product, user: seller)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: product.external_id },
                  price: product.price_cents,
                  quantity: 0,
                  rent: false,
                  referrer: "direct",
                  url_parameters: {}
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change(CartProduct, :count)

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
        expect(controller.logged_in_user.alive_cart.alive_cart_products).to be_empty
      end

      it "does not treat a present-but-nonnumeric quantity as a removal" do
        product = create(:product, user: seller)
        cart = create(:cart, user: controller.logged_in_user)
        cart_product = create(:cart_product, cart:, product:)

        patch :update, params: {
          cart: {
            items: [
              {
                product: { id: product.external_id },
                price: product.price_cents,
                quantity: "abc",
                rent: false,
                referrer: "direct",
                url_parameters: {}
              }
            ],
            discountCodes: []
          }
        }, as: :json

        # "abc" is not a numeric zero, so it must NOT silently delete the existing item via the
        # removal path. It falls through and fails the quantity validation, so the transaction
        # rolls back and the existing item is preserved.
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to be_present
        expect(cart_product.reload).not_to be_deleted
      end

      it "does not treat a fractional quantity as a removal" do
        product = create(:product, user: seller)
        cart = create(:cart, user: controller.logged_in_user)
        cart_product = create(:cart_product, cart:, product:)

        patch :update, params: {
          cart: {
            items: [
              {
                product: { id: product.external_id },
                price: product.price_cents,
                quantity: 0.5,
                rent: false,
                referrer: "direct",
                url_parameters: {}
              }
            ],
            discountCodes: []
          }
        }, as: :json

        # 0.5 must NOT be treated as a numeric-zero removal (Integer() would truncate it to 0).
        # It falls through, fails the integer/quantity validation, and the existing item is kept.
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to be_present
        expect(cart_product.reload).not_to be_deleted
      end

      it "returns an error when params are invalid" do
        allow(ErrorNotifier).to receive(:notify)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: create(:product).external_id },
                  price: nil
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change(Cart, :count)

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
        # Validation failures other than the known quantity/price out-of-range shape are
        # unexpected and must still be reported.
        expect(ErrorNotifier).to have_received(:notify)
      end

      it "returns an error when an item quantity exceeds the integer column limit" do
        allow(ErrorNotifier).to receive(:notify)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: create(:product).external_id },
                  price: 100,
                  quantity: CartProduct::MAX_QUANTITY + 1,
                  referrer: "direct",
                  url_parameters: {}
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change(Cart, :count)

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
        # An out-of-range quantity is expected buyer-supplied bad input already surfaced to the
        # buyer via the alert above — it must not page Sentry on every occurrence.
        expect(ErrorNotifier).not_to have_received(:notify)
      end

      it "returns an error when an item price exceeds the bigint column limit" do
        allow(ErrorNotifier).to receive(:notify)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: create(:product).external_id },
                  price: CartProduct::MAX_PRICE + 1,
                  quantity: 1,
                  referrer: "direct",
                  url_parameters: {}
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change(Cart, :count)

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
        # Same reasoning as the quantity spec above: expected bad input, no Sentry report.
        expect(ErrorNotifier).not_to have_received(:notify)
      end

      it "still reports when an out-of-range quantity is combined with an unrelated validation failure" do
        allow(ErrorNotifier).to receive(:notify)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: create(:product).external_id },
                  price: 100,
                  quantity: CartProduct::MAX_QUANTITY + 1,
                  url_parameters: {}
                  # referrer intentionally omitted — its presence validation fails too
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change(Cart, :count)

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
        # The record has BOTH the known out-of-range error AND an unexpected one (missing
        # referrer). Suppression only applies when the out-of-range shape is the sole cause,
        # so this mixed failure must still be reported.
        expect(ErrorNotifier).to have_received(:notify)
      end

      it "rejects items that omit product.id without emptying the existing cart" do
        product = create(:product)
        cart = create(:cart, user: controller.logged_in_user)
        create(:cart_product, cart:, product:)
        allow(ErrorNotifier).to receive(:notify)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  option_id: "iJrFhe1dZwE2jeq1HS9scg==",
                  price: 2000,
                  quantity: 1
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change { cart.alive_cart_products.count }

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("A product in your cart is missing. Refresh the page and try again.")
        expect(ErrorNotifier).not_to have_received(:notify)
      end

      it "rejects a mixed cart of valid and flattened items without persisting the valid item" do
        existing_product = create(:product)
        valid_product = create(:product)
        cart = create(:cart, user: controller.logged_in_user)
        existing_cart_product = create(:cart_product, cart:, product: existing_product)
        allow(ErrorNotifier).to receive(:notify)

        expect do
          patch :update, params: {
            cart: {
              items: [
                {
                  product: { id: valid_product.external_id },
                  price: valid_product.price_cents,
                  quantity: 1,
                  rent: false,
                  referrer: "direct",
                  url_parameters: {}
                },
                {
                  price: 2000,
                  quantity: 1
                }
              ],
              discountCodes: []
            }
          }, as: :json
        end.not_to change { cart.alive_cart_products.count }

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("A product in your cart is missing. Refresh the page and try again.")
        expect(ErrorNotifier).not_to have_received(:notify)
        expect(cart.reload.alive_cart_products).to contain_exactly(existing_cart_product)
        expect(cart.alive_cart_products.where(product: valid_product)).to be_empty
      end

      it "returns an error when cart contains more than allowed number of cart products" do
        items = (Cart::MAX_ALLOWED_CART_PRODUCTS + 1).times.map { { product: { id: _1 + 1 } }  }
        patch :update, params: { cart: { items: } }, as: :json

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("You cannot add more than 50 products to the cart.")
      end

      it "creates an empty cart when the `items` key is missing from params" do
        expect do
          patch :update, params: { cart: { discountCodes: [] } }, as: :json
        end.to change(Cart, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
      end

      it "creates a cart when the `discountCodes` key is missing from params" do
        expect do
          patch :update, params: { cart: { items: [] } }, as: :json
        end.to change(Cart, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
        expect(Cart.last.discount_codes).to eq([])
      end

      it "acquires a row lock on the cart to prevent deadlocks" do
        create(:cart, user: seller)

        expect_any_instance_of(Cart).to receive(:lock!).and_call_original

        patch :update, params: { cart: { items: [], discountCodes: [] } }, as: :json

        expect(response).to have_http_status(:ok)
      end

      it "rescues ActiveRecord::Deadlocked and redirects with an error" do
        allow_any_instance_of(Cart).to receive(:lock!).and_raise(
          ActiveRecord::Deadlocked.new("Deadlock found when trying to get lock")
        )

        patch :update, params: { cart: { items: [], discountCodes: [] } }, as: :json

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
      end

      it "returns an error when the `cart` param is not a Hash" do
        expect do
          patch :update, params: { cart: "foo" }, as: :json
        end.not_to change(Cart, :count)

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(checkout_path)
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
      end
    end

    context "when user is not signed in" do
      # A guest checkout framed on a seller's site may not send `_gumroad_guid` back, so the page
      # must get the cart it just saved from the save itself, not from a later cookie lookup (gp#6033).
      it "answers the save with the cart it just wrote, without a second cookie lookup" do
        product = create(:product, price_cents: 2499)
        request.headers["X-Inertia-Partial-Data"] = "cart,checkout_payment"
        # The browser drops the cookie, so no lookup by it finds the cart.
        allow(Cart).to receive(:fetch_by).and_return(nil)

        patch :update, params: {
          cart: {
            email: "", items: [{ product: { id: product.external_id }, price: 2499, quantity: 1, rent: false, referrer: "direct", url_parameters: {} }], discountCodes: []
          }
        }, as: :json

        expect(response).to have_http_status(:ok)
        cart = Cart.last
        props = inertia.props.deep_symbolize_keys
        expect(props[:cart][:items].map { _1[:product][:id] }).to eq([product.external_id])
        expect(props[:cart]).to eq(CartPresenter.new(logged_in_user: nil, ip: request.remote_ip, browser_guid: nil, cart:).cart_props.as_json.deep_symbolize_keys)
        expect(props[:checkout_payment][:fallback_reason]).not_to eq("empty_cart")
        expect(props[:checkout_payment]).to eq(CheckoutPresenter.new(logged_in_user: nil, ip: request.remote_ip).checkout_payment_props(params: {}, cart:).as_json.deep_symbolize_keys)
      end

      it "redirects a save that is not an Inertia request" do
        request.env.delete("HTTP_X_INERTIA")
        patch :update, params: { cart: { items: [], discountCodes: [] } }, as: :json

        expect(response).to have_http_status(:see_other)
        expect(response).to redirect_to(checkout_path)
      end

      it "creates a new cart" do
        expect do
          patch :update, params: { cart: { email: "john@example.com", items: [], discountCodes: [] } }, as: :json
        end.to change(Cart, :count).by(1)
        expect(response).to have_http_status(:ok)
        expect(inertia.component).to eq("Checkout/Show")
        cart = Cart.last
        expect(cart.user).to be_nil
        expect(cart.email).to eq("john@example.com")
        expect(cart.ip_address).to be_present
        expect(cart.browser_guid).to be_present
      end

      it "updates an existing cart" do
        cart = create(:cart, :guest, browser_guid: "123")
        cookies[:_gumroad_guid] = cart.browser_guid
        request.remote_ip = "127.1.2.4"
        expect do
          patch :update, params: { cart: { email: "john@example.com", items: [], discountCodes: [] } }, as: :json
        end.not_to change(Cart, :count)
        cart.reload
        expect(cart.email).to eq("john@example.com")
        expect(cart.ip_address).to eq("127.1.2.4")
        expect(cart.browser_guid).to eq("123")
      end
    end

    context "when the checkout is in a frame on the seller's site" do
      let(:browser_guid) { SecureRandom.uuid }
      let(:product) { create(:product, user: seller, price_cents: 2499) }
      let(:line) { { product: { id: product.external_id }, price: 2499, quantity: 2, rent: false, referrer: "direct", url_parameters: {} } }
      let(:saved_product) { create(:product) }
      let(:props) { response.parsed_body.fetch("props") }

      before { request.headers["X-Inertia-Partial-Data"] = "cart,cart_share_url,checkout_payment,flash,owned_in_cart" }

      def save_cart(cart)
        patch :update, params: { embed: true, cart: }, as: :json
      end

      context "with a cart saved on Gumroad" do
        let!(:saved_cart) { create(:cart, :guest, browser_guid:, email: "saved@example.com").tap { create(:cart_product, cart: _1, product: saved_product) } }

        before { cookies[:_gumroad_guid] = browser_guid }

        def expect_saved_cart_unchanged
          saved_cart.reload
          expect(saved_cart).to be_alive
          expect(saved_cart.email).to eq("saved@example.com")
          expect(saved_cart.alive_cart_products.map(&:product)).to eq([saved_product])
        end

        it "prices the lines in the page and saves nothing" do
          expect do
            save_cart(email: "buyer@example.com", items: [line], discountCodes: [])
          end.to not_change(Cart, :count).and not_change(CartProduct, :count)

          expect(response).to have_http_status(:ok)
          expect(props["cart"]["email"]).to eq("buyer@example.com")
          expect(props["cart"]["items"].map { [_1["product"]["id"], _1["quantity"]] }).to eq([[product.external_id, 2]])
          expect(props["checkout_payment"]["fallback_reason"]).not_to eq("empty_cart")
          expect(props.fetch("cart_share_url")).to be_nil
          expect_saved_cart_unchanged
        end

        it "keeps the saved cart when the page empties its own after a purchase" do
          save_cart(items: [], discountCodes: [])

          expect(props["cart"]["items"]).to eq([])
          expect_saved_cart_unchanged
        end
      end

      it "answers a refused save in place, because a redirect opens the saved cart and drops the message" do
        [
          "foo",
          { items: [line.merge(quantity: 10**12)], discountCodes: [] },
          { items: [line.except(:product)], discountCodes: [] },
          { items: [line] * (Cart::MAX_ALLOWED_CART_PRODUCTS + 1), discountCodes: [] },
        ].each do |cart|
          save_cart(cart)

          answer = response.parsed_body.fetch("props")
          expect(response).to have_http_status(:ok)
          expect(answer["flash"]).to include("message" => be_present, "status" => "danger")
          expect(answer["cart"]["items"]).to eq([])
        end
      end

      it "still names the products a signed-in buyer already owns" do
        buyer = create(:user)
        create(:cart, user: buyer)
        create(:free_purchase, link: product, purchaser: buyer, email: buyer.email)
        sign_in(buyer)

        expect do
          save_cart(items: [line], discountCodes: [])
        end.to not_change(Cart, :count).and not_change(CartProduct, :count)

        expect(props["owned_in_cart"].map { _1["permalink"] }).to eq([product.unique_permalink])
      end
    end
  end
end
