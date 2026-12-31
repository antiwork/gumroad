# frozen_string_literal: true

require "spec_helper"

describe CartPresenter do
  describe "#cart_props" do
    let(:user) { create(:user) }
    let(:ip) { "127.0.0.1" }
    let(:browser_guid) { SecureRandom.uuid }
    let(:presenter) do
      described_class.new(logged_in_user: user, ip:, browser_guid:)
    end

    context "when a membership in the cart offers a length choice" do
      let(:user) { create(:user) }

      it "keeps what the buyer picked, and leaves it out while the choice is not offered" do
        membership = create(:membership_product, duration_in_months: 6, membership_length_choice_enabled: true, membership_renews_by_default: true)
        cart_product = create(:cart_product, cart: create(:cart, user:), product: membership, option: membership.tiers.first, recurrence: "monthly", renews_after_duration: false)
        line = -> { described_class.new(logged_in_user: user, ip:, browser_guid:).cart_props[:items].sole }

        expect(line.call).not_to have_key(:renews_after_duration)

        Feature.activate_user(:membership_length_choice, membership.user)
        expect(line.call).to include(renews_after_duration: false)

        cart_product.update!(renews_after_duration: true)
        expect(line.call).to include(renews_after_duration: true)
      end
    end

    context "when the user is not logged in" do
      let(:user) { nil }

      it "returns props for the alive guest cart matching the `browser_guid`" do
        create(:cart, :guest, browser_guid:, email: "john@example.com")
        create(:cart, user: create(:user), browser_guid:, email: "jane@example.com")

        expect(presenter.cart_props).to match(
          email: "john@example.com",
          returnUrl: "",
          rejectPppDiscount: false,
          discountCodes: [],
          items: [],
        )
      end

      it "returns nil if no matching guest cart is found" do
        expect(presenter.cart_props).to be_nil
      end
    end

    context "when the user has no cart" do
      it "returns nil" do
        expect(presenter.cart_props).to be_nil
      end
    end

    context "when the user has a cart with items" do
      let(:cart) { create(:cart, user:, email: "john@example.com") }
      let(:simple_product) { create(:product) }
      let(:recurring_product) { create(:membership_product_with_preset_tiered_pricing) }
      let(:call_product) { create(:call_product, price_cents: 1000, installment_plan: create(:product_installment_plan)) }
      let(:call_start_time) { 1.hour.from_now.round }

      before do
        create(:cart_product, cart:, product: simple_product, referrer: "google.com", call_start_time:, url_parameters: { "utm_source" => "google" })
        create(:cart_product, cart:, product: recurring_product, option: recurring_product.variants.first, recurrence: BasePrice::Recurrence::MONTHLY)
        create(:cart_product, cart:, product: call_product, option: call_product.variants.first, call_start_time:, pay_in_installments: true)
      end

      it "returns the correct props" do
        expect(presenter.cart_props).to match(
          {
            email: "john@example.com",
            returnUrl: "",
            rejectPppDiscount: false,
            discountCodes: [],
            items: [
              {
                product: a_hash_including(permalink: call_product.unique_permalink),
                price: 1000,
                option_id: call_product.variants.first.external_id,
                rent: false,
                recurrence: nil,
                quantity: 1,
                affiliate_id: nil,
                recommended_by: nil,
                recommender_model_name: nil,
                accepted_offer: nil,
                url_parameters: {},
                referrer: "direct",
                call_start_time: call_start_time,
                pay_in_installments: true,
                force_new_subscription: false,
              },
              {
                product: a_hash_including(permalink: recurring_product.unique_permalink),
                price: 300,
                option_id: recurring_product.variants.first.external_id,
                rent: false,
                recurrence: BasePrice::Recurrence::MONTHLY,
                quantity: 1,
                affiliate_id: nil,
                recommended_by: nil,
                recommender_model_name: nil,
                accepted_offer: nil,
                url_parameters: {},
                referrer: "direct",
                call_start_time: nil,
                pay_in_installments: false,
                force_new_subscription: false,
              },
              {
                product: a_hash_including(permalink: simple_product.unique_permalink),
                price: 100,
                option_id: nil,
                rent: false,
                recurrence: nil,
                quantity: 1,
                affiliate_id: nil,
                recommended_by: nil,
                recommender_model_name: nil,
                accepted_offer: nil,
                url_parameters: { "utm_source" => "google" },
                referrer: "google.com",
                call_start_time: nil,
                pay_in_installments: false,
                force_new_subscription: false,
              },
            ],
          }
        )
      end
    end

    context "when the cart contains archived products" do
      let(:cart) { create(:cart, user:) }
      let(:archived_product) { create(:product, archived: true) }
      let(:active_product) { create(:product) }

      before do
        create(:cart_product, cart:, product: archived_product)
        create(:cart_product, cart:, product: active_product)
      end

      it "excludes archived products from cart items" do
        props = presenter.cart_props
        permalinks = props[:items].map { |item| item[:product][:permalink] }

        expect(permalinks).to include(active_product.unique_permalink)
        expect(permalinks).not_to include(archived_product.unique_permalink)
      end

      context "when all cart products are archived" do
        before do
          active_product.update!(archived: true)
        end

        it "returns an empty items list" do
          props = presenter.cart_props
          expect(props[:items]).to be_empty
        end
      end
    end

    # visible_cart_products backs both the cart items and the checkout seller theme, so a row it
    # stops excluding would theme the page for a seller whose product is not on screen.
    context "when the cart contains a product that is only sold with another product" do
      let(:seller) { create(:user) }
      let(:main_product) { create(:product, user: seller) }
      let(:add_on) { create(:product, user: seller, add_on_only: true) }
      let!(:cart_product) { create(:cart_product, cart: create(:cart, user:), product: add_on) }

      before do
        Feature.activate_user(:add_on_only_products, seller)
        create(:upsell, seller:, product: add_on, cross_sell: true, selected_products: [main_product])
      end

      it "tells checkout which products sell it, unless its line came from an offer that sells it alone" do
        line = -> { described_class.new(logged_in_user: user, ip:, browser_guid:).cart_props[:items].sole }

        expect(line.call[:product][:sold_with]).to eq(any: false, permalinks: [main_product.unique_permalink])

        cart_product.update!(accepted_offer: create(:upsell, seller:, product: add_on, cross_sell: true, is_content_upsell: true), accepted_offer_details: { original_product_id: nil, original_variant_id: nil })
        expect(line.call[:product]).not_to have_key(:sold_with)
      end

      it "leaves them out for a guest who bought one of them in this browser" do
        create(:cart_product, cart: create(:cart, :guest, browser_guid:), product: add_on)
        line = -> { described_class.new(logged_in_user: nil, ip:, browser_guid:).cart_props[:items].sole }

        expect(line.call[:product]).to have_key(:sold_with)

        create(:free_purchase, link: main_product, browser_guid:)
        expect(line.call[:product]).not_to have_key(:sold_with)
      end
    end

    context "when the cart contains deleted cart products" do
      let(:cart) { create(:cart, user:) }
      let(:removed_product) { create(:product) }
      let(:active_product) { create(:product) }

      before do
        create(:cart_product, cart:, product: removed_product, deleted_at: 1.minute.ago)
        create(:cart_product, cart:, product: active_product)
      end

      it "excludes deleted cart products from cart items" do
        props = presenter.cart_props
        permalinks = props[:items].map { |item| item[:product][:permalink] }

        expect(permalinks).to include(active_product.unique_permalink)
        expect(permalinks).not_to include(removed_product.unique_permalink)
      end
    end

    context "when the seller's automatic code is a legacy new-customers-only code" do
      let(:user) { nil }
      let(:seller) { create(:user) }
      let(:product) { create(:product, user: seller, price_cents: 3000) }
      # Carts store only the code and fromUrl, so this is the row a cart saved while the code was automatic holds.
      let(:cart) { create(:cart, user: nil, browser_guid:, discount_codes: [{ code: "WELCOME", fromUrl: true }]) }

      before do
        create(:universal_offer_code, user: seller, code: "WELCOME", amount_cents: nil, amount_percentage: 100, currency_type: nil, auto_apply: true)
          .update_columns(new_customers_only: true)
        Current.auto_apply_offer_codes = nil
        create(:cart_product, cart:, product:)
      end

      it "returns a saved code as one the buyer can remove" do
        expect(presenter.cart_props[:discountCodes].map { _1.slice(:code, :fromUrl, :automatic) }).to eq([{ code: "WELCOME", fromUrl: true }])
      end

      it "returns it as removable from a saved cart that also stored it as automatic" do
        cart.update_column(:discount_codes, [{ code: "WELCOME", fromUrl: true, automatic: true }])

        expect(presenter.cart_props[:discountCodes].map { _1.slice(:code, :fromUrl, :automatic) }).to eq([{ code: "WELCOME", fromUrl: true }])
      end

      it "doesn't add it to a cart that never had it" do
        cart.update!(discount_codes: [])

        expect(presenter.cart_props[:discountCodes]).to be_empty
      end
    end

    context "when the buyer can redeem a product's defaults" do
      let(:seller) { create(:user) }
      let(:product) { create(:product, user: seller, price_cents: 1000) }
      let(:owned_product) { create(:product, user: seller, price_cents: 2000) }
      let(:cart) { create(:cart, user:, discount_codes: [{ code: "URL10", fromUrl: true }, { code: "shop30", fromUrl: false }]) }

      before do
        seller.offer_codes.create!(code: "URL10", amount_percentage: 10, products: [product])
        seller.offer_codes.create!(code: "SHOP30", amount_percentage: 30, universal: true, products: [], auto_apply: true)
        renewal = seller.offer_codes.create!(code: "RENEW20", amount_percentage: 20, products: [product],
                                             existing_customers_only: true, ownership_products: [owned_product])
        product.update!(default_offer_code: renewal)
        create(:purchase, purchaser: user, link: owned_product, seller:, price_cents: 0)
        create(:cart_product, cart:, product:)
      end

      it "quotes the defaults after the cart's own codes, the existing-customer default last" do
        codes = presenter.cart_props[:discountCodes]

        expect(codes.map { _1[:code] }).to eq(%w[URL10 shop30 RENEW20])
        expect(codes.map { _1[:fromUrl] }).to eq([true, false, true])
        expect(codes.map { _1[:automatic] }).to eq([nil, nil, true])
        expect(codes.map { _1[:products].keys }).to all(eq([product.unique_permalink]))
      end

      it "lists every sale before every existing-customer default, whichever product comes first" do
        other_product = create(:product, user: seller, price_cents: 1000)
        renewal = product.default_offer_code
        renewal.update!(products: [product, other_product])
        other_product.update!(default_offer_code: renewal)
        seller.offer_codes.find_by!(code: "SHOP30").excluded_products << other_product
        cart.update!(discount_codes: [])
        cart.cart_products.sole.destroy!
        create(:cart_product, cart:, product: other_product)
        create(:cart_product, cart:, product:)

        expect(presenter.cart_props[:discountCodes].map { _1[:code] }).to eq(%w[SHOP30 RENEW20])
      end

      it "keeps a removable entry for a code the buyer typed that no line uses" do
        cart.update!(discount_codes: [{ code: "shop30", fromUrl: false }])
        seller.offer_codes.find_by!(code: "SHOP30").update!(minimum_quantity: 2)

        expect(presenter.cart_props[:discountCodes].map { _1.slice(:code, :automatic) }).to eq([{ code: "shop30" }, { code: "RENEW20", automatic: true }])
      end

      it "leaves out the existing-customer default for a buyer who cannot redeem it" do
        Purchase.where(link: owned_product).destroy_all

        expect(presenter.cart_props[:discountCodes].map { _1[:code] }).to eq(%w[URL10 shop30])
      end
    end

    context "when two sellers use one code name for a sale and an existing-customer default" do
      let(:cart) { create(:cart, user:) }
      let(:sale_seller) { create(:user) }
      let(:loyalty_seller) { create(:user) }
      let(:sale_product) { create(:product, user: sale_seller, price_cents: 1000) }
      let(:loyalty_product) { create(:product, user: loyalty_seller, price_cents: 1000) }

      before do
        sale_seller.offer_codes.create!(code: "SHARED20", amount_percentage: 20, universal: true, products: [], auto_apply: true)
        owned = create(:product, user: loyalty_seller, price_cents: 2000)
        shared = loyalty_seller.offer_codes.create!(code: "SHARED20", amount_percentage: 20, products: [loyalty_product],
                                                    existing_customers_only: true, ownership_products: [owned])
        loyalty_product.update!(default_offer_code: shared)
        loyalty_seller.offer_codes.create!(code: "SALE20", amount_percentage: 20, universal: true, products: [], auto_apply: true)
        create(:purchase, purchaser: user, link: owned, seller: loyalty_seller, price_cents: 0)
        create(:cart_product, cart:, product: sale_product)
        create(:cart_product, cart:, product: loyalty_product)
      end

      it "lists the shared name after the sales, so the existing-customer default keeps its tie" do
        expect(presenter.cart_props[:discountCodes].map { _1[:code] }).to eq(%w[SALE20 SHARED20])
      end
    end

    context "with many cart items" do
      let(:cart) { create(:cart, user:) }
      let(:seller) { create(:user) }

      def count_queries(&block)
        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          next if payload[:cached]
          next if payload[:name]&.match?(/SCHEMA|TRANSACTION/)
          queries << payload[:sql] if payload[:sql].present?
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
        queries
      end

      def add_cart_product!
        product = create(:product, user: seller)
        create(:cart_product, cart:, product:)
      end

      it "checks all saved affiliate offers in one query for product assignments" do
        Feature.activate_user(:affiliate_cross_sells, seller)
        source = create(:product, user: seller)
        offers = 3.times.map do
          owner = create(:user)
          product = create(:product, user: owner)
          create(:direct_affiliate, seller: owner, affiliate_user: seller, products: [product])
          offer = create(:upsell, seller:, product:, cross_sell: true, replace_selected_products: true, selected_products: [source])
          create(:cart_product, cart:, product:, accepted_offer: offer, accepted_offer_details: { original_product_id: source.external_id })
          offer
        end

        queries = count_queries do
          expect(presenter.cart_props[:items].map { _1.dig(:accepted_offer, :id) }).to match_array(offers.map(&:external_id))
        end
        expect(queries.grep(/JOIN `affiliates_links`/).size).to eq(1)
      end

      it "keeps per-product query growth bounded" do
        3.times { add_cart_product! }
        baseline = count_queries { described_class.new(logged_in_user: user, ip:, browser_guid:).cart_props }.size

        7.times { add_cart_product! }
        grown = count_queries { described_class.new(logged_in_user: user, ip:, browser_guid:).cart_props }.size

        expect((grown - baseline) / 7.0).to be < 15
      end
    end

    context "with discount codes and offers" do
      context "when the saved cart has different options of the same product" do
        let(:seller) { create(:user) }
        let(:product) { create(:product_with_digital_versions, user: seller, price_cents: 1000, quantity_enabled: true) }
        let(:basic_option) { product.alive_variants.first }
        let(:team_option) { product.alive_variants.second }
        let(:discount_codes) { [{ "code" => "SAVEMONEY", "fromUrl" => false }] }
        let(:cart) { create(:cart, user:, discount_codes:) }
        let!(:offer_code) do
          create(:percentage_offer_code, code: "SAVEMONEY", user: seller, products: [product], amount_percentage: 20, minimum_quantity: 3)
        end
        let!(:team_cart_product) { create(:cart_product, cart:, product:, option: team_option, quantity: 2, price: 2000) }
        let!(:basic_cart_product) { create(:cart_product, cart:, product:, option: basic_option, quantity: 1, price: 1000) }

        before do
          team_option.update!(price_difference_cents: 1000)
        end

        def live_discount_products(code)
          products = cart.visible_cart_products.each_with_index.to_h do |cart_product, index|
            [index, {
              permalink: cart_product.product.unique_permalink,
              quantity: cart_product.quantity,
              variant_external_id: cart_product.option&.external_id || "",
            }]
          end
          OfferCodeDiscountComputingService.new(code, products, buyer: user).process[:products_data].transform_values { _1[:discount] }
        end

        it "preserves a qualifying percentage discount and both saved option lines" do
          props = presenter.cart_props

          expect(props[:discountCodes]).to eq([
                                                { code: "SAVEMONEY", fromUrl: false, products: live_discount_products(offer_code.code) }
                                              ])
          expect(props[:discountCodes].sole[:products]).to include(
            product.unique_permalink => a_hash_including(type: "percent", percents: 20, minimum_quantity: 3)
          )
          expect(props[:items]).to match([
                                           a_hash_including(option_id: basic_option.external_id, quantity: 1, price: 1000),
                                           a_hash_including(option_id: team_option.external_id, quantity: 2, price: 2000),
                                         ])
          expect(cart.reload.discount_codes).to eq(discount_codes)
        end

        it "does not offer a percentage code whose remaining uses cannot cover the combined quantity" do
          offer_code.update!(minimum_quantity: nil, max_purchase_count: 2)

          expect(live_discount_products(offer_code.code)).to eq({})
          expect(presenter.cart_props[:discountCodes].sole[:products]).to eq({})
        end

        it "keeps different products and persisted codes independent" do
          other_product = create(:product, price_cents: 2000)
          other_code = create(:offer_code, products: [other_product], code: "OTHER", amount_cents: 250)
          create(:cart_product, cart:, product: other_product, quantity: 7)
          cart.update!(discount_codes: discount_codes + [{ "code" => other_code.code, "fromUrl" => true }])

          expect(presenter.cart_props[:discountCodes]).to match([
                                                                  { code: "SAVEMONEY", fromUrl: false, products: { product.unique_permalink => a_hash_including(type: "percent", percents: 20) } },
                                                                  { code: "OTHER", fromUrl: true, products: { other_product.unique_permalink => a_hash_including(type: "fixed", cents: 250) } },
                                                                ])

          offer_code.update!(minimum_quantity: 4)
          expect(presenter.cart_props[:discountCodes].first[:products]).to eq({})
        end

        it "does not count removed option lines toward the minimum quantity" do
          basic_cart_product.mark_deleted!

          props = presenter.cart_props
          expect(props[:discountCodes].sole[:products]).to eq({})
          expect(props[:items]).to match([a_hash_including(option_id: team_option.external_id, quantity: 2)])
        end

        it "does not offer discounts for an archived product" do
          product.update!(archived: true)

          props = presenter.cart_props
          expect(props[:discountCodes].sole[:products]).to eq({})
          expect(props[:items]).to eq([])
        end

        context "with an option-scoped discount" do
          before do
            offer_code.update!(minimum_quantity: 2, variants: [basic_option])
          end

          it "does not use quantities from options outside the discount's scope" do
            expect(live_discount_products(offer_code.code)).to eq({})
            expect(presenter.cart_props[:discountCodes].sole[:products]).to eq({})
          end

          it "preserves the discount when the eligible option alone meets the minimum" do
            basic_cart_product.update!(quantity: 2)

            products = presenter.cart_props[:discountCodes].sole[:products]
            expect(products).to eq(live_discount_products(offer_code.code))
            expect(products).to include(
              product.unique_permalink => a_hash_including(
                type: "percent", percents: 20, option_ids_by_product: { product.external_id => [basic_option.external_id] }
              )
            )
          end
        end

        context "with a fixed-amount discount" do
          before do
            offer_code.update!(amount_percentage: nil, amount_cents: 500)
          end

          it "preserves the fixed discount across the combined quantity" do
            products = presenter.cart_props[:discountCodes].sole[:products]
            expect(products).to eq(live_discount_products(offer_code.code))
            expect(products).to include(product.unique_permalink => a_hash_including(type: "fixed", cents: 500, minimum_quantity: 3))
          end

          it "preserves a once-per-cart discount without spending a use per unit" do
            offer_code.update!(once_per_cart: true, max_purchase_count: 1)

            products = presenter.cart_props[:discountCodes].sole[:products]
            expect(products).to eq(live_discount_products(offer_code.code))
            expect(products).to include(
              product.unique_permalink => a_hash_including(type: "fixed", cents: 500, once_per_cart: true, once_per_cart_amount_cents: 500)
            )
          end
        end
      end

      context "when the stored code has leading whitespace" do
        let(:discount_codes) { [{ "code" => " SAVEMONEY", "fromUrl" => false }] }
        let(:cart) { create(:cart, user:, discount_codes:) }
        let(:product) { create(:product) }
        let!(:offer_code) { create(:offer_code, code: "SAVEMONEY", amount_cents: 100, user: product.user, products: [product]) }

        before do
          create(:cart_product, cart:, product:)
        end

        it "still resolves the discount for the cart's products" do
          expect(presenter.cart_props[:discountCodes]).to match(
            [
              {
                code: " SAVEMONEY",
                fromUrl: false,
                products: { product.unique_permalink => a_hash_including(type: "fixed", cents: 100) },
              }
            ]
          )
        end
      end

      context "when the user has accepeted an upsell" do
        let(:discount_codes) do
          [
            { "code" => "SAVEMONEY", "fromUrl" => false },
            { "code" => "INVALIDCODE", "fromUrl" => true }
          ]
        end
        let(:cart) { create(:cart, user:, discount_codes:) }
        let(:product) { create(:product) }
        let(:offer_code) { create(:offer_code, code: "SAVEMONEY", amount_cents: 100, user: product.user, products: [product]) }
        let(:upsell) { create(:upsell, seller: product.user, offer_code:, product:) }

        before do
          create(:cart_product, cart:, product:, accepted_offer: upsell, accepted_offer_details: { original_product_id: upsell.product.external_id, original_variant_id: nil })
        end

        it "returns the correct props" do
          expect(presenter.cart_props).to match(
            {
              email: nil,
              returnUrl: "",
              rejectPppDiscount: false,
              discountCodes: [
                {
                  code: "SAVEMONEY",
                  fromUrl: false,
                  products: {
                    product.unique_permalink => {
                      type: "fixed",
                      cents: 100,
                      product_ids: [product.external_id],
                      expires_at: nil,
                      minimum_quantity: nil,
                      duration_in_billing_cycles: nil,
                      minimum_amount_cents: nil,
                    }
                  },
                },
                {
                  code: "INVALIDCODE",
                  fromUrl: true,
                  products: {},
                }
              ],
              items: [
                {
                  product: a_hash_including(permalink: product.unique_permalink),
                  price: 100,
                  option_id: nil,
                  rent: false,
                  recurrence: nil,
                  quantity: 1,
                  affiliate_id: nil,
                  recommended_by: nil,
                  recommender_model_name: nil,
                  url_parameters: {},
                  referrer: "direct",
                  call_start_time: nil,
                  pay_in_installments: false,
                  force_new_subscription: false,
                  accepted_offer: {
                    id: upsell.external_id,
                    original_product_id: upsell.product.external_id,
                    original_variant_id: nil,
                    discount: {
                      type: "fixed",
                      cents: 100,
                      product_ids: [product.external_id],
                      expires_at: nil,
                      minimum_quantity: nil,
                      duration_in_billing_cycles: nil,
                      minimum_amount_cents: nil,
                    },
                  },
                },
              ],
            }
          )
        end
      end

      context "when the user has accepted a cross-sell" do
        let(:user) { nil }
        let(:cart) { create(:cart, :guest, browser_guid:) }
        let(:seller) { create(:user) }
        let(:product) { create(:product, user: seller) }
        let(:offered_product) { create(:product, user: seller) }
        let(:cross_sell) { create(:upsell, seller:, product: offered_product, selected_products: [product], offer_code: create(:offer_code, user: seller, products: [offered_product]), cross_sell: true) }

        before do
          create(:cart_product, cart:, product:)
          create(:cart_product, cart:, product: offered_product, accepted_offer: cross_sell, accepted_offer_details: { original_product_id: product.external_id, original_variant_id: nil })
        end

        it "returns the correct props" do
          expect(presenter.cart_props).to match(a_hash_including(
            discountCodes: [],
            items: [
              a_hash_including(
                product: a_hash_including(permalink: offered_product.unique_permalink),
                accepted_offer: a_hash_including(
                  id: cross_sell.external_id,
                  original_product_id: product.external_id,
                  original_variant_id: nil,
                  discount: a_hash_including(
                    type: "fixed",
                    cents: 100,
                    product_ids: [offered_product.external_id],
                  ),
                ),
              ),
              a_hash_including(
                product: a_hash_including(permalink: product.unique_permalink),
              ),
            ]
          ))
        end

        context "when the accepted cross-sell is an affiliated product with a limited code" do
          let(:owner) { create(:user) }
          let(:offered_product) { create(:product, user: owner) }
          let(:offer_code) { create(:offer_code, user: owner, products: [offered_product], max_purchase_count: 1) }
          let(:cross_sell) do
            Feature.activate_user(:affiliate_cross_sells, seller)
            create(:direct_affiliate, seller: owner, affiliate_user: seller, products: [offered_product])
            create(:upsell, seller:, product: offered_product, selected_products: [product], offer_code:, cross_sell: true)
          end
          let(:accepted_offer) { presenter.cart_props[:items].find { _1[:product][:permalink] == offered_product.unique_permalink }[:accepted_offer] }

          it "drops the saved offer when the owner removes the affiliate" do
            owner.direct_affiliates.sole.mark_deleted!

            expect(accepted_offer).to be_nil
          end

          it "drops the saved offer when the seller pauses it" do
            cross_sell.update!(paused: true)

            expect(accepted_offer).to be_nil
          end

          it "drops the saved offer when the seller switches the offered product" do
            cross_sell.update!(product: create(:product, user: seller), offer_code: nil)

            expect(accepted_offer).to be_nil
          end

          it "shows the discount while the code covers the quantity in the cart" do
            expect(accepted_offer[:discount]).to include(type: "fixed", cents: 100)
          end

          it "omits the discount when the quantity exceeds the code's remaining uses" do
            cart.cart_products.find_by!(product: offered_product).update!(quantity: 2)

            expect(accepted_offer).to include(id: cross_sell.external_id)
            expect(accepted_offer[:discount]).to be_nil
          end
        end

        context "when the accepted cross-sell has an existing-customer discount" do
          let(:existing_customer_offer_code) do
            create(:offer_code, :for_existing_customers, user: seller, products: [offered_product], amount_cents: nil, amount_percentage: 1, currency_type: nil)
          end
          let(:cross_sell) { create(:upsell, seller:, product: offered_product, selected_products: [product], offer_code: existing_customer_offer_code, cross_sell: true) }

          it "does not expose the discount to anonymous users" do
            expect(presenter.cart_props).to match(a_hash_including(
              items: include(
                a_hash_including(
                  product: a_hash_including(permalink: offered_product.unique_permalink),
                  accepted_offer: a_hash_including(discount: nil),
                )
              ),
            ))
          end
        end
      end
    end
  end
end
