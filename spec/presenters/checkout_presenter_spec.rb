# frozen_string_literal: true

describe CheckoutPresenter do
  include ManageSubscriptionHelpers
  include Rails.application.routes.url_helpers

  describe "#checkout_props" do
    before do
      vcr_turned_on do
        VCR.use_cassette "checkout presenter saved credit card" do
          @user = create(:user, currency_type: "jpy", credit_card: create(:credit_card))
        end
      end
      @instance = described_class.new(logged_in_user: @user, ip: "104.193.168.19")

      TipOptionsService.set_tip_options([5, 15, 25])
      TipOptionsService.set_default_tip_option(15)
    end

    let(:browser_guid) { SecureRandom.uuid }
    let(:card_element_checkout_payment) do
      {
        integration: Checkout::StripePaymentPresenter::STRIPE_CARD_ELEMENT_INTEGRATION,
        fallback_reason: "empty_cart",
        disable_wallets: false,
        request_apple_pay_merchant_tokens: false,
        india_card_mandate_reliability: false,
        payment_element_wallets: false,
        flat_payment_methods: false,
        elements_options: nil,
      }
    end

    it "returns basic props for the checkout page" do
      expect(@instance.checkout_props(params: {}, browser_guid:)).to eq(
        discover_url: discover_url(protocol: PROTOCOL, host: DISCOVER_DOMAIN),
        countries: Compliance::Countries.for_select.to_h,
        us_states: STATES,
        ca_provinces: Compliance::Countries.subdivisions_for_select(Compliance::Countries::CAN.alpha2).map(&:first),
        country: "US",
        state: "CA",
        address: { city: nil, street: nil, zip: nil },
        add_products: [],
        clear_cart: false,
        gift: nil,
        saved_credit_card: { expiration_date: "12/23", number: "**** **** **** 4242", type: "visa", requires_mandate: false },
        recaptcha_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"),
        recaptcha_score_based: false,
        recaptcha_challenge_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"),
        paypal_client_id: PAYPAL_PARTNER_CLIENT_ID,
        max_allowed_cart_products: Cart::MAX_ALLOWED_CART_PRODUCTS,
        cart_save_debounce_ms: CheckoutPresenter::CART_SAVE_DEBOUNCE_DURATION_IN_SECONDS.in_milliseconds,
        tip_options: [5, 15, 25],
        default_tip_option: 15,
      )
    end

    context "when the buyer is in the recaptcha_score_checkout cohort" do
      before do
        allow(GlobalConfig).to receive(:get).and_call_original
        allow(GlobalConfig).to receive(:get).with("RECAPTCHA_MONEY_SCORE_SITE_KEY").and_return("money_score_site_key")
        Feature.activate_user(:recaptcha_score_checkout, @user)
      end

      it "returns the score-based key and flags the checkout as score-based" do
        props = @instance.checkout_props(params: {}, browser_guid:)

        expect(props[:recaptcha_key]).to eq("money_score_site_key")
        expect(props[:recaptcha_score_based]).to be(true)
      end

      # The score key can never render a challenge, so the page also needs the challenge key up
      # front to run the fallback the server offers after a score-only refusal.
      it "also returns the challenge key so a score-only refusal can be retried interactively" do
        props = @instance.checkout_props(params: {}, browser_guid:)

        expect(props[:recaptcha_challenge_key]).to eq(GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"))
        expect(props[:recaptcha_challenge_key]).not_to eq(props[:recaptcha_key])
      end
    end

    context "when the link lists several products" do
      let(:seller) { create(:named_user) }
      let(:products) { create_list(:product, 3, user: seller) }
      let(:permalinks) { products.map(&:unique_permalink) }

      def added_permalinks(params)
        @instance.checkout_props(params:, browser_guid:)[:add_products].map { _1[:product][:permalink] }
      end

      it "adds every product, in the link's order" do
        expect(added_permalinks(product: permalinks.reverse)).to eq(permalinks.reverse)
      end

      it "gives the payment props the same set" do
        expect(Checkout::StripePaymentPresenter).to receive(:new).and_wrap_original do |original, **args|
          expect(args[:add_products].map { _1[:product][:permalink] }).to eq(permalinks)
          original.call(**args)
        end

        @instance.checkout_payment_props(params: { product: permalinks })
      end

      it "skips blank and unknown permalinks" do
        expect(added_permalinks(product: [permalinks.first, "", "no-such-product", permalinks.last])).to eq([permalinks.first, permalinks.last])
        expect(added_permalinks(product: ["no-such-product"])).to be_empty
      end

      it "skips a deleted product, with or without the seller's username" do
        products.first.mark_deleted!

        expect(added_permalinks(product: permalinks)).to eq(permalinks.drop(1))
        expect(added_permalinks(product: [permalinks.first])).to be_empty
        expect(added_permalinks(product: [permalinks.first], username: seller.username)).to be_empty
      end

      it "still adds an unpublished product, which the purchase refuses" do
        products.first.unpublish!

        expect(added_permalinks(product: [permalinks.first])).to eq([permalinks.first])
      end

      it "adds a repeated permalink once" do
        expect(added_permalinks(product: [permalinks.first, permalinks.second, permalinks.first])).to eq(permalinks.first(2))
      end

      it "stops at the number of products a cart can hold" do
        stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 2)

        expect(added_permalinks(product: permalinks)).to eq(permalinks.first(2))
      end

      it "resolves custom permalinks on a seller's domain, adding a product named twice once" do
        products.first.update!(custom_permalink: "pack-one")

        expect(added_permalinks(product: ["pack-one", permalinks.first, permalinks.second], username: seller.username)).to eq(permalinks.first(2))
      end

      it "adds each product at its defaults, ignoring params that describe one line" do
        pwyw = create(:product, user: seller, price_cents: 500, customizable_price: true)
        params = { product: [pwyw.unique_permalink, permalinks.first], price: "9900", quantity: "4" }

        lines = @instance.checkout_props(params:, browser_guid:)[:add_products]
        expect(lines.map { _1[:price] }).to eq([500, products.first.price_cents])
        expect(lines.map { _1[:quantity] }).to all(be_nil)

        listed_with_unknown = @instance.checkout_props(params: params.merge(product: [pwyw.unique_permalink, "no-such-product"]), browser_guid:)[:add_products].sole
        expect(listed_with_unknown).to include(price: 500)

        single = @instance.checkout_props(params: params.merge(product: [pwyw.unique_permalink]), browser_guid:)[:add_products].sole
        expect(single).to include(price: 9900, quantity: 4)
      end

      context "with a list of values for each line" do
        let(:versioned) { create(:product_with_digital_versions, user: seller) }
        let(:versions) { versioned.alive_variants.in_order.to_a }

        def lines(params)
          @instance.checkout_props(params:, browser_guid:)[:add_products].map { [_1[:product][:permalink], _1[:option_id], _1[:quantity]&.to_i] }
        end

        it "gives each product its own version and quantity, by ID or by name" do
          product = [permalinks.first, versioned.unique_permalink]

          expect(lines(product:, quantity: ["2", "3"], option: ["", versions.second.external_id]))
            .to eq([[permalinks.first, nil, 2], [versioned.unique_permalink, versions.second.external_id, 3]])
          expect(lines(product:, variant: [nil, versions.second.name]))
            .to eq([[permalinks.first, nil, nil], [versioned.unique_permalink, versions.second.external_id, nil]])
        end

        it "keeps the values with their products when a product is skipped" do
          expect(lines(product: ["no-such-product", "", permalinks.first], quantity: ["7", "8", "2"])).to eq([[permalinks.first, nil, 2]])
        end

        it "ignores a list that does not match the products" do
          expect(lines(product: permalinks.first(2), quantity: ["2"])).to eq(permalinks.first(2).map { [_1, nil, nil] })
          expect(lines(product: [permalinks.first], quantity: ["2", "3"])).to eq([[permalinks.first, nil, nil]])
        end

        it "uses the default for a blank or invalid value" do
          expect(lines(product: permalinks, quantity: ["0", "-3", "abc"])).to eq(permalinks.map { [_1, nil, nil] })
          expect(lines(product: [versioned.unique_permalink], variant: ["No such version"])).to eq([[versioned.unique_permalink, versions.first.external_id, nil]])
        end

        it "adds two versions of one product, and one version named twice once" do
          permalink = versioned.unique_permalink

          expect(lines(product: [permalink, permalink], option: versions.first(2).map(&:external_id), quantity: ["1", "2"]))
            .to eq([[permalink, versions.first.external_id, 1], [permalink, versions.second.external_id, 2]])
          expect(lines(product: [permalink, permalink], option: ["", versions.first.external_id], quantity: ["4", "2"]))
            .to eq([[permalink, versions.first.external_id, 4]])
        end

        it "adds one tier of a membership, because a cart holds one" do
          membership = create(:membership_product_with_preset_tiered_pricing, user: seller)
          tiers = membership.tiers.to_a

          expect(lines(product: [membership.unique_permalink] * 2, option: tiers.first(2).map(&:external_id)))
            .to eq([[membership.unique_permalink, tiers.first.external_id, nil]])
        end

        it "still ignores a single price" do
          pwyw = create(:product, user: seller, price_cents: 500, customizable_price: true)
          params = { product: [pwyw.unique_permalink, permalinks.first], price: "9900", quantity: ["2", "1"] }

          expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first).to include(price: 500, quantity: 2)
        end

        it "names the sold-out tier that the link asked for" do
          membership = create(:membership_product_with_preset_tiered_pricing, user: seller)
          tier = membership.tiers.second
          tier.update!(max_purchase_count: 0)

          expect(@instance.sold_out_arrival_notice(params: { product: [permalinks.first, membership.unique_permalink], option: ["", tier.external_id] }))
            .to eq(message: "#{membership.name} (#{tier.name}) is sold out.", url: membership.long_url)
        end
      end

      it "leaves out a membership with no open tier and names it in the notice" do
        membership = create(:membership_product, user: seller)
        membership.tiers.first.update!(max_purchase_count: 0)
        params = { product: [permalinks.first, membership.unique_permalink, permalinks.second] }

        expect(added_permalinks(params)).to eq(permalinks.first(2))
        expect(@instance.sold_out_arrival_notice(params:)).to eq(message: "#{membership.name} is sold out.", url: membership.long_url)
        expect(@instance.sold_out_arrival_notice(params: { product: permalinks })).to be_nil
      end
    end

    it "opens a membership at the length the buyer picked, or at the seller's default" do
      membership = create(:membership_product, user: create(:named_user), duration_in_months: 6,
                                               membership_length_choice_enabled: true, membership_renews_by_default: true)
      line = ->(**params) { @instance.checkout_props(params: { product: membership.unique_permalink, **params }, browser_guid:)[:add_products].sole }

      expect(line.call(renews_after_duration: "true")).not_to have_key(:renews_after_duration)
      expect(line.call[:product]).not_to have_key(:membership_length_choice)

      Feature.activate_user(:membership_length_choice, membership.user)

      expect(line.call).to include(renews_after_duration: true)
      expect(line.call(renews_after_duration: "false")).to include(renews_after_duration: false)
      expect(line.call[:product]).to include(duration_in_months: 6, membership_length_choice: { renews_by_default: true })
    end

    context "when the link asks for an empty cart" do
      let(:product) { create(:product) }
      let(:params) { { product: product.unique_permalink, clear_cart: "true" } }

      before { Feature.activate(:checkout_link_clear_cart) }

      it "replaces the saved cart, and the payment setup ignores the saved lines too" do
        cart = create(:cart, user: nil, browser_guid:)
        create(:cart_product, cart:)

        expect(@instance.checkout_props(params:, browser_guid:)).to include(
          clear_cart: true, add_products: [a_hash_including(product: a_hash_including(permalink: product.unique_permalink))]
        )
        expect(Checkout::StripePaymentPresenter).to receive(:new).with(a_hash_including(cart:, clear_cart: true)).and_call_original
        @instance.checkout_payment_props(params:, cart:)
      end

      it "keeps the saved cart without the parameter, or with any other value" do
        expect(@instance.checkout_props(params: params.except(:clear_cart), browser_guid:)).to include(clear_cart: false)
        expect(@instance.checkout_props(params: params.merge(clear_cart: "false"), browser_guid:)).to include(clear_cart: false)
      end

      it "keeps the saved cart when the link adds nothing" do
        membership = create(:membership_product)
        membership.tiers.first.update!(max_purchase_count: 0)

        [{}, { product: "no-such-product" }, { product: membership.unique_permalink }].each do |link|
          expect(@instance.checkout_props(params: { clear_cart: "true", **link }, browser_guid:)).to include(clear_cart: false, add_products: [])
        end
      end

      it "keeps the saved cart when nothing in the link can be bought" do
        sold_out = create(:product, max_purchase_count: 0)
        sold_out_versions = create(:product_with_digital_versions)
        sold_out_versions.alive_variants.each { _1.update!(max_purchase_count: 0) }
        unpublished = create(:product, purchase_disabled_at: Time.current)

        [sold_out, sold_out_versions, unpublished].each do |link|
          expect(@instance.checkout_props(params: { clear_cart: "true", product: link.unique_permalink }, browser_guid:)).to include(clear_cart: false)
        end
        expect(@instance.checkout_props(params: { clear_cart: "true", product: [sold_out, product].map(&:unique_permalink) }, browser_guid:)).to include(clear_cart: true)
      end

      it "keeps the saved cart while the feature is off" do
        Feature.deactivate(:checkout_link_clear_cart)

        expect(@instance.checkout_props(params:, browser_guid:)).to include(clear_cart: false)
      end
    end

    context "when the link names the buyer" do
      let(:buyer) { create(:user, name: "Account Name", country: "United States", state: "CA", street_address: "1 Main St", city: "San Francisco", zip_code: "94107") }
      let(:signed_in) { described_class.new(logged_in_user: buyer, ip: "104.193.168.19") }
      let(:signed_out) { described_class.new(logged_in_user: nil, ip: "104.193.168.19") }

      before { Feature.activate(:checkout_link_buyer_prefill) }

      it "prefills the name and country" do
        expect(signed_out.checkout_props(params: { full_name: " Jane Doe ", country: "de" }, browser_guid:)).to include(full_name: "Jane Doe", country: "DE", state: nil, address: nil)
      end

      it "keeps the saved country and address when the link names another country" do
        expect(signed_in.checkout_props(params: { full_name: "Jane Doe", country: "DE" }, browser_guid:)).to include(
          full_name: "Jane Doe", country: "US", state: "CA", address: { street: "1 Main St", zip: "94107", city: "San Francisco" }
        )
      end

      it "uses the link before geolocation when the buyer has no saved country" do
        buyer.update!(country: nil)

        expect(signed_in.checkout_props(params: { country: "DE" }, browser_guid:)).to include(country: "DE", state: nil, address: nil)
        expect(signed_in.checkout_props(params: { country: "CA" }, browser_guid:)).to include(country: "CA", state: "AB", address: nil)
      end

      it "does not attach an address with a blank country to the detected country" do
        buyer.update!(country: "")
        allow(GeoIp).to receive(:lookup).and_return(double(country_name: "Germany"))

        [{ country: "DE" }, { full_name: "Jane Doe" }, {}].each do |params|
          expect(signed_in.checkout_props(params:, browser_guid:)).to include(country: "DE", state: nil, address: nil)
        end
      end

      it "keeps the saved address when the link names the same country" do
        expect(signed_in.checkout_props(params: { country: "US" }, browser_guid:)).to include(country: "US", state: "CA", address: { street: "1 Main St", zip: "94107", city: "San Francisco" })
      end

      it "keeps the defaults when a value is blank or not a country checkout offers" do
        defaults = signed_out.checkout_props(params: {}, browser_guid:)

        ["", "XX", "KP", "Germany"].each do |country|
          expect(signed_out.checkout_props(params: { full_name: " ", country: }, browser_guid:)).to eq(defaults)
        end
      end

      it "keeps the defaults while the feature is off" do
        Feature.deactivate(:checkout_link_buyer_prefill)

        expect(signed_in.checkout_props(params: { full_name: "Jane Doe", country: "DE" }, browser_guid:)).to eq(signed_in.checkout_props(params: {}, browser_guid:))
      end
    end

    it "does not show paused upsells" do
      product = create(:product_with_digital_versions, user: create(:named_user))
      upsell = create(:upsell, seller: product.user, product:)
      params = { product: product.unique_permalink }

      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:upsell]).to be_present

      upsell.update!(paused: true)
      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:upsell]).to be_nil
    end

    it "does not show paused upsell variants" do
      product = create(:product_with_digital_versions, user: create(:named_user))
      upsell = create(:upsell, seller: product.user, product:)
      create(:upsell_variant, upsell:, selected_variant: product.alive_variants.first, offered_variant: product.alive_variants.second)
      options = product.options
      params = { product: product.unique_permalink, option: options.first[:id] }

      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:options].first[:upsell_offered_variant_id]).to be_present

      upsell.update!(paused: true)
      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:options].first[:upsell_offered_variant_id]).to be_nil
    end

    it "does not show paused cross-sells" do
      product = create(:product, user: create(:named_user))
      offered_product = create(:product, user: product.user)
      upsell = create(:upsell, selected_products: [product], seller: product.user, product: offered_product, cross_sell: true)
      params = { product: product.unique_permalink }

      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:cross_sells]).to be_present

      upsell.update!(paused: true)
      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:cross_sells]).to be_empty
    end

    it "lists the offers that the offered product carries too" do
      seller = create(:named_user)
      product, upgrade, add_on = create_list(:product, 3, user: seller)
      cross_sell = ->(**options) { create(:upsell, seller:, product: add_on, cross_sell: true, **options) }
      upgrade_offer = cross_sell.(product: upgrade, selected_products: [product], replace_selected_products: true)
      shared_offer = cross_sell.(selected_products: [product, upgrade])
      universal_offer = cross_sell.(universal: true)
      cross_sell.(selected_products: [product])
      cross_sell.(selected_products: [product, upgrade], paused: true)

      cross_sells = @instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:cross_sells]
      expect(cross_sells.find { _1[:id] == upgrade_offer.external_id }[:offered_product_cross_sell_ids])
        .to contain_exactly(shared_offer.external_id, universal_offer.external_id)
    end

    context "when a cross-sell offers an affiliated product" do
      let(:seller) { create(:named_user) }
      let(:product) { create(:product, user: seller) }
      let(:owner) { create(:user) }
      let(:offered_product) { create(:product, user: owner, price_cents: 1000) }
      let!(:affiliate) { create(:direct_affiliate, seller: owner, affiliate_user: seller, products: [offered_product]) }
      let(:offer_code) { create(:offer_code, user: owner, products: [offered_product], code: "half", amount_cents: nil, amount_percentage: 50) }

      before do
        Feature.activate_user(:affiliate_cross_sells, seller)
        create(:upsell, selected_products: [product], seller:, product: offered_product, cross_sell: true, offer_code:)
      end

      def cross_sells
        CheckoutPresenter.new(logged_in_user: nil, ip: "104.193.168.19").checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:cross_sells]
      end

      it "credits the seller as the affiliate and shows the owner's discount" do
        expect(cross_sells.sole[:offered_product]).to include(affiliate_id: affiliate.external_id_numeric.to_s)
        expect(cross_sells.sole[:discount]).to include(percents: 50)
      end

      it "ignores an accepted offer in a checkout link after the owner removes the affiliate" do
        params = { product: offered_product.unique_permalink, accepted_offer_id: cross_sells.sole[:id] }

        expect(@instance.checkout_props(params:, browser_guid:)[:add_products].sole[:accepted_offer]).to include(discount: a_hash_including(percents: 50))

        affiliate.mark_deleted!
        expect(@instance.checkout_props(params:, browser_guid:)[:add_products].sole[:accepted_offer]).to be_nil
      end

      it "drops the discount when the owner deletes the code" do
        offer_code.mark_deleted!
        expect(cross_sells.sole[:discount]).to be_nil
      end

      it "is hidden when the affiliation ends or the feature is off" do
        Feature.deactivate_user(:affiliate_cross_sells, seller)
        expect(cross_sells).to be_empty

        Feature.activate_user(:affiliate_cross_sells, seller)
        affiliate.mark_deleted!
        expect(cross_sells).to be_empty
      end
    end

    it "returns an empty description for cross-sells without a description" do
      product = create(:product, user: create(:named_user))
      offered_product = create(:product, user: product.user)
      cross_sell = create(:upsell, selected_products: [product], seller: product.user, product: offered_product, cross_sell: true, description: nil)
      params = { product: product.unique_permalink }

      cross_sells = nil
      expect { cross_sells = @instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:cross_sells] }.not_to raise_error
      expect(cross_sells.first[:id]).to eq(cross_sell.external_id)
      expect(cross_sells.first[:description]).to eq("")
    end

    it "returns an empty description for upsells without a description" do
      product = create(:product_with_digital_versions, user: create(:named_user))
      upsell = create(:upsell, seller: product.user, product:, description: nil)
      params = { product: product.unique_permalink }

      upsell_props = nil
      expect { upsell_props = @instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:upsell] }.not_to raise_error
      expect(upsell_props[:id]).to eq(upsell.external_id)
      expect(upsell_props[:description]).to eq("")
    end

    it "returns an empty offer text for upsells without offer text" do
      product = create(:product_with_digital_versions, user: create(:named_user))
      upsell = create(:upsell, seller: product.user, product:, text: nil)
      params = { product: product.unique_permalink }

      upsell_props = @instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:upsell]
      expect(upsell_props[:id]).to eq(upsell.external_id)
      expect(upsell_props[:text]).to eq("")
    end

    it "returns an empty offer text for cross-sells without offer text" do
      product = create(:product, user: create(:named_user))
      offered_product = create(:product, user: product.user)
      cross_sell = create(:upsell, selected_products: [product], seller: product.user, product: offered_product, cross_sell: true, text: nil)
      params = { product: product.unique_permalink }

      cross_sells = @instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:cross_sells]
      expect(cross_sells.first[:id]).to eq(cross_sell.external_id)
      expect(cross_sells.first[:text]).to eq("")
    end

    it "does not accept paused upsells as accepted offers" do
      product = create(:product_with_digital_versions, user: create(:named_user))
      upsell = create(:upsell, seller: product.user, product:)
      params = { product: product.unique_permalink, accepted_offer_id: upsell.external_id }

      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:accepted_offer]).to be_present

      upsell.update!(paused: true)
      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:accepted_offer]).to be_nil
    end

    describe "arriving on a tiered membership with no selectable tier" do
      let(:seller) { create(:named_user) }
      let(:membership) { create(:membership_product, user: seller) }
      let(:tier) { membership.tiers.first }

      it "adds nothing and names the product and the state when the only tier is closed to new buyers" do
        Feature.activate_user(:close_membership_tier_to_new_buyers, seller)
        tier.update!(closed_to_new_purchases: true)

        params = { product: membership.unique_permalink, option: tier.external_id }
        props = @instance.checkout_props(params:, browser_guid:)

        expect(props[:add_products]).to be_empty
        expect(@instance.sold_out_arrival_notice(params:)).to eq(
          message: "#{membership.name} isn't open to new members right now.",
          url: membership.long_url,
        )
      end

      it "adds nothing when the linked tier is sold out, without swapping in another open tier" do
        create(:variant, variant_category: membership.tier_category, name: "Open tier")
        tier.update!(name: "Basic", max_purchase_count: 0)

        params = { product: membership.unique_permalink, option: tier.external_id }
        props = @instance.checkout_props(params:, browser_guid:)

        expect(props[:add_products]).to be_empty
        expect(@instance.sold_out_arrival_notice(params:)).to eq(
          message: "#{membership.name} (#{tier.name}) is sold out.",
          url: membership.long_url,
        )

        tier.update!(name: "Untitled")
        expect(@instance.sold_out_arrival_notice(params:)).to eq(
          message: "This tier of #{membership.name} is sold out.",
          url: membership.long_url,
        )
      end

      it "has no notice when the linked tier is selectable" do
        params = { product: membership.unique_permalink, option: tier.external_id }

        expect(@instance.checkout_props(params:, browser_guid:)[:add_products]).to be_present
        expect(@instance.sold_out_arrival_notice(params:)).to be_nil
      end

      it "reports sold-out inventory when all tiers are sold out and the link names no tier" do
        tier.update!(max_purchase_count: 0)

        params = { product: membership.unique_permalink }

        expect(@instance.checkout_props(params:, browser_guid:)[:add_products]).to be_empty
        expect(@instance.sold_out_arrival_notice(params:)).to eq(
          message: "#{membership.name} is sold out.",
          url: membership.long_url,
        )
      end
    end

    describe "arriving on a product that is only sold with another product" do
      let(:seller) { create(:named_user) }
      let(:main_product) { create(:product, user: seller, name: "Photo course") }
      let(:add_on) { create(:product, user: seller, name: "Workbook", add_on_only: true) }
      let!(:offer) { create(:upsell, seller:, product: add_on, cross_sell: true, selected_products: [main_product]) }
      let(:params) { { product: add_on.unique_permalink } }

      before { Feature.activate_user(:add_on_only_products, seller) }

      def added_permalinks(params, **options)
        @instance.checkout_props(params:, browser_guid:, **options)[:add_products].map { _1[:product][:permalink] }
      end

      it "leaves it out, for the payment setup too, and names the product to buy first" do
        expect(added_permalinks(params)).to be_empty
        expect(@instance.checkout_payment_props(params:)[:fallback_reason]).to eq("empty_cart")
        expect(@instance.sold_out_arrival_notice(params:)).to eq(
          message: "Workbook isn't sold on its own, so we didn't add it to your cart. Buy",
          url: main_product.long_url,
          link_text: "Photo course",
          message_after_link: ", then add Workbook at checkout.",
          variant: "warning",
        )
      end

      it "links to the list on the product's page when several products sell it" do
        offer.selected_products << create(:product, user: seller)

        expect(@instance.sold_out_arrival_notice(params:)).to include(
          message: "Workbook isn't sold on its own, so we didn't add it to your cart.",
          url: add_on.long_url,
          link_text: "Choose a product to buy it with",
          message_after_link: ".",
        )
      end

      it "links to the seller's profile when any of the seller's products sells it" do
        main_product
        offer.update!(universal: true, selected_products: [])

        expect(@instance.sold_out_arrival_notice(params:)).to include(
          message: "Workbook isn't sold on its own, so we didn't add it to your cart. Buy any other product from",
          url: seller.profile_url,
          link_text: seller.name,
          message_after_link: ", then add Workbook at checkout.",
        )
      end

      it "names no product to buy when checkout can't offer it" do
        nothing_to_buy = { message: "You can't buy Workbook right now.", url: nil, variant: "warning" }

        add_on.update!(max_purchase_count: 0)
        expect(@instance.sold_out_arrival_notice(params:)).to eq(nothing_to_buy)

        add_on.update!(max_purchase_count: nil)
        offer.update!(paused: true)
        expect(@instance.sold_out_arrival_notice(params:)).to eq(nothing_to_buy)
      end

      it "adds it next to that product, whether the link or the saved cart brings it" do
        both = [add_on, main_product].map(&:unique_permalink)
        cart = create(:cart, user: nil, browser_guid:)
        create(:cart_product, cart:, product: main_product)

        expect(added_permalinks({ product: both })).to eq(both)
        expect(added_permalinks(params, cart:)).to eq([add_on.unique_permalink])
        arrival_props = @instance.checkout_arrival_props(params:, cart:)
        expect(@instance.sold_out_arrival_notice(params:, arrival_props:)).to be_nil

        Feature.activate(:checkout_link_clear_cart)
        expect(@instance.checkout_props(params: params.merge(clear_cart: "true"), browser_guid:, cart:)).to include(add_products: [], clear_cart: false)
      end

      it "adds it for a buyer who has that product" do
        create(:free_purchase, link: main_product, purchaser: @user)

        expect(added_permalinks(params)).to eq([add_on.unique_permalink])
        expect(@instance.sold_out_arrival_notice(params:)).to be_nil
      end

      it "adds it through an offer the seller placed in a post, not through a paused one" do
        post_offer = create(:upsell, seller:, product: add_on, cross_sell: true, is_content_upsell: true)
        params[:accepted_offer_id] = post_offer.external_id

        expect(added_permalinks(params)).to eq([add_on.unique_permalink])

        post_offer.update!(paused: true)
        expect(added_permalinks(params)).to be_empty
      end

      it "adds it while the feature is off for the seller" do
        Feature.deactivate_user(:add_on_only_products, seller)

        expect(added_permalinks(params)).to eq([add_on.unique_permalink])
        expect(@instance.sold_out_arrival_notice(params:)).to be_nil
      end

      it "leaves it out of a wishlist that lacks that product, and doesn't gift it" do
        wishlist = create(:wishlist)
        wishlist_product = create(:wishlist_product, wishlist:, product: add_on)
        other_product = create(:wishlist_product, wishlist:).product

        expect(added_permalinks({ wishlist: wishlist.external_id })).to eq([other_product.unique_permalink])
        expect(@instance.checkout_props(params: { gift_wishlist_product: wishlist_product.external_id }, browser_guid:))
          .to include(add_products: [], gift: nil, clear_cart: false)

        create(:wishlist_product, wishlist:, product: main_product)
        expect(added_permalinks({ wishlist: wishlist.external_id })).to contain_exactly(*[add_on, other_product, main_product].map(&:unique_permalink))
      end
    end

    describe "reviewing a membership restart" do
      let(:membership) { create(:membership_product, :with_free_trial_enabled, user: create(:named_user)) }
      let(:params) { { product: membership.unique_permalink } }

      before do
        @subscription = create(:subscription, link: membership, user: @user, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, free_trial_ends_at: 1.day.ago)
        create(:free_trial_membership_purchase, link: membership, purchaser: @user, subscription: @subscription)
      end

      it "shows a signed-in arrival the restart quote with fresh intent" do
        line = @instance.checkout_props(params:, browser_guid:)[:add_products].sole

        expect(line[:product][:restart_url]).to be_nil
        expect(line[:product][:restarts_lapsed_membership]).to be true
        expect(Checkout::RestartIntentToken.restart_intended?(line[:restart_intent], product: membership, buyer: @user,
                                                                                     lapsed_at: @subscription.deactivated_at)).to be true
      end

      it "offers a review when the current term has time left" do
        @subscription.update!(free_trial_ends_at: 2.days.from_now)
        line = @instance.checkout_props(params:, browser_guid:)[:add_products].sole

        expect(line[:product][:restart_url]).to eq(manage_subscription_path(@subscription.external_id))
        expect(line[:product][:restarts_lapsed_membership]).to be_nil
      end

      it "keeps the trial for a new subscription, another buyer and a guest" do
        new_plan = @instance.checkout_props(params: params.merge(force_new_subscription: "true"), browser_guid:)
        expect(new_plan[:add_products].sole.dig(:product, :restart_url)).to be_nil
        expect(new_plan[:add_products].sole).not_to have_key(:restart_intent)
        [create(:user), nil].each do |buyer|
          presenter = described_class.new(logged_in_user: buyer, ip: "104.193.168.19")
          product = presenter.checkout_props(params:, browser_guid:)[:add_products].sole[:product]
          expect(product[:restart_url]).to be_nil
          expect(product[:free_trial]).to be_present
        end
      end
    end

    describe "restart intent" do
      let(:membership) { create(:membership_product, user: create(:named_user)) }

      it "signs a restart intent for a recurring product arriving at checkout" do
        token = @instance.checkout_props(params: { product: membership.unique_permalink }, browser_guid:)[:add_products].sole[:restart_intent]

        expect(Checkout::RestartIntentToken.restart_intended?(token, product: membership, buyer: @user, lapsed_at: 1.minute.ago)).to be true
      end

      it "omits the restart intent for a product that cannot be restarted" do
        product = create(:product, user: create(:named_user))

        expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].sole).not_to have_key(:restart_intent)
      end

      context "with a cross-sell offering a membership" do
        let(:product) { create(:product, user: membership.user) }

        def offered_product_for(presenter)
          line = presenter.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].sole
          line[:product][:cross_sells].sole[:offered_product]
        end

        let!(:cross_sell) { create(:upsell, selected_products: [product], seller: membership.user, product: membership, cross_sell: true) }

        it "signs a restart intent for the signed-in buyer on the offered membership" do
          token = offered_product_for(@instance)[:restart_intent]

          expect(Checkout::RestartIntentToken.restart_intended?(token, product: membership, buyer: @user, lapsed_at: 1.minute.ago)).to be true
          expect(Checkout::RestartIntentToken.restart_intended?(token, product: membership, buyer: create(:user), lapsed_at: 1.minute.ago)).to be false
        end

        it "signs a guest-bound restart intent on the offered membership for a logged-out buyer" do
          token = offered_product_for(described_class.new(logged_in_user: nil, ip: "104.193.168.19"))[:restart_intent]

          expect(Checkout::RestartIntentToken.restart_intended?(token, product: membership, buyer: nil, lapsed_at: 1.minute.ago)).to be true
          expect(Checkout::RestartIntentToken.restart_intended?(token, product: membership, buyer: @user, lapsed_at: 1.minute.ago)).to be false
        end

        it "omits the restart intent when the offered product is not recurring" do
          cross_sell.update!(product: create(:product, user: membership.user))

          expect(offered_product_for(@instance)).not_to have_key(:restart_intent)
        end
      end

      it "does not issue a restart intent for lines read back from the saved cart" do
        cart = create(:cart, user: @user)
        create(:cart_product, cart:, product: membership)

        items = CartPresenter.new(logged_in_user: @user, ip: "104.193.168.19", browser_guid:).cart_props[:items]

        expect(items.sole[:product][:id]).to eq(membership.external_id)
        expect(items.sole).not_to have_key(:restart_intent)
        expect(items.sole[:force_new_subscription]).to be(false)
      end

      it "routes a saved lapsed membership without a trial to Manage" do
        subscription = create(:subscription, link: membership, user: @user, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
        create(:membership_purchase, link: membership, purchaser: @user, subscription:)
        cart = create(:cart, user: @user)
        create(:cart_product, cart:, product: membership)

        line = CartPresenter.new(logged_in_user: @user, ip: "104.193.168.19", browser_guid:, cart:).cart_props[:items].sole

        expect(line[:product][:restart_url]).to eq(manage_subscription_path(subscription.external_id))
        expect(line).not_to have_key(:restart_intent)
      end
    end

    describe "lapsed membership restart quote" do
      let(:membership) do
        create(:membership_product, user: create(:named_user)).tap do |product|
          product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
        end
      end

      def arrival_product(instance, **params)
        instance.checkout_props(params: { product: membership.unique_permalink, **params }, browser_guid:)[:add_products].sole[:product]
      end

      it "quotes the free trial to a signed-in buyer who never had the membership" do
        product = arrival_product(@instance)

        expect(product[:free_trial]).to eq(duration: { unit: "week", amount: 1 })
        expect(product[:restarts_lapsed_membership]).to be_nil
      end

      context "when the signed-in buyer's membership has lapsed" do
        before do
          subscription = create(:subscription, link: membership, user: @user, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, free_trial_ends_at: 1.day.ago)
          create(:free_trial_membership_purchase, link: membership, purchaser: @user, subscription:)
        end

        it "marks the line as a restart, which is charged today with no trial" do
          product = arrival_product(@instance)
          expect(product[:restarts_lapsed_membership]).to be true
          expect(product[:restart_url]).to be_nil
        end

        it "sends a saved-cart line to Manage when it has no fresh restart intent" do
          cart = create(:cart, user: @user)
          create(:cart_product, cart:, product: membership)

          line = CartPresenter.new(logged_in_user: @user, ip: "104.193.168.19", browser_guid:, cart:).cart_props[:items].sole

          expect(line[:product][:restarts_lapsed_membership]).to be true
          expect(line[:product][:restart_url]).to eq(manage_subscription_path(membership.subscriptions.sole.external_id))
          expect(line).not_to have_key(:restart_intent)
        end

        it "does not mark the line when the buyer asked for a new membership" do
          expect(arrival_product(@instance, force_new_subscription: "true")[:restarts_lapsed_membership]).to be_nil
        end

        it "does not quote an older lapsed plan when another membership is active" do
          create(:subscription, link: membership, user: @user)

          expect(arrival_product(@instance)[:restarts_lapsed_membership]).to be_nil
        end

        it "does not mark the line when the lapsed membership was cancelled by the seller" do
          membership.subscriptions.sole.update!(cancelled_by_admin: true)

          expect(arrival_product(@instance)[:restarts_lapsed_membership]).to be_nil
        end
      end

      it "never marks a guest's line, whose email is not known or verified yet" do
        create(:subscription, link: membership, user: create(:user), cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)

        expect(arrival_product(described_class.new(logged_in_user: nil, ip: "104.193.168.19"))[:restarts_lapsed_membership]).to be_nil
      end
    end

    it "allows adding a product" do
      product = create(:product_with_digital_versions, name: "Sample Product", description: "Simple description", user: create(:named_user), duration_in_months: 6)
      product.alive_variants.first.update!(max_purchase_count: 0)
      upsell = create(:upsell, seller: product.user, product:, description: "Visit https://google.com to learn more about this offer")
      create(:upsell_variant, upsell:, selected_variant: product.alive_variants.first, offered_variant: product.alive_variants.second)
      create(:upsell_variant, upsell:, selected_variant: product.alive_variants.second, offered_variant: product.alive_variants.first)
      offered_product = create(:product_with_digital_versions, user: product.user)
      offered_product.alive_variants.first.update!(max_purchase_count: 0)
      create(:upsell, name: "Cross-sell 1", selected_products: [product], seller: product.user, product: offered_product, variant: offered_product.alive_variants.first, cross_sell: true, replace_selected_products: true)
      cross_sell2 = create(:upsell, name: "Cross-sell 2", description: "https://gumroad.com is the best!", selected_products: [product], seller: product.user, product: offered_product, offer_code: create(:offer_code, user: product.user, products: [offered_product]), cross_sell: true)
      options = product.options
      params = { product: product.unique_permalink, recommended_by: "discover", option: options[1][:id] }
      expect(@instance.checkout_props(params:, browser_guid:)).to eq(
        discover_url: discover_url(protocol: PROTOCOL, host: DISCOVER_DOMAIN),
        countries: Compliance::Countries.for_select.to_h,
        us_states: STATES,
        ca_provinces: Compliance::Countries.subdivisions_for_select(Compliance::Countries::CAN.alpha2).map(&:first),
        country: "US",
        state: "CA",
        address: { city: nil, street: nil, zip: nil },
        saved_credit_card: { expiration_date: "12/23", number: "**** **** **** 4242", type: "visa", requires_mandate: false },
        recaptcha_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"),
        recaptcha_score_based: false,
        recaptcha_challenge_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"),
        paypal_client_id: PAYPAL_PARTNER_CLIENT_ID,
        gift: nil,
        clear_cart: false,
        add_products: [{
          product: {
            permalink: product.unique_permalink,
            id: product.external_id,
            name: "Sample Product",
            creator: {
              name: product.user.name,
              profile_url: product.user.profile_url(recommended_by: "discover"),
              avatar_url: product.user.avatar_url,
              id: product.user.external_id,
            },
            url: product.long_url,
            thumbnail_url: nil,
            native_type: "digital",
            quantity_remaining: nil,
            is_preorder: false,
            is_multiseat_license: false,
            free_trial: nil,
            options: [options.first.merge({ upsell_offered_variant_id: options.second[:id] }), options.second.merge({ upsell_offered_variant_id: nil })],
            require_shipping: false,
            shippable_country_codes: [],
            ships_nowhere: false,
            custom_fields: [],
            withdrawal_consent: nil,
            supports_paypal: nil,
            paypal_order_merchant_id: nil,
            paypal_card_funding_disabled: false,
            link_disabled: false,
            has_offer_codes: false,
            has_tipping_enabled: false,
            analytics: product.analytics_data,
            exchange_rate: 1,
            currency_code: "usd",
            is_legacy_subscription: false,
            is_quantity_enabled: false,
            is_tiered_membership: false,
            price_cents: 100,
            buyer_currency_display: {
              product_id: product.external_id,
              buyer_currency_shown: "usd",
              product_currency: "usd",
              buyer_local_price_cents: nil,
              rate: nil,
              display_mode: "default"
            },
            pwyw: nil,
            installment_plan: nil,
            recurrences: nil,
            duration_in_months: 6,
            rental: nil,
            ppp_details: nil,
            can_gift: true,
            upsell: {
              id: upsell.external_id,
              position: nil,
              description: 'Visit <a href="https://google.com" target="_blank" rel="noopener">https://google.com</a> to learn more about this offer',
              text: "Take advantage of this excellent offer!",
            },
            archived: false,
            cross_sells: [
              {
                id: cross_sell2.external_id,
                position: nil,
                replace_selected_products: false,
                text: "Take advantage of this excellent offer!",
                description: '<a href="https://gumroad.com" target="_blank" rel="noopener">https://gumroad.com</a> is the best!',
                ratings: { count: 0, average: 0 },
                discount: {
                  type: "fixed",
                  cents: 100,
                  product_ids: [offered_product.external_id],
                  expires_at: nil,
                  minimum_quantity: nil,
                  duration_in_billing_cycles: nil,
                  minimum_amount_cents: nil,
                },
                offered_product: @instance.checkout_product(offered_product, offered_product.cart_item({}), {}, include_cross_sells: false),
                offered_product_cross_sell_ids: [],
              },
            ],
            bundle_products: [],
          },
          price: product.price_cents,
          option_id: options[1][:id],
          rent: false,
          quantity: nil,
          recurrence: nil,
          recommended_by: "discover",
          affiliate_id: nil,
          recommender_model_name: nil,
          call_start_time: nil,
          accepted_offer: nil,
          pay_in_installments: false,
          force_new_subscription: false
        }],
        max_allowed_cart_products: Cart::MAX_ALLOWED_CART_PRODUCTS,
        cart_save_debounce_ms: CheckoutPresenter::CART_SAVE_DEBOUNCE_DURATION_IN_SECONDS.in_milliseconds,
        tip_options: [5, 15, 25],
        default_tip_option: 15,
      )
    end

    it "allows adding products from a wishlist" do
      wishlist = create(:wishlist)
      physical_product = create(:product, :is_physical)
      create(:wishlist_product, wishlist:, product: physical_product, quantity: 5)
      rental_product = create(:product, purchase_type: :buy_and_rent, rental_price_cents: 99)
      create(:wishlist_product, wishlist:, product: rental_product, rent: true)
      subscription_product = create(:subscription_product)
      create(:wishlist_product, wishlist:, product: subscription_product, recurrence: "monthly")
      versioned_product = create(:product_with_digital_versions)
      create(:wishlist_product, wishlist:, product: versioned_product, variant: versioned_product.alive_variants.first)

      params = {
        wishlist: wishlist.external_id,
        recommended_by: "discover"
      }

      expect(@instance.checkout_props(params:, browser_guid:)).to include(
        add_products: [
          {
            product: a_hash_including(id: physical_product.external_id),
            price: physical_product.price_cents,
            option_id: nil,
            rent: false,
            quantity: 5,
            recurrence: nil,
            recommended_by: "discover",
            affiliate_id: wishlist.user.global_affiliate.external_id_numeric.to_s,
            recommender_model_name: nil,
            call_start_time: nil,
            accepted_offer: nil,
            pay_in_installments: false,
            force_new_subscription: false
          },
          {
            product: a_hash_including(id: rental_product.external_id),
            price: rental_product.rental_price_cents,
            option_id: nil,
            rent: true,
            quantity: 1,
            recurrence: nil,
            recommended_by: "discover",
            affiliate_id: wishlist.user.global_affiliate.external_id_numeric.to_s,
            recommender_model_name: nil,
            call_start_time: nil,
            accepted_offer: nil,
            pay_in_installments: false,
            force_new_subscription: false
          },
          {
            product: a_hash_including(id: subscription_product.external_id),
            price: subscription_product.price_cents,
            option_id: nil,
            rent: false,
            quantity: 1,
            recurrence: "monthly",
            recommended_by: "discover",
            affiliate_id: wishlist.user.global_affiliate.external_id_numeric.to_s,
            recommender_model_name: nil,
            call_start_time: nil,
            accepted_offer: nil,
            pay_in_installments: false,
            force_new_subscription: false,
            restart_intent: a_kind_of(String)
          },
          {
            product: a_hash_including(id: versioned_product.external_id),
            price: versioned_product.price_cents,
            option_id: versioned_product.options.first[:id],
            rent: false,
            quantity: 1,
            recurrence: nil,
            recommended_by: "discover",
            affiliate_id: wishlist.user.global_affiliate.external_id_numeric.to_s,
            recommender_model_name: nil,
            call_start_time: nil,
            accepted_offer: nil,
            pay_in_installments: false,
            force_new_subscription: false
          }
        ]
      )
    end

    it "does not raise when the wishlist owner has no global affiliate" do
      wishlist = create(:wishlist)
      product = create(:product)
      create(:wishlist_product, wishlist:, product:)

      wishlist.user.global_affiliate.mark_deleted!
      wishlist.user.reload

      props = @instance.checkout_props(params: { wishlist: wishlist.external_id, recommended_by: "discover" }, browser_guid:)

      expect(props[:add_products].map { |item| item[:affiliate_id] }).to all(be_nil)
    end

    it "does not add deleted wishlist products" do
      wishlist = create(:wishlist)
      alive_product = create(:wishlist_product, wishlist:)
      create(:wishlist_product, wishlist:, deleted_at: Time.current)

      params = {
        wishlist: wishlist.external_id,
        recommended_by: "discover"
      }

      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].sole[:product][:id]).to eq alive_product.product.external_id
    end

    it "keeps per-product query growth bounded when rendering a large wishlist" do
      wishlist = create(:wishlist)
      params = { wishlist: wishlist.external_id, recommended_by: "discover" }

      count_queries = ->(&block) do
        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          next if payload[:cached]
          next if payload[:name]&.match?(/SCHEMA|TRANSACTION/)
          queries << payload[:sql] if payload[:sql].present?
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
        queries
      end

      add_wishlist_product = -> { create(:wishlist_product, wishlist:, product: create(:product)) }

      3.times { add_wishlist_product.call }
      baseline = count_queries.call { @instance.checkout_props(params:, browser_guid:) }.size

      7.times { add_wishlist_product.call }
      grown = count_queries.call { @instance.checkout_props(params:, browser_guid:) }.size

      expect((grown - baseline) / 7.0).to be < 15
    end

    context "when gifting a wishlist product" do
      let(:user) { create(:user, name: "Jane Gumroad") }
      let(:wishlist) { create(:wishlist, user:) }
      let(:wishlist_product) { create(:wishlist_product, wishlist:) }

      let(:params) { { gift_wishlist_product: wishlist_product.external_id } }

      it "clears the cart and gifts the product" do
        expect(@instance.checkout_props(params:, browser_guid:)).to include(
          clear_cart: true,
          gift: {
            type: "anonymous",
            id: wishlist.user.external_id,
            name: wishlist.user.name,
            note: "",
            hideGifter: false
          },
          add_products: [{
            product: a_hash_including(id: wishlist_product.product.external_id),
            price: wishlist_product.product.price_cents,
            option_id: nil,
            rent: false,
            quantity: 1,
            recurrence: nil,
            recommended_by: RecommendationType::WISHLIST_RECOMMENDATION,
            affiliate_id: nil,
            recommender_model_name: nil,
            call_start_time: nil,
            accepted_offer: nil,
            pay_in_installments: false,
            force_new_subscription: false
          }]
        )
      end

      it "does not gift the product when the seller deleted the version" do
        product = create(:product_with_digital_versions)
        wishlist_product = create(:wishlist_product, wishlist:, product:, variant: product.alive_variants.first)
        wishlist_product.variant.mark_deleted!
        other_version = product.alive_variants.second

        # No row, no gift and the cart left alone: the buyer is not taken to a checkout for a
        # version they did not pick.
        expect(@instance.checkout_props(params: { gift_wishlist_product: wishlist_product.external_id }, browser_guid:))
          .to include(add_products: [], gift: nil, clear_cart: false)

        # The other version of the same product is still a valid gift, so this is not a
        # product-wide refusal.
        other_row = create(:wishlist_product, wishlist:, product:, variant: other_version)
        expect(@instance.checkout_props(params: { gift_wishlist_product: other_row.external_id }, browser_guid:)[:add_products].sole[:option_id])
          .to eq other_version.external_id
      end

      it "falls back to the username when the user has not set a name" do
        wishlist.user.update!(name: nil)

        expect(@instance.checkout_props(params:, browser_guid:)).to include(
          gift: {
            type: "anonymous",
            id: wishlist.user.external_id,
            name: wishlist.user.username,
            note: "",
            hideGifter: false
          }
        )
      end
    end

    it "does not add a wishlist product whose version the seller deleted" do
      wishlist = create(:wishlist)
      product = create(:product_with_digital_versions)
      deleted_version_row = create(:wishlist_product, wishlist:, product:, variant: product.alive_variants.first)
      alive_version_row = create(:wishlist_product, wishlist:, product:, variant: product.alive_variants.second)
      deleted_version_row.variant.mark_deleted!

      # Only the row for the deleted version goes; the other version stays in the cart, so the
      # buyer is never charged for the first option cart_item would have substituted.
      expect(@instance.checkout_props(params: { wishlist: wishlist.external_id, recommended_by: "discover" }, browser_guid:)[:add_products])
        .to contain_exactly(a_hash_including(option_id: alive_version_row.variant.external_id))
    end

    it "does not add unavailable wishlist products" do
      wishlist = create(:wishlist)
      available_product = create(:product)
      create(:wishlist_product, wishlist:, product: available_product)
      unpublished_product = create(:product, purchase_disabled_at: Time.current)
      create(:wishlist_product, wishlist:, product: unpublished_product)
      suspended_user_product = create(:product, user: create(:tos_user))
      create(:wishlist_product, wishlist:, product: suspended_user_product)

      params = {
        wishlist: wishlist.external_id,
        recommended_by: "discover"
      }

      expect(@instance.checkout_props(params:, browser_guid:)).to include(
        add_products: [
          {
            product: a_hash_including(id: available_product.external_id),
            price: available_product.price_cents,
            option_id: nil,
            rent: false,
            quantity: 1,
            recurrence: nil,
            recommended_by: "discover",
            affiliate_id: wishlist.user.global_affiliate.external_id_numeric.to_s,
            recommender_model_name: nil,
            call_start_time: nil,
            accepted_offer: nil,
            pay_in_installments: false,
            force_new_subscription: false
          }
        ]
      )
    end

    it "respects single-unit currencies in exchange_rate" do
      $currency_namespace = Redis::Namespace.new(:currencies, redis: $redis)
      $currency_namespace.set("JPY", 149)
      product = create(:product, price_cents: 1000, price_currency_type: "jpy")
      params = { product: product.unique_permalink }
      expect(@instance.checkout_props(params:, browser_guid:)[:add_products].first[:product][:exchange_rate]).to eq 1.49
    end

    context "when all PayPal sales are disabled" do
      let!(:product) { create(:product) }

      it "returns nil for supports_paypal when the creator does not have their PayPal account connected" do
        Feature.deactivate(:disable_braintree_sales)

        expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to eq "braintree"

        Feature.activate(:disable_paypal_sales)

        expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
      end

      it "returns nil for supports_paypal when the creator has their PayPal account connected" do
        create(:merchant_account_paypal, charge_processor_merchant_id: "CJS32DZ7NDN5L", user: product.user, country: "GB", currency: "gbp")
        create(:user_compliance_info, user: product.user)

        expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to eq "native"

        Feature.activate(:disable_paypal_sales)

        expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
      end
    end

    context "when buyer-currency presentment is available" do
      it "keeps PayPal available because selecting it flips the checkout to canonical USD" do
        seller = create(:user, disable_buyer_local_currency: false)
        create(:merchant_account_paypal, user: seller)
        product = create(:product, user: seller)
        buyer_currency_display = {
          display_mode: "buyer_local",
          buyer_currency_shown: Currency::CAD,
        }
        allow(Stripe).to receive(:api_key).and_return("sk_test_currency")
        allow(@instance).to receive(:buyer_currency_display_props).and_return(buyer_currency_display)
        Feature.activate_user(:buyer_local_currency, seller)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)

        # PR 1 suppressed PayPal server-side for presentment candidates because a quote
        # token sent with a PayPal order failed closed. The browser now gates the quote
        # and the display on the selected payment method (PayPal selected => canonical
        # USD end to end), so the server no longer needs to hide the option.
        expect(@instance.checkout_product(product, product.cart_item({}), {})[:product][:supports_paypal]).to eq "native"
      ensure
        Feature.deactivate_user(:buyer_local_currency, seller) if seller
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller) if seller
      end
    end

    describe "shippable country codes" do
      def checkout_product_props(product)
        @instance.checkout_product(product, product.cart_item({}), {})[:product]
      end

      def shippable_country_codes(product)
        checkout_product_props(product)[:shippable_country_codes]
      end

      it "leaves out a country the physical product excludes" do
        product = create(:physical_product)
        product.shipping_exclusions.create!(country_code: "US")

        expect(shippable_country_codes(product)).to include("CA", "DE")
        expect(shippable_country_codes(product)).not_to include("US")
        expect(checkout_product_props(product)[:ships_nowhere]).to be(false)
      end

      it "is empty when the physical product excludes every country it covers" do
        product = create(:physical_product)
        product.shipping_destinations.alive.each(&:destroy)
        product.shipping_destinations << ShippingDestination.new(country_code: "US", one_item_rate_cents: 0, multiple_items_rate_cents: 0)
        product.shipping_exclusions.create!(country_code: "US")

        expect(shippable_country_codes(product.reload)).to eq([])
        expect(checkout_product_props(product)[:ships_nowhere]).to be(true)
      end

      it "flags a product by its physical flag, not its native type" do
        product = create(:product, is_physical: true, require_shipping: true)
        product.shipping_destinations << ShippingDestination.new(country_code: "US", one_item_rate_cents: 0, multiple_items_rate_cents: 0)
        product.shipping_exclusions.create!(country_code: "US")

        expect(product.native_type).to eq(Link::NATIVE_TYPE_DIGITAL)
        expect(checkout_product_props(product.reload)[:ships_nowhere]).to be(true)
      end

      it "stays empty and unflagged for a digital product" do
        props = checkout_product_props(create(:product))

        expect(props[:shippable_country_codes]).to eq([])
        expect(props[:ships_nowhere]).to be(false)
      end

      it "does not flag a digital product that collects a shipping address" do
        props = checkout_product_props(create(:product, require_shipping: true))

        expect(props[:shippable_country_codes]).to eq([])
        expect(props[:ships_nowhere]).to be(false)
      end
    end

    context "when PayPal Connect sales are disabled" do
      before do
        Feature.activate(:disable_paypal_connect_sales)
        Feature.deactivate(:disable_braintree_sales)
      end

      context "when the product is a recurring subscription" do
        let (:product) { create(:subscription_product) }

        it "returns nil for supports_paypal" do
          expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
        end
      end

      context "when the product is not a recurring subscription" do
        let (:product) { create(:product) }

        it "returns braintree for supports_paypal" do
          expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to eq "braintree"
        end

        it "returns nil for supports_paypal if Braintree sales are also disabled" do
          Feature.activate(:disable_braintree_sales)
          expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
        end
      end
    end

    context "when PayPal Connect sales are disabled for NSFW products" do
      before do
        Feature.activate(:disable_nsfw_paypal_connect_sales)
      end

      context "when the product is NSFW" do
        let(:product) { create(:product, is_adult: true) }

        it "returns nil for supports_paypal" do
          expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
        end
      end

      context "when only the seller's bio holds an adult keyword" do
        let(:seller) { create(:user, bio: "Graphic design, Lingerie Manufacturer/sales, printing") }
        let(:product) { create(:product, user: seller, name: "Logo pack", description: "Vector logos") }

        before { create(:merchant_account_paypal, user: seller) }

        it "keeps PayPal at checkout" do
          expect(product.rated_as_adult?).to eq(true)
          expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to eq("native")
        end
      end

      context "when the seller's name holds an adult keyword" do
        let(:seller) { create(:user, name: "Boudoir Studio") }
        let(:product) { create(:product, user: seller, name: "Logo pack", description: "Vector logos") }

        before { create(:merchant_account_paypal, user: seller) }

        it "returns nil for supports_paypal" do
          expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
        end
      end
    end

    context "when Braintree sales are disabled" do
      before do
        Feature.activate(:disable_braintree_sales)
      end

      it "returns nil for supports_paypal if product doesn't support native PayPal" do
        product = create(:product)
        expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
      end

      it "returns native for supports_paypal if product supports native PayPal" do
        seller = create(:user)
        account = create(:merchant_account_paypal, user: seller)
        product = create(:product, user: seller)
        props = @instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product]
        expect(props).to include(supports_paypal: "native", paypal_order_merchant_id: account.charge_processor_merchant_id)
      end

      it "returns nil for supports_paypal if native PayPal is also disabled" do
        Feature.activate(:disable_paypal_connect_sales)

        seller = create(:user)
        create(:merchant_account_paypal, user: seller)
        product = create(:product, user: seller)

        expect(@instance.checkout_props(params: { product: product.unique_permalink }, browser_guid:)[:add_products].first[:product][:supports_paypal]).to be_nil
      end
    end

    context "when the product is a bundle product" do
      let(:bundle) { create(:product, is_bundle: true) }

      before do
        create(:bundle_product, bundle:, product: create(:product, :with_custom_fields, user: bundle.user, require_shipping: true), quantity: 2, position: 1)
        versioned_product = create(:product_with_digital_versions, user: bundle.user)
        versioned_product.alive_variants.second.update(price_difference_cents: 200)
        create(:bundle_product, bundle:, product: versioned_product, variant: versioned_product.alive_variants.second, position: 0)
        bundle.reload
      end

      it "includes the bundle products" do
        product_props = @instance.checkout_props(params: { product: bundle.unique_permalink }, browser_guid:)[:add_products].first[:product]
        expect(product_props[:require_shipping]).to eq(true)
        expect(product_props[:bundle_products]).to eq(
          [
            {
              product_id: bundle.bundle_products.second.product.external_id,
              name: "The Works of Edgar Gumstein",
              native_type: "digital",
              quantity: 1,
              thumbnail_url: nil,
              url: bundle.bundle_products.second.product.long_url,
              variant: { id: bundle.bundle_products.second.variant.external_id, name: "Untitled 2" },
              custom_fields: [],
            },
            {
              product_id: bundle.bundle_products.first.product.external_id,
              name: "The Works of Edgar Gumstein",
              native_type: "digital",
              quantity: 2,
              thumbnail_url: nil,
              url: bundle.bundle_products.first.product.long_url,
              variant: nil,
              custom_fields: [
                {
                  id: bundle.bundle_products.first.product.custom_fields.first.external_id,
                  name: "Text field",
                  required: false,
                  collect_per_product: false,
                  type: "text",
                },
                {
                  id: bundle.bundle_products.first.product.custom_fields.second.external_id,
                  name: "Checkbox field",
                  required: true,
                  collect_per_product: false,
                  type: "checkbox",
                },
                {
                  id: bundle.bundle_products.first.product.custom_fields.third.external_id,
                  name: "http://example.com",
                  required: true,
                  collect_per_product: false,
                  type: "terms",
                },
              ],
            },
          ]
        )
      end
    end
  end

  describe "#owned_products_in_cart" do
    let(:buyer) { create(:user) }
    let(:owned) { create(:product, name: "Owned thing") }
    let(:fresh) { create(:product, name: "Fresh thing") }
    let(:cart) { create(:cart, user: buyer) }
    let(:instance) { described_class.new(logged_in_user: buyer, ip: "104.193.168.19") }

    before do
      create(:free_purchase, link: owned, purchaser: buyer, email: buyer.email)
      create(:cart_product, cart:, product: owned)
      create(:cart_product, cart:, product: fresh)
    end

    it "returns only products the buyer already owns" do
      expect(instance.owned_products_in_cart(cart:)).to eq([{ permalink: owned.unique_permalink, option_id: nil, name: "Owned thing" }])
    end

    it "returns only the carted variant the buyer owns" do
      versioned = create(:product, name: "Versioned thing")
      category = create(:variant_category, link: versioned)
      owned_variant = create(:variant, variant_category: category)
      other_variant = create(:variant, variant_category: category)
      create(:purchase, link: versioned, email: buyer.email, purchaser: buyer, variant_attributes: [owned_variant])
      create(:cart_product, cart:, product: versioned, option: owned_variant)
      create(:cart_product, cart:, product: versioned, option: other_variant)

      expect(instance.owned_products_in_cart(cart: cart.reload)).to contain_exactly(
        { permalink: owned.unique_permalink, option_id: nil, name: "Owned thing" },
        { permalink: versioned.unique_permalink, option_id: owned_variant.external_id, name: "Versioned thing" },
      )
    end

    it "ignores a fully refunded purchase" do
      Purchase.where(link: owned).update_all(stripe_refunded: true)
      expect(instance.owned_products_in_cart(cart:)).to eq([])
    end

    it "returns nothing for a guest cart" do
      guest_cart = create(:cart, user: nil, email: buyer.email)
      create(:cart_product, cart: guest_cart, product: owned)
      expect(instance.owned_products_in_cart(cart: guest_cart)).to eq([])
    end

    it "returns nothing without a cart" do
      expect(instance.owned_products_in_cart(cart: nil)).to eq([])
    end
  end

  describe "#embeddable?" do
    let(:instance) { described_class.new(logged_in_user: nil, ip: "104.193.168.19") }
    let(:seller) { create(:user, embedded_checkout_sites: ["https://example.com"]) }
    let(:product) { create(:product, user: seller) }
    let(:other_product) { create(:product, user: create(:user, embedded_checkout_sites: ["https://example.com"])) }

    before { Feature.activate_user(:embedded_checkout, seller) }

    it "needs the flag on the seller of every product in the link" do
      expect(instance.embeddable?(params: { product: product.unique_permalink })).to be(true)
      expect(instance.embeddable?(params: { product: [product.unique_permalink, create(:product, user: seller).unique_permalink] })).to be(true)

      expect(instance.embeddable?(params: { product: other_product.unique_permalink })).to be(false)
      expect(instance.embeddable?(params: { product: [product.unique_permalink, other_product.unique_permalink] })).to be(false)
    end

    it "needs a website from the seller of every product in the link" do
      Feature.activate_user(:embedded_checkout, other_product.user)
      other_product.user.update!(embedded_checkout_sites: [])

      expect(instance.embeddable?(params: { product: other_product.unique_permalink })).to be(false)
      expect(instance.embeddable?(params: { product: [product.unique_permalink, other_product.unique_permalink] })).to be(false)
    end

    it "is false for a link without a known product and for a wishlist" do
      expect(instance.embeddable?(params: {})).to be(false)
      expect(instance.embeddable?(params: { product: "no-such-product" })).to be(false)
      expect(instance.embeddable?(params: { product: product.unique_permalink, wishlist: "abc" })).to be(false)
      expect(instance.embeddable?(params: { product: product.unique_permalink, gift_wishlist_product: "abc" })).to be(false)
    end
  end

  describe "#checkout_payment_props" do
    let(:instance) { described_class.new(logged_in_user: nil, ip: "104.193.168.19") }

    it "returns the payment configuration for an empty cart" do
      expect(instance.checkout_payment_props(params: {})).to include(
        integration: Checkout::StripePaymentPresenter::STRIPE_CARD_ELEMENT_INTEGRATION,
        fallback_reason: "empty_cart"
      )
    end

    it "recomputes the configuration from the cart it is given, so an edited cart gets its own lane" do
      # The whole reason this is a separate prop: the answer depends on the cart's contents, and the
      # checkout page re-requests it after every cart edit.
      #
      # A cart holding more sellers than the quote lane serves falls back to CardElement — and
      # removing one seller's item brings the very same cart under the limit, which is quotable and
      # mounts the buyer-currency element. The lane changes under an edit, which is only possible if
      # this prop is recomputed rather than frozen at page load.
      allow(Stripe).to receive(:api_key).and_return("sk_test_currency")
      # A Canadian buyer: the display currency has to differ from the product's USD pricing for the
      # cart to be a presentment candidate at all.
      allow(GeoIp).to receive(:lookup).and_call_original
      allow(GeoIp).to receive(:lookup).with("104.193.168.19").and_return(double(country_name: "Canada", country_code: "CA", region_name: nil))
      # The USD→CAD rate is normally kept warm in the cache by UpdateCurrenciesWorker; without it
      # the display falls back to canonical USD and no item is a presentment candidate.
      allow_any_instance_of(Checkout::StripePaymentPresenter).to receive(:buyer_local_currency_rate).and_return(BigDecimal("1.35"))
      sellers = Array.new(Checkout::BuyerCurrencyQuote::MAX_QUOTED_CHARGES + 1) { create(:user, disable_buyer_local_currency: false) }
      sellers.each do |seller|
        Feature.activate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME, seller)
        Feature.activate_user(Checkout::StripePaymentPresenter::PAYMENT_ELEMENT_WALLETS_FEATURE_NAME, seller)
        Feature.activate_user(:buyer_local_currency, seller)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
      end
      products = sellers.map { create(:product, user: _1, price_cents: 1234) }
      cart = create(:cart)
      products.each { create(:cart_product, cart:, product: _1, price: _1.price_cents) }

      over_limit = instance.checkout_payment_props(params: {}, cart:)
      expect(over_limit[:integration]).to eq(Checkout::StripePaymentPresenter::STRIPE_CARD_ELEMENT_INTEGRATION)
      expect(over_limit[:fallback_reason]).to eq("buyer_currency_presentment_unsupported")

      cart.cart_products.find_by(product: products.last).mark_deleted!
      cart.reload

      under_limit = instance.checkout_payment_props(params: {}, cart:)
      expect(under_limit[:integration]).to eq(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_INTEGRATION)
      expect(under_limit[:elements_options][:buyer_currency_presentment]).to be(true)
    ensure
      (sellers || []).each do |seller|
        Feature.deactivate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME, seller)
        Feature.deactivate_user(Checkout::StripePaymentPresenter::PAYMENT_ELEMENT_WALLETS_FEATURE_NAME, seller)
        Feature.deactivate_user(:buyer_local_currency, seller)
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
      end
    end

    it "recomputes the configuration for a multi-seller cart too" do
      # The companion to the case above: a cart spanning several sellers presents in the buyer's
      # currency rather than falling back. Dropping to one seller keeps that lane, so what the
      # recompute proves here is that the multi-seller cart is quoted at all — not that the lane
      # flips.
      allow(Stripe).to receive(:api_key).and_return("sk_test_currency")
      allow(GeoIp).to receive(:lookup).and_call_original
      allow(GeoIp).to receive(:lookup).with("104.193.168.19").and_return(double(country_name: "Canada", country_code: "CA", region_name: nil))
      allow_any_instance_of(Checkout::StripePaymentPresenter).to receive(:buyer_local_currency_rate).and_return(BigDecimal("1.35"))
      sellers = Array.new(2) { create(:user, disable_buyer_local_currency: false) }
      sellers.each do |seller|
        Feature.activate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME, seller)
        Feature.activate_user(Checkout::StripePaymentPresenter::PAYMENT_ELEMENT_WALLETS_FEATURE_NAME, seller)
        Feature.activate_user(:buyer_local_currency, seller)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
      end
      products = sellers.map { create(:product, user: _1, price_cents: 1234) }
      cart = create(:cart)
      products.each { create(:cart_product, cart:, product: _1, price: _1.price_cents) }

      multi_seller = instance.checkout_payment_props(params: {}, cart:)
      expect(multi_seller[:integration]).to eq(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_INTEGRATION)
      expect(multi_seller[:elements_options][:buyer_currency_presentment]).to be(true)

      cart.cart_products.find_by(product: products.last).mark_deleted!
      cart.reload

      single_seller = instance.checkout_payment_props(params: {}, cart:)
      expect(single_seller[:integration]).to eq(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_INTEGRATION)
      expect(single_seller[:elements_options][:buyer_currency_presentment]).to be(true)
    ensure
      (sellers || []).each do |seller|
        Feature.deactivate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME, seller)
        Feature.deactivate_user(Checkout::StripePaymentPresenter::PAYMENT_ELEMENT_WALLETS_FEATURE_NAME, seller)
        Feature.deactivate_user(:buyer_local_currency, seller)
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
      end
    end

    it "includes the products the request's params add, which are not in the cart yet" do
      # The "buy now" links land on checkout with the product in params rather than in a saved
      # cart, so the payment configuration has to see those items too — otherwise the first render
      # of a direct-purchase checkout would report an empty cart.
      product = create(:product, price_cents: 1234)

      props = instance.checkout_payment_props(params: { product: product.unique_permalink })

      expect(props[:fallback_reason]).not_to eq("empty_cart")
    end
  end

  describe "#checkout_product" do
    it "eager loads purchases to avoid N+1 queries" do
      seller = create(:named_user)
      product = create(:product, user: seller)
      other_products = create_list(:product, 3, user: seller)

      buyer = create(:user)
      other_products.each do |other_product|
        variant = create(:variant, variant_category: create(:variant_category, link: other_product))
        create(:purchase, link: other_product, purchaser: buyer, variant_attributes: [variant])
      end

      instance = described_class.new(logged_in_user: buyer, ip: "127.0.0.1")
      cart_item = product.cart_item({})

      queries = []
      callback = lambda { |_name, _start, _finish, _id, payload|
        queries << payload[:sql] if payload[:sql] && !payload[:name]&.match?(/SCHEMA|TRANSACTION/)
      }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        instance.checkout_product(product, cart_item, {})
      end

      purchase_queries = queries.select { |sql| sql.match?(/purchases/i) }
      expect(purchase_queries.size).to be <= 2
    end

    it "hides a cross-sell the buyer has already purchased" do
      seller = create(:named_user)
      product = create(:product, user: seller)
      offered_product = create(:product, user: seller)
      create(:upsell, selected_products: [product], seller:, product: offered_product, cross_sell: true)

      buyer = create(:user)
      instance = described_class.new(logged_in_user: buyer, ip: "127.0.0.1")
      cart_item = product.cart_item({})

      expect(instance.checkout_product(product, cart_item, {})[:product][:cross_sells]).to be_present

      create(:purchase, link: offered_product, purchaser: buyer)

      instance = described_class.new(logged_in_user: buyer, ip: "127.0.0.1")
      expect(instance.checkout_product(product, cart_item, {})[:product][:cross_sells]).to be_empty
    end

    context "when a product is only sold with another product" do
      let(:seller) { create(:named_user) }
      let(:main_product) { create(:product, user: seller) }
      let(:add_on) { create(:product, user: seller, add_on_only: true) }
      let!(:offer) { create(:upsell, seller:, product: add_on, cross_sell: true, selected_products: [main_product]) }
      let(:instance) { described_class.new(logged_in_user: nil, ip: "127.0.0.1", browser_guid: SecureRandom.uuid) }

      before { Feature.activate_user(:add_on_only_products, seller) }

      it "tells checkout which products sell it, on its own line and in their offers" do
        sold_with = { any: false, permalinks: [main_product.unique_permalink] }

        expect(instance.checkout_product(add_on, add_on.cart_item({}), {})[:product]).to include(sold_with:)
        main_line = instance.checkout_product(main_product, main_product.cart_item({}), {})
        expect(main_line[:product]).not_to have_key(:sold_with)
        expect(main_line[:product][:cross_sells].sole[:offered_product][:product]).to include(sold_with:)
      end

      it "leaves them out when the buyer has one of them, or when the offer sells it alone" do
        create(:free_purchase, link: main_product, browser_guid: instance.browser_guid)
        expect(instance.checkout_product(add_on, add_on.cart_item({}), {})[:product]).not_to have_key(:sold_with)

        guest = described_class.new(logged_in_user: nil, ip: "127.0.0.1", browser_guid: SecureRandom.uuid)
        offer.update!(replace_selected_products: true)
        main_line = guest.checkout_product(main_product, main_product.cart_item({}), {})
        replacement = main_line[:product][:cross_sells].sole[:offered_product][:product]
        expect(replacement).not_to have_key(:sold_with)
        expect(replacement).to include(add_on_only: true)
      end

      it "doesn't offer it next to another product that isn't sold on its own" do
        create(:upsell, seller:, product: create(:product, user: seller, add_on_only: true), cross_sell: true, selected_products: [add_on, main_product])

        expect(instance.checkout_product(add_on, add_on.cart_item({}), {})[:product][:cross_sells]).to be_empty
        expect(instance.checkout_product(main_product, main_product.cart_item({}), {})[:product][:cross_sells].size).to eq(2)
      end
    end

    it "gives each offer the place the seller chose while the feature is on" do
      seller = create(:named_user)
      product = create(:product_with_digital_versions, user: seller)
      version_upgrade = create(:upsell, seller:, product:)
      add_on, unplaced_add_on = create_list(:upsell, 2, seller:, cross_sell: true, selected_products: [product])
      seller.update!(checkout_upsell_order: [add_on.id, version_upgrade.id])
      positions = lambda do
        product_props = described_class.new(logged_in_user: nil, ip: "127.0.0.1").checkout_product(product, product.cart_item({}), {})[:product]
        [product_props[:upsell], *product_props[:cross_sells]].to_h { [_1[:id], _1[:position]] }
      end

      expect(positions.call).to eq(add_on.external_id => nil, version_upgrade.external_id => nil, unplaced_add_on.external_id => nil)

      Feature.activate_user(:checkout_upsell_order, seller)
      expect(positions.call).to eq(add_on.external_id => 0, version_upgrade.external_id => 1, unplaced_add_on.external_id => nil)
    end

    context "when a cross-sell follows the version the buyer selected" do
      let(:seller) { create(:named_user) }
      let(:product) { create(:product, user: seller) }
      let(:offered_product) { create(:product, user: seller) }
      let(:source_versions) do
        category = create(:variant_category, title: "License", link: product)
        ["Single License", "Team License"].map { |name| create(:variant, variant_category: category, name:) }
      end
      let(:offered_versions) do
        category = create(:variant_category, title: "License", link: offered_product)
        ["Single License", "Team License"].map { |name| create(:variant, variant_category: category, name:) }
      end
      let(:cart_item) { product.cart_item({ option: source_versions.second.external_id }) }

      def offered_option_id
        create(:upsell, selected_products: [product], seller:, product: offered_product, cross_sell: true,
                        variant: offered_versions.first, offer_matching_version: @matching)
        instance = described_class.new(logged_in_user: nil, ip: "127.0.0.1")
        instance.checkout_product(product, cart_item, {})[:product][:cross_sells].first[:offered_product][:option_id]
      end

      it "offers the offered product's version with the same name" do
        @matching = true
        expect(offered_option_id).to eq(offered_versions.second.external_id)
      end

      it "offers the configured version when the offer doesn't follow the buyer's selection" do
        @matching = false
        expect(offered_option_id).to eq(offered_versions.first.external_id)
      end

      it "offers the configured version when the products share no version name" do
        @matching = true
        source_versions.second.update!(name: "Studio License")
        expect(offered_option_id).to eq(offered_versions.first.external_id)
      end
    end

    it "only queries purchases of the cross-sell candidate products, not the buyer's whole history" do
      seller = create(:named_user)
      product = create(:product, user: seller)
      offered_product = create(:product, user: seller)
      create(:upsell, selected_products: [product], seller:, product: offered_product, cross_sell: true)

      # A buyer with purchases of many unrelated products. The cross-sell check should
      # not load these — it should only look at purchases of the offered product.
      buyer = create(:user)
      create_list(:product, 5, user: seller).each do |unrelated_product|
        create(:purchase, link: unrelated_product, purchaser: buyer)
      end

      instance = described_class.new(logged_in_user: buyer, ip: "127.0.0.1")
      cart_item = product.cart_item({})

      queries = []
      callback = lambda { |_name, _start, _finish, _id, payload|
        queries << payload[:sql] if payload[:sql] && !payload[:name]&.match?(/SCHEMA|TRANSACTION/)
      }

      cross_sells = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        cross_sells = instance.checkout_product(product, cart_item, {})[:product][:cross_sells]
      end

      expect(cross_sells).to be_present
      purchase_queries = queries.select { |sql| sql.match?(/FROM `purchases`/i) }
      # One query for the offered product's purchases; none should be an unscoped load
      # of the buyer's full purchase history.
      expect(purchase_queries).to all(match(/`purchases`\.`link_id`/))
    end
  end

  describe "#subscription_manager_props", :vcr do
    context "tiered membership product" do
      before :each do
        @product = create(:membership_product_with_preset_tiered_pricing)
        @merchant_account = create(
          :merchant_account,
          user: nil,
          charge_processor_merchant_id: nil
        )
        @default_tier = @product.default_tier
        @product_price = @product.prices.alive.find_by(recurrence: "monthly")
        @tier_price = @default_tier.prices.alive.find_by(recurrence: "monthly")
        @original_price_cents = @tier_price.price_cents
        @subscription = create(:subscription, link: @product, price: @product.default_price, credit_card: create(:credit_card), cancelled_at: 1.week.from_now)
        @purchase = create(:membership_purchase, link: @product, subscription: @subscription,
                                                 email: "jgumroad@example.com", full_name: "Jane Gumroad",
                                                 street_address: "100 Main St", city: "San Francisco", state: "CA",
                                                 zip_code: "00000", country: "USA", variant_attributes: [@default_tier],
                                                 price_cents: @original_price_cents, merchant_account: @merchant_account)
      end

      it "asks for new payment details after the creator cancels a membership with a trial",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        @product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
        @subscription.update!(cancelled_by_buyer: false, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
        presenter = described_class.new(logged_in_user: @subscription.user, ip: "127.0.0.1")

        props = presenter.subscription_manager_props(subscription: @subscription.reload)
        expect(props[:used_card]).to be_nil
        expect(props[:subscription][:requires_new_payment_method]).to be(true)

        @subscription.update!(cancelled_by_buyer: true)
        expect(presenter.subscription_manager_props(subscription: @subscription.reload)[:used_card]).to be_present
      end

      it "runs as many queries for many tiers as for a few",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        load_options = lambda do
          queries = []
          counter = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
          subscription = Subscription.find(@subscription.id)
          props = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
            described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription:)
          end
          [props[:product][:options].map { _1.slice(:quantity_left, :recurrence_price_values) }, queries.size]
        end
        load_options.call
        options, query_count = load_options.call
        expect(options.size).to eq(2)

        3.times do |index|
          tier = create(:variant, variant_category: @product.tier_category, max_purchase_count: 10, sales_count_for_inventory_cache: index)
          tier.save_recurring_prices!("monthly" => { enabled: true, price: index + 7 })
        end

        more_options, more_query_count = load_options.call
        expect(more_options.last(3)).to eq(
          [
            { quantity_left: 10, recurrence_price_values: { "monthly" => { price_cents: 700, suggested_price_cents: nil } } },
            { quantity_left: 9, recurrence_price_values: { "monthly" => { price_cents: 800, suggested_price_cents: nil } } },
            { quantity_left: 8, recurrence_price_values: { "monthly" => { price_cents: 900, suggested_price_cents: nil } } },
          ]
        )
        expect(more_query_count).to eq(query_count)
      end

      it "keeps the old price when a paid member restarts before renewal",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        @subscription.update!(cancelled_by_buyer: true, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
        @tier_price.update!(price_cents: 800)
        props = described_class.new(logged_in_user: @subscription.user, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)
        expect(props[:subscription]).to include(is_overdue_for_charge: false, next_charge_price: @original_price_cents)

        params = { variants: [@default_tier.external_id], price_id: @product_price.external_id, quantity: 1,
                   perceived_price_cents: 800, perceived_upgrade_price_cents: 0, use_existing_card: true }
        result = Subscription::UpdaterService.new(subscription: @subscription, params:, logged_in_user: @subscription.user,
                                                  gumroad_guid: SecureRandom.uuid, remote_ip: "127.0.0.1").perform

        expect(result).to include(success: true)
        expect(@subscription.reload.next_charge_price_cents).to eq(props[:subscription][:next_charge_price])
      end

      [[800, 400, false], [150, 150, true]].each do |tier_price, expected, keeps_price|
        it "quotes the retained discount when a trial restarts at a #{tier_price} cent tier price",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
          code = create(:percentage_offer_code, user: @product.user, products: [@product], amount_percentage: 50)
          @purchase.update!(offer_code: code, displayed_price_cents: 150)
          @purchase.create_purchase_offer_code_discount!(offer_code: code, offer_code_amount: 50, offer_code_is_percent: true,
                                                         pre_discount_minimum_price_cents: 300)
          @subscription.update!(cancelled_by_buyer: true, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, free_trial_ends_at: 1.week.from_now)
          @tier_price.update!(price_cents: tier_price)

          props = described_class.new(logged_in_user: @subscription.user, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          params = { variants: [@default_tier.external_id], price_id: @product_price.external_id, quantity: 1,
                     perceived_price_cents: props[:subscription][:next_charge_price], perceived_upgrade_price_cents: 0, use_existing_card: true }
          result = Subscription::UpdaterService.new(subscription: @subscription, params:, logged_in_user: @subscription.user,
                                                    gumroad_guid: SecureRandom.uuid, remote_ip: "127.0.0.1").perform

          expect(result).to include(success: true)
          expect(@subscription.reload.next_charge_price_cents).to eq(expected)
          expect(props[:subscription][:keeps_trial_price]).to eq(keeps_price)
          expect(props[:subscription][:next_charge_price]).to eq(expected)
        end
      end

      [[250, 200, 0], [400, 500, 0], [400, 350, 350]].each do |minimum, tier_price, expected|
        it "quotes the renewal after a trial changes to #{tier_price} cents with a #{minimum} cent discount minimum",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
          create(:tiered_offer_code, user: @product.user, products: [@product], minimum_amount_cents: minimum,
                                     ownership_duration_tiers: [{ "months" => 0, "amount_percentage" => 100 }, { "months" => 12, "amount_percentage" => 0 }])
          @subscription.update!(cancelled_by_buyer: true, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, free_trial_ends_at: 1.week.from_now)
          @tier_price.update!(price_cents: tier_price)
          props = described_class.new(logged_in_user: @subscription.user, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          expect(props[:subscription][:next_charge_price]).to eq(expected)
          params = { variants: [@default_tier.external_id], price_id: @product_price.external_id, quantity: 1,
                     perceived_price_cents: tier_price, perceived_upgrade_price_cents: 0, use_existing_card: true }
          result = Subscription::UpdaterService.new(subscription: @subscription, params:, logged_in_user: @subscription.user,
                                                    gumroad_guid: SecureRandom.uuid, remote_ip: "127.0.0.1").perform

          expect(result).to include(success: true)
          expect(@subscription.reload.next_charge_price_cents).to eq(props[:subscription][:next_charge_price])
        end
      end

      it "quotes the new tier price when a member restarts during a trial",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        @subscription.update!(cancelled_by_buyer: true, cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, free_trial_ends_at: 1.week.from_now)
        @tier_price.update!(price_cents: 800)

        props = described_class.new(logged_in_user: @subscription.user, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        expect(props[:subscription][:next_charge_price]).to eq(800)
      end

      it "resolves each tier's plan-change discount without the code's spend minimum",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        tier1 = @product.tier_category.variants.first
        tier2 = @product.tier_category.variants.second
        @purchase.update!(offer_code: create(:offer_code, products: [@product], variants: [tier1], minimum_amount_cents: 50_00))
        @subscription.reload

        subscription = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)[:subscription]

        expect(subscription[:discount]).not_to have_key(:minimum_amount_cents)
        expect(subscription[:option_discounts][tier1.external_id]).to eq(subscription[:discount])
        expect(subscription[:option_discounts]).to include(tier2.external_id => nil)
      end

      it "returns subscription data object for the subscription manage page" do
        @purchase.update!(offer_code: create(:offer_code, products: [@product]))
        @subscription.reload
        tier1 = @product.tier_category.variants.first
        tier2 = @product.tier_category.variants.second

        discount = { type: "fixed", cents: 100, product_ids: [@product.external_id], expires_at: nil, minimum_quantity: nil, duration_in_billing_cycles: nil }
        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)
        expect(result).to eq({
                               product: {
                                 id: @product.external_id,
                                 name: @product.name,
                                 native_type: @product.native_type,
                                 supports_paypal: nil,
                                 paypal_order_merchant_id: nil,
                                 paypal_card_funding_disabled: false,
                                 link_disabled: false,
                                 creator: {
                                   id: @product.user.external_id,
                                   name: @product.user.username,
                                   profile_url: @product.user.profile_url,
                                   avatar_url: @product.user.avatar_url,
                                 },
                                 require_shipping: false,
                                 shippable_country_codes: [],
                                 ships_nowhere: false,
                                 custom_fields: [],
                                 currency_code: "usd",
                                 permalink: @product.unique_permalink,
                                 options: [{
                                   description: "",
                                   id: tier1.external_id,
                                   is_pwyw: false,
                                   name: "First Tier",
                                   price_difference_cents: nil,
                                   quantity_left: nil,
                                   recurrence_price_values: { "monthly" => { price_cents: 300, suggested_price_cents: nil } },
                                   duration_in_minutes: nil,
                                 }, {
                                   description: "",
                                   id: tier2.external_id,
                                   is_pwyw: false,
                                   name: "Second Tier",
                                   price_difference_cents: 0,
                                   quantity_left: nil,
                                   recurrence_price_values: { "monthly" => { price_cents: 500, suggested_price_cents: nil } },
                                   duration_in_minutes: nil,
                                 }],
                                 pwyw: nil,
                                 price_cents: 0,
                                 buyer_currency_display: {
                                   product_id: @product.external_id,
                                   buyer_currency_shown: "usd",
                                   product_currency: "usd",
                                   buyer_local_price_cents: nil,
                                   rate: nil,
                                   display_mode: "default"
                                 },
                                 installment_plan: nil,
                                 is_tiered_membership: true,
                                 is_legacy_subscription: false,
                                 recurrences: [{ id: @product_price.external_id, price_cents: 0, recurrence: "monthly" }],
                                 exchange_rate: 1,
                                 is_multiseat_license: false,
                               },
                               subscription: {
                                 id: @subscription.external_id,
                                 option_id: @default_tier.external_id,
                                 recurrence: "monthly",
                                 quantity: 1,
                                 price: @original_price_cents,
                                 pre_discount_price: @original_price_cents,
                                 next_charge_price: @original_price_cents,
                                 keeps_trial_price: false,
                                 original_price: @subscription.original_purchase.displayed_price_cents,
                                 remaining_discount: nil,
                                 prorated_discount_price_cents: @subscription.prorated_discount_price_cents,
                                 alive: false,
                                 pending_cancellation: true,
                                 requires_new_payment_method: false,
                                 discount:,
                                 option_discounts: { tier1.external_id => discount, tier2.external_id => discount },
                                 end_time_of_subscription: @subscription.end_time_of_subscription.iso8601,
                                 successful_purchases_count: 1,
                                 remaining_charges_count: nil,
                                 is_in_free_trial: false,
                                 is_test: false,
                                 is_overdue_for_charge: false,
                                 payment_method_update_required: false,
                                 payment_method_confirmation_pending: false,
                                 is_gift: false,
                                 is_installment_plan: false,
                                 current_recurrence_available: true,
                               },
                               contact_info: { city: "San Francisco", country: "US", email: @subscription.email, full_name: "Jane Gumroad", state: "CA", street: "100 Main St", zip: "00000" },
                               discover_url: discover_url(protocol: PROTOCOL, host: DISCOVER_DOMAIN),
                               countries: Compliance::Countries.for_select.to_h,
                               us_states: STATES,
                               ca_provinces: Compliance::Countries.subdivisions_for_select(Compliance::Countries::CAN.alpha2).map(&:first),
                               used_card: { expiration_date: "12/24", number: "**** **** **** 4242", type: "visa", requires_mandate: false },
                               used_paypal: nil,
                               recaptcha_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"),
                               paypal_client_id: PAYPAL_PARTNER_CLIENT_ID,
                               request_apple_pay_merchant_tokens: false,
                             })
      end

      it "shows when the buyer must update the payment method" do
        Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
        @subscription.update!(cancelled_at: nil, price: @tier_price)
        @subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
        @subscription.reload

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)

        expect(result[:subscription]).to include(payment_method_update_required: true, payment_method_confirmation_pending: false)
      ensure
        Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
      end

      it "shows a card the bank is still confirming as pending instead of asking for a new payment method",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/shows_when_the_buyer_must_update_the_payment_method" } do
        Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
        @subscription.update!(
          cancelled_at: nil,
          price: @tier_price,
          stripe_mandate_id: "mandate_pending",
          renewal_disabled_due_to_indian_card_mandate: true,
          indian_card_mandate_hold_pending: true
        )
        @subscription.reload

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)

        expect(result[:subscription]).to include(payment_method_update_required: false, payment_method_confirmation_pending: true)
      ensure
        Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
      end

      it "reports the charges still owed for a fixed-length subscription",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        @subscription.update!(charge_occurrence_count: 3)

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        # One successful charge (the original purchase) out of three has been collected.
        expect(result[:subscription][:remaining_charges_count]).to eq(2)
      end

      it "reports the buyer's recurrence as unavailable once the seller retires it",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        @product.prices.alive.is_buy.find_by!(recurrence: @subscription.recurrence).mark_deleted!

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        expect(result[:subscription][:current_recurrence_available]).to eq(false)
        # Still offered, so the buyer's own plan stays selected rather than shifting to a neighbour.
        expect(result[:product][:recurrences].map { _1[:recurrence] }).to include(@subscription.recurrence)
      end

      it "exposes a PayPal payment method as used_paypal and not as used_card",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        paypal_card = build(:credit_card, chargeable: build(:native_paypal_chargeable))
        allow_any_instance_of(Subscription).to receive(:credit_card_to_charge).and_return(paypal_card)

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        expect(result[:used_card]).to be_nil
        expect(result[:used_paypal]).to eq(visual: paypal_card.visual, usable: false)
      end

      context "when the card to charge is a PayPal account",
              vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        let(:native_paypal_card) { create(:credit_card, chargeable: build(:native_paypal_chargeable)) }
        let(:braintree_paypal_card) do
          native_paypal_card.tap { _1.update!(charge_processor_id: BraintreeChargeProcessor.charge_processor_id, braintree_customer_id: "braintree-customer-id") }
        end

        def used_payment_method
          described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload).slice(:used_card, :used_paypal)
        end

        it "returns the subscription's own PayPal account as usable while the seller can charge it" do
          create(:merchant_account_paypal, user: @product.user)
          @subscription.update!(credit_card: native_paypal_card)

          expect(used_payment_method).to eq(used_card: nil, used_paypal: { visual: native_paypal_card.visual, usable: true })
        end

        it "falls back to the subscriber's own PayPal account when the subscription has no card" do
          create(:merchant_account_paypal, user: @product.user)
          @subscription.update!(credit_card: nil)
          @subscription.user.update!(credit_card: native_paypal_card)

          expect(used_payment_method).to eq(used_card: nil, used_paypal: { visual: native_paypal_card.visual, usable: true })
        end

        it "marks a native PayPal account unusable once the seller has no PayPal account to charge it through" do
          @subscription.update!(credit_card: native_paypal_card)

          expect(used_payment_method[:used_paypal]).to eq(visual: native_paypal_card.visual, usable: false)
        end

        it "keeps a Braintree PayPal account usable for renewals after the seller connects native PayPal" do
          create(:merchant_account_paypal, user: @product.user)
          @subscription.update!(credit_card: braintree_paypal_card, cancelled_at: nil)

          expect(used_payment_method[:used_paypal]).to eq(visual: braintree_paypal_card.visual, usable: true)
        end

        it "marks a Braintree PayPal account unusable for a restart once the seller connects native PayPal" do
          create(:merchant_account_paypal, user: @product.user)
          @subscription.update!(credit_card: braintree_paypal_card)

          expect(used_payment_method[:used_paypal]).to eq(visual: braintree_paypal_card.visual, usable: false)
        end

        it "keeps a Braintree PayPal account usable for a restart while the seller has no native PayPal" do
          @subscription.update!(credit_card: braintree_paypal_card)

          expect(used_payment_method[:used_paypal]).to eq(visual: braintree_paypal_card.visual, usable: true)
        end
      end

      it "requests Apple Pay merchant tokens when the seller is in the rollout",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        Feature.activate_user(Checkout::StripePaymentPresenter::APPLE_PAY_MERCHANT_TOKENS_FEATURE_NAME, @subscription.seller)

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        expect(result[:request_apple_pay_merchant_tokens]).to eq(true)
      end

      it "carries the seller's Link opt-out onto the manage page's own payment config",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        @product.user.update!(link_disabled: true)

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        # The manage page builds its own card-element config instead of taking checkout's, so this
        # payload key is the only thing that stops Link's save-info block there.
        expect(result[:product][:link_disabled]).to eq(true)
      end

      it "does not return a deleted original offer code discount",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        offer_code = create(:offer_code, products: [@product])
        @purchase.update!(offer_code:)
        @purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 100,
          offer_code_is_percent: false,
          pre_discount_minimum_price_cents: @purchase.minimum_paid_price_cents_per_unit_before_discount
        )
        offer_code.mark_deleted!

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        expect(result[:subscription][:discount]).to be_nil
      end

      it "does not return an ineligible tiered existing-customer discount",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        buyer = create(:user)
        ownership_product = create(:product, user: @product.user)
        qualifying_purchase = create(:purchase,
                                     purchaser: buyer,
                                     link: ownership_product,
                                     seller: @product.user,
                                     created_at: 13.months.ago)
        discounted_price_cents = @original_price_cents -
                                 OfferCode.new(amount_percentage: 25).amount_off(@original_price_cents)
        offer_code = create(:offer_code,
                            user: @product.user,
                            products: [@product],
                            ownership_products: [ownership_product],
                            existing_customers_only: true,
                            amount_cents: nil,
                            amount_percentage: 25,
                            ownership_duration_tiers: [
                              { "months" => 0, "amount_percentage" => 25 },
                              { "months" => 12, "amount_percentage" => 50 },
                            ])
        @subscription.update!(user: buyer)
        @purchase.update!(purchaser: buyer,
                          offer_code:,
                          price_cents: discounted_price_cents,
                          displayed_price_cents: discounted_price_cents)
        @purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 25,
          offer_code_is_percent: true,
          pre_discount_minimum_price_cents: @purchase.minimum_paid_price_cents_per_unit_before_discount
        )
        qualifying_purchase.update!(stripe_refunded: true)

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        expect(result[:subscription][:price]).to eq(@original_price_cents)
        expect(result[:subscription][:discount]).to be_nil
      end

      it "uses the logged-in viewer for renewal discount eligibility",
         vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
        buyer = create(:user)
        ownership_product = create(:product, user: @product.user)
        create(:purchase,
               purchaser: buyer,
               link: ownership_product,
               seller: @product.user,
               created_at: 13.months.ago)
        offer_code = create(:offer_code,
                            user: @product.user,
                            products: [@product],
                            ownership_products: [ownership_product],
                            existing_customers_only: true,
                            amount_cents: nil,
                            amount_percentage: 0,
                            ownership_duration_tiers: [
                              { "months" => 0, "amount_percentage" => 0 },
                              { "months" => 12, "amount_percentage" => 50 },
                            ])
        @subscription.update!(user: buyer)
        @purchase.update!(purchaser: buyer, offer_code:)
        @purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 0,
          offer_code_is_percent: true,
          pre_discount_minimum_price_cents: @purchase.minimum_paid_price_cents_per_unit_before_discount
        )

        guest_result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)
        buyer_result = described_class.new(logged_in_user: buyer, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

        expect(guest_result[:subscription][:price]).to eq(@original_price_cents)
        expect(guest_result[:subscription][:discount]).to be_nil
        expect(buyer_result[:subscription][:price]).to eq(@original_price_cents - OfferCode.new(amount_percentage: 50).amount_off(@original_price_cents))
        expect(buyer_result[:subscription][:discount]).to include(type: "percent", percents: 50)
      end

      context "membership missing variants" do
        before :each do
          @purchase.variant_attributes = []
        end

        it "returns the default tier variant ID" do
          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)

          expect(result[:subscription][:option_id]).to eq @default_tier.external_id
        end

        context "when price has changed" do
          it "uses the new price for the default tier price" do
            @tier_price.update!(price_cents: @original_price_cents + 500)

            result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)

            variant_data = result[:product][:options][0]

            expect(variant_data[:id]).to eq @default_tier.external_id
            expect(variant_data[:recurrence_price_values]["monthly"][:price_cents]).to eq @tier_price.price_cents
          end
        end
      end

      context "membership for PWYW tier" do
        before do
          @default_tier.update!(customizable_price: true)
          @pwyw_price_cents = @original_price_cents + 200
          @subscription.original_purchase.update!(displayed_price_cents: @pwyw_price_cents)
        end

        it "returns the correct current subscription price and tier displayed price" do
          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)
          current_subscription_price = result[:subscription][:price]
          displayed_tier_price = result[:product][:options][0][:recurrence_price_values]["monthly"][:price_cents]

          expect(current_subscription_price).to eq @pwyw_price_cents
          expect(displayed_tier_price).to eq @original_price_cents
        end

        it "keeps the buyer's chosen price before a fixed once-per-cart discount",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/membership_for_PWYW_tier/returns_the_correct_current_subscription_price_and_tier_displayed_price" } do
          offer_code = create(:offer_code, user: @product.user, products: [@product], amount_cents: 100, once_per_cart: true)
          @purchase.update!(offer_code:, displayed_price_cents: @pwyw_price_cents - offer_code.amount_cents)
          @purchase.create_purchase_offer_code_discount!(
            offer_code:,
            offer_code_amount: offer_code.amount_cents,
            offer_code_is_percent: false,
            once_per_cart: true,
            pre_discount_minimum_price_cents: @original_price_cents,
            pre_discount_displayed_price_cents: @pwyw_price_cents
          )

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          expect(result[:subscription]).to include(
            price: @pwyw_price_cents - offer_code.amount_cents,
            pre_discount_price: @pwyw_price_cents
          )
        end

        it "keeps the reconstructed PWYW price when a fixed renewal discount replaces a cached percentage discount",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/membership_for_PWYW_tier/returns_the_correct_current_subscription_price_and_tier_displayed_price" } do
          tiered_offer_code = create(:tiered_offer_code, user: @product.user, products: [@product], code: "tiered")
          buyer = create(:user)
          @purchase.update!(offer_code: tiered_offer_code, displayed_price_cents: @pwyw_price_cents, purchaser: buyer, email: buyer.email)
          @purchase.create_purchase_offer_code_discount!(
            offer_code: tiered_offer_code,
            offer_code_amount: 50,
            offer_code_is_percent: true,
            pre_discount_minimum_price_cents: @original_price_cents
          )
          fixed_offer_code = create(:offer_code, :for_existing_customers, user: @product.user, products: [@product], code: "fixed", amount_cents: 200, once_per_cart: true)

          result = described_class.new(logged_in_user: buyer, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          expect(result[:subscription]).to include(
            discount: hash_including(type: "fixed", cents: fixed_offer_code.amount_cents, once_per_cart: true),
            price: 2 * @pwyw_price_cents - fixed_offer_code.amount_cents,
            pre_discount_price: 2 * @pwyw_price_cents
          )
        end

        it "keeps installment management at the next installment price",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/membership_for_PWYW_tier/returns_the_correct_current_subscription_price_and_tier_displayed_price" } do
          offer_code = create(:offer_code, user: @product.user, products: [@product], amount_cents: 100, once_per_cart: true)
          @purchase.update!(offer_code:, displayed_price_cents: @pwyw_price_cents - offer_code.amount_cents)
          @purchase.create_purchase_offer_code_discount!(
            offer_code:,
            offer_code_amount: offer_code.amount_cents,
            offer_code_is_percent: false,
            once_per_cart: true,
            pre_discount_minimum_price_cents: @original_price_cents,
            pre_discount_displayed_price_cents: @pwyw_price_cents
          )
          allow(@subscription).to receive(:is_installment_plan).and_return(true)
          allow(@subscription).to receive(:current_subscription_price_cents).and_return(300)
          allow(@subscription).to receive(:recurrence).and_return("monthly")
          allow(@subscription).to receive(:has_fixed_length?).and_return(false)

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)

          expect(result[:subscription]).to include(price: 300, pre_discount_price: 300)
        end

        it "keeps the chosen PWYW price when a fixed once-per-cart discount reaches exactly zero",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/membership_for_PWYW_tier/returns_the_correct_current_subscription_price_and_tier_displayed_price" } do
          offer_code = create(:offer_code, user: @product.user, products: [@product], amount_cents: @pwyw_price_cents, once_per_cart: true)
          @purchase.update!(offer_code:, displayed_price_cents: 0)
          @purchase.create_purchase_offer_code_discount!(
            offer_code:,
            offer_code_amount: offer_code.amount_cents,
            offer_code_is_percent: false,
            once_per_cart: true,
            pre_discount_minimum_price_cents: @original_price_cents,
            pre_discount_displayed_price_cents: @pwyw_price_cents
          )

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          expect(result[:subscription]).to include(price: 0, pre_discount_price: @pwyw_price_cents)
        end

        it "falls back to the snapshotted floor when a fixed once-per-cart discount was clamped",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/membership_for_PWYW_tier/returns_the_correct_current_subscription_price_and_tier_displayed_price" } do
          offer_code = create(:offer_code, user: @product.user, products: [@product], amount_cents: @pwyw_price_cents + 100, once_per_cart: true)
          @purchase.update!(offer_code:, displayed_price_cents: 0)
          @purchase.create_purchase_offer_code_discount!(
            offer_code:,
            offer_code_amount: offer_code.amount_cents,
            offer_code_is_percent: false,
            once_per_cart: true,
            pre_discount_minimum_price_cents: @original_price_cents
          )

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          expect(result[:subscription]).to include(price: 0, pre_discount_price: @original_price_cents)
        end

        it "returns the tier price when the tier price is lower than the current plan price" do
          new_price = @pwyw_price_cents - 100
          @tier_price.update!(price_cents: new_price)
          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)
          displayed_tier_price = result[:product][:options][0][:recurrence_price_values]["monthly"][:price_cents]

          expect(displayed_tier_price).to eq new_price
        end

        it "returns the tier price when tier price is greater than the current plan price" do
          new_price = @pwyw_price_cents + 100
          @tier_price.update!(price_cents: new_price)
          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)
          displayed_tier_price = result[:product][:options][0][:recurrence_price_values]["monthly"][:price_cents]

          expect(displayed_tier_price).to eq new_price
        end
      end

      context "when the original purchase's country is nil" do
        before do
          @subscription.original_purchase.update!(country: nil, ip_country: "Brazil")
        end

        it "uses the IP country" do
          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)
          expect(result[:contact_info][:country]).to eq "BR"
        end
      end

      context "when the original purchase's country is blank" do
        it "uses the IP country" do
          @subscription.original_purchase.update!(country: "", ip_country: "Brazil")

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)
          expect(result[:contact_info][:country]).to eq "BR"
        end

        # Preselecting the visitor's country would charge VAT on manage-page updates for members
        # who were never charged it (see tiered_membership_vat_spec).
        it "does not use the visitor's country" do
          @subscription.original_purchase.update!(country: nil, ip_country: nil)

          result = described_class.new(logged_in_user: nil, ip: "104.193.168.19").subscription_manager_props(subscription: @subscription)
          expect(result[:contact_info][:country]).to eq ""
        end
      end

      context "when the subscription is deactivated" do
        before do
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, cancelled_by_buyer: true)
        end

        it "displays the current price for the tier" do
          new_price = @original_price_cents + 500
          @tier_price.update!(price_cents: new_price)

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription)

          displayed_tier_price = result[:product][:options][0][:recurrence_price_values]["monthly"][:price_cents]
          expect(displayed_tier_price).to eq new_price
        end
      end

      context "when the subscription is overdue for charge" do
        it "displays the current tier price so a seat change matches update_current_plan!" do
          @subscription.update!(cancelled_at: nil, failed_at: nil, deactivated_at: nil)
          @purchase.update!(succeeded_at: 1.year.ago)
          new_price = @original_price_cents + 500
          @tier_price.update!(price_cents: new_price)

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          expect(result[:subscription][:is_overdue_for_charge]).to eq(true)
          expect(result[:subscription][:alive]).to eq(true)
          expect(result[:subscription][:price]).to eq(@original_price_cents)
          displayed_tier_price = result[:product][:options][0][:recurrence_price_values]["monthly"][:price_cents]
          expect(displayed_tier_price).to eq(new_price)
        end

        it "keeps the honored recurrence price when the seller has retired that recurrence",
           vcr: { cassette_name: "CheckoutPresenter/_subscription_manager_props/tiered_membership_product/returns_subscription_data_object_for_the_subscription_manage_page" } do
          @subscription.update!(cancelled_at: nil, failed_at: nil, deactivated_at: nil)
          @purchase.update!(succeeded_at: 1.year.ago)
          @product.prices.alive.is_buy.find_by!(recurrence: @subscription.recurrence).mark_deleted!

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: @subscription.reload)

          expect(result[:subscription][:is_overdue_for_charge]).to eq(true)
          expect(result[:subscription][:current_recurrence_available]).to eq(false)
          displayed_tier_price = result[:product][:options][0][:recurrence_price_values]["monthly"][:price_cents]
          expect(displayed_tier_price).to eq(@original_price_cents)
        end
      end
    end

    it "returns an auto-renewal discount after the original discount duration is exhausted" do
      presenter = described_class.new(logged_in_user: nil, ip: "127.0.0.1")
      buyer = create(:user)
      offer_code = instance_double(
        OfferCode,
        discount: {
          type: "percent",
          percents: 0,
          product_ids: nil,
          expires_at: nil,
          minimum_quantity: nil,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        }
      )
      auto = double(offer_code:, offer_code_is_percent: true, offer_code_amount: 25)
      subscription = instance_double(Subscription, auto_renewal_offer_code: auto, discount_applies_to_next_charge?: false)

      result = presenter.send(:subscription_discount_for_next_charge, subscription, buyer:)

      expect(result).to eq(
        type: "percent",
        percents: 25,
        product_ids: nil,
        expires_at: nil,
        minimum_quantity: nil,
        duration_in_billing_cycles: nil,
        minimum_amount_cents: nil,
      )
    end

    it "adds the persisted code's option scope to the discount for the next charge" do
      product = create(:product, price_cents: 2_000)
      category = create(:variant_category, link: product)
      tier = create(:variant, variant_category: category, name: "Basic")
      persisted_code = create(:offer_code, user: product.user, products: [product], amount_cents: 100, variants: [tier])
      # The cached discount is priced off a stub with no scope of its own, which is what the Manage
      # page reads, so the scope has to come from the persisted code.
      pricing_stub = OfferCode.new(amount_cents: 100, code: persisted_code.code, name: persisted_code.name, flags: persisted_code.flags)
      cached_discount = instance_double(PurchaseOfferCodeDiscount, offer_code: persisted_code)
      subscription = instance_double(
        Subscription,
        auto_renewal_offer_code: nil,
        discount_applies_to_next_charge?: true,
        original_offer_code: pricing_stub,
        original_purchase: instance_double(Purchase, purchase_offer_code_discount: cached_discount),
        link: product
      )
      presenter = described_class.new(logged_in_user: nil, ip: "127.0.0.1")

      result = presenter.send(:subscription_discount_for_next_charge, subscription, buyer: create(:user))

      expect(result[:option_ids_by_product]).to eq(ObfuscateIds.encrypt(product.id) => [tier.external_id])
    end

    context "non-tiered membership product" do
      context "subscription missing variants" do
        it "returns a nil option_id" do
          subscription = create(:subscription, link: create(:subscription_product))
          create(:purchase, subscription:, is_original_subscription_purchase: true)

          result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription:)

          expect(result[:subscription][:option_id]).to eq nil
        end
      end
    end

    context "gifted membership product" do
      let(:subscription) { create(:subscription, link: create(:subscription_product), user: nil) }
      let(:gift) { create(:gift, giftee_email: "giftee@example.com") }
      let!(:original_purchase) { create(:membership_purchase, link: subscription.link, gift_given: gift, is_gift_sender_purchase: true, email: "gifter@example.com", subscription:) }

      it "returns gift information" do
        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription:)

        expect(result[:subscription][:is_gift]).to eq true
        expect(result[:subscription][:end_time_of_subscription]).to eq subscription.end_time_of_subscription.iso8601
        expect(result[:subscription][:successful_purchases_count]).to eq 1
      end

      it "never shows the gift sender's PayPal account to the recipient" do
        original_purchase.update!(credit_card: create(:credit_card, chargeable: build(:native_paypal_chargeable)))
        create(:merchant_account_paypal, user: subscription.link.user)

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: subscription.reload)

        expect(result).to include(used_card: nil, used_paypal: nil)
      end

      it "shows the recipient's own PayPal account" do
        recipient_paypal_card = create(:credit_card, chargeable: build(:native_paypal_chargeable))
        subscription.update!(user: create(:user, credit_card: recipient_paypal_card))
        create(:merchant_account_paypal, user: subscription.link.user)

        result = described_class.new(logged_in_user: nil, ip: "127.0.0.1").subscription_manager_props(subscription: subscription.reload)

        expect(result).to include(used_card: nil, used_paypal: { visual: recipient_paypal_card.visual, usable: true })
      end
    end
  end

  describe ".saved_card" do
    it "returns nil when no card is given" do
      expect(CheckoutPresenter.saved_card(nil)).to eq nil
    end

    it "returns nil when a paypal card is given" do
      expect(CheckoutPresenter.saved_card(CreditCard.new(card_type: "paypal", visual: "buyer@example.com"))).to eq nil
    end

    it "returns a serialized card when a credit card is given" do
      card = CreditCard.new(card_type: "visa", visual: "**** **** **** 4242", expiry_month: "9", expiry_year: "2028")
      expect(CheckoutPresenter.saved_card(card)).to eq ({ type: "visa", number: "**** **** **** 4242", expiration_date: "09/28", requires_mandate: false })
    end
  end
end
