# frozen_string_literal: false

require "spec_helper"
require "shared_examples/authorize_called"

include CurrencyHelper

describe OrdersController, :vcr do
  before do
    cookies[:_gumroad_guid] = SecureRandom.uuid
    MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) do |ma|
      ma.charge_processor_alive_at = Time.current
    end
  end

  describe "permitted order params" do
    # The reCAPTCHA check reads its fields from the request, only #prepare uses the amount token, and
    # only #create reads `embed`. `cc_zipcode_required` was already dropped before this spec.
    let(:known_unpermitted_fields) { %w[g-recaptcha-response recaptcha_challenge_offer checkout_recaptcha_pass direct_listed_amount_token embed cc_zipcode_required] }

    it "keeps every field the checkout page sends" do
      page = Rails.root.join("app/javascript/data/purchase.ts").read[/^export const createPurchasesRequestData = .*?^};$/m]
      sent = page.scan(/^    "?([\w-]+)"?[:,]|\bdata\.(\w+) = /).flatten.compact.uniq
      sent_line_item = page.scan(/^      (\w+): /).flatten

      allow(controller.params).to receive(:permit) { |*filters| filters }
      *fields, nested = controller.send(:permitted_order_params)
      *line_item_fields, nested_line_item = nested[:line_items]

      expect(sent).to include("email", "line_items", "payment_element_mount_currency", "payment_method_list_token")
      expect(sent - known_unpermitted_fields - (fields + nested.keys).map(&:to_s)).to eq([])
      expect(sent_line_item).to include("permalink", "price_id")
      expect(sent_line_item - (line_item_fields + nested_line_item.keys).map(&:to_s)).to eq([])
    end
  end

  describe "POST create" do
    let(:seller_1) { create(:user) }
    let(:seller_2) { create(:user) }
    let(:price_1) { 5_00 }
    let(:price_2) { 10_00 }
    let(:price_3) { 10_00 }
    let(:price_4) { 10_00 }
    let(:price_5) { 10_00 }
    let(:product_1) { create(:product, user: seller_1, price_cents: price_1) }
    let(:product_2) { create(:product, user: seller_1, price_cents: price_2) }
    let(:product_3) { create(:product, user: seller_2, price_cents: price_3) }
    let(:product_4) { create(:product, user: seller_2, price_cents: price_4) }
    let(:product_5) { create(:product, user: seller_2, price_cents: price_5, discover_fee_per_thousand: 300) }

    let(:payment_params) { StripePaymentMethodHelper.success.to_stripejs_params }
    let(:sca_payment_params) { StripePaymentMethodHelper.success_with_sca.to_stripejs_params }
    let(:pp_native_payment_params) do
      {
        billing_agreement_id: "B-1S519614KK328642S"
      }
    end
    let(:common_purchase_params_without_payment) do
      {
        email: "buyer@gumroad.com",
        cc_zipcode_required: "false",
        cc_zipcode: "12345",
        purchase: {
          full_name: "Edgar Gumstein",
          street_address: "123 Gum Road",
          country: "US",
          state: "CA",
          city: "San Francisco",
          zip_code: "94117"
        }
      }
    end
    let(:common_purchase_params) do
      common_purchase_params_without_payment.merge(payment_params)
    end
    let(:common_purchase_params_with_sca) do
      common_purchase_params_without_payment.merge(sca_payment_params)
    end
    let(:common_purchase_params_with_native_pp) do
      common_purchase_params_without_payment.merge(pp_native_payment_params)
    end

    it "rejects carts above the product limit before creating an order" do
      stub_const("Cart::MAX_ALLOWED_CART_PRODUCTS", 1)
      expect(Order::CreateService).not_to receive(:new)

      post :create, params: {
        line_items: [
          { uid: "first", permalink: "first", perceived_price_cents: 0 },
          { uid: "second", permalink: "second", perceived_price_cents: 0 },
        ]
      }

      expect(response.parsed_body).to include(
        "success" => false,
        "error_message" => "You cannot add more than 1 products to the cart."
      )
    end

    it "rejects a line_items payload that is not an array" do
      expect(Order::CreateService).not_to receive(:new)

      expect do
        post :create, params: { line_items: "not-an-array" }.merge(common_purchase_params_without_payment)
      end.to raise_error(ActionController::BadRequest)
    end

    it "rejects a line_items payload whose entries are not objects" do
      expect(Order::CreateService).not_to receive(:new)

      expect do
        post :create, params: { line_items: ["unique-id-0"] }
      end.to raise_error(ActionController::BadRequest)
    end

    it "still answers a bot that sends a malformed line_items with the usual fake success" do
      @request.env["HTTP_USER_AGENT"] = "EventMachine HttpClient"

      post :create, params: { line_items: "not-an-array" }

      expect(response.parsed_body["success"]).to be(true)
    end

    it "treats a blank line_items as no cart instead of raising" do
      allow(controller).to receive(:skip_recaptcha?).and_return(true)

      post :create, params: { line_items: "" }.merge(common_purchase_params_without_payment)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to be(true)
    end

    it "empties the buyer's saved cart, but not for a checkout in a frame on the seller's site" do
      product_1.update!(price_range: "0+")
      cookies[:_gumroad_guid] = browser_guid = SecureRandom.uuid
      cart = create(:cart, :guest, browser_guid:)
      order_params = {
        line_items: [{ uid: "unique-id-0", permalink: product_1.unique_permalink, perceived_price_cents: 0, price_range: "0", quantity: 1 }]
      }.merge(common_purchase_params_without_payment)

      { true => :alive, false => :deleted }.each do |embed, state|
        post :create, params: order_params.merge(embed:, email: "#{state}@gumroad.com"), as: :json

        expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
        expect(cart.reload.public_send("#{state}?")).to be(true), "expected the saved cart to be #{state} with embed: #{embed}"
      end
    end

    context "single purchase" do
      let(:single_purchase_params) do
        {
          line_items: [{
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: price_1,
            quantity: 1
          }]
        }.merge(common_purchase_params)
      end

      it "creates an order, a charge, and a purchase" do
        expect do
          expect do
            expect do
              post :create, params: single_purchase_params

              expect(response.parsed_body["success"]).to be(true)
              expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
              expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
            end.to change(Purchase.successful, :count).by(1)
          end.to change(Charge, :count).by(1)
        end.to change(Order, :count).by(1)

        order = Order.last
        charge = Charge.last
        purchase = Purchase.last
        expect(order.charges).to eq([charge])
        expect(order.purchases).to eq([purchase])
        expect(charge.purchases).to eq([purchase])
        expect(purchase.is_part_of_combined_charge?).to be true
        expect(purchase.charge.amount_cents).to eq(purchase.total_transaction_cents)
        expect(purchase.charge.gumroad_amount_cents).to eq(purchase.fee_cents)
        expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(charge.id)
      end

      context "when a membership is listed in the buyer's own currency" do
        let(:membership) { create(:membership_product, user: seller_1, price_currency_type: Currency::EUR, price_cents: 20_00) }
        let(:other_membership) { create(:membership_product, user: seller_1, price_currency_type: Currency::EUR, price_cents: 30_00) }
        let(:one_time_product) { create(:product, user: seller_1, price_currency_type: Currency::EUR, price_cents: 10_00) }
        let(:stripe_charges) { [] }

        before do
          [Checkout::BuyerCurrencyEligibility::FEATURE_NAME, :buyer_local_currency,
           Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME,
           Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME,
           Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME].each { Feature.activate_user(_1, seller_1) }
          create(:zip_tax_rate, country: "DE", state: nil, zip_code: nil, combined_rate: 0.19, is_seller_responsible: false)
          allow(GeoIp).to receive(:lookup).and_return(
            GeoIp::Result.new(country_name: "Germany", country_code: "DE", region_name: "BE", city_name: "Berlin", postal_code: "10115", latitude: nil, longitude: nil)
          )

          card = { brand: "visa", last4: "4242", fingerprint: "fp_123", country: "DE", exp_month: 12, exp_year: 2040, checks: { address_postal_code_check: nil } }
          stripe = "https://api.stripe.com/v1"
          stub_request(:get, "#{stripe}/payment_methods/pm_123").to_return(body: { id: "pm_123", object: "payment_method", type: "card", customer: nil, billing_details: { address: {} }, card: }.to_json)
          stub_request(:post, "#{stripe}/customers").to_return(body: { id: "cus_123", object: "customer" }.to_json)
          # Stripe refuses a euro quote on an account that settles euros.
          stub_request(:post, "#{stripe}/fx_quotes").to_return(status: 400, body: { error: { type: "invalid_request_error", message: "Refused" } }.to_json)
          stub_request(:post, "#{stripe}/payment_intents").to_return do |request|
            stripe_charges << Rack::Utils.parse_nested_query(request.body).slice("amount", "currency", "off_session", "payment_method")
            { body: { id: "pi_#{stripe_charges.size}", object: "payment_intent", status: "succeeded", latest_charge: "ch_#{stripe_charges.size}" }.to_json }
          end
          stub_request(:get, %r{\A#{stripe}/charges/ch_\d}).to_return do |request|
            id = request.uri.path[/ch_\d+/]
            amount, currency = stripe_charges[id.delete("ch_").to_i - 1].values_at("amount", "currency")
            { body: { id:, object: "charge", status: "succeeded", amount: amount.to_i, currency:, refunded: false, application_fee: nil, destination: nil, payment_method: "pm_123", outcome: { risk_level: "normal" },
                      billing_details: { address: {} }, payment_method_details: { type: "card", card: },
                      balance_transaction: { id: "txn_1", object: "balance_transaction", amount: amount.to_i, net: amount.to_i, currency:, fee_details: [] } }.to_json }
          end
        end

        # Opens checkout with the products, then posts what that page would post.
        def check_out(prices, line_item_params = {})
          cart = create(:cart, :guest)
          prices.each { |product, price| create(:cart_product, cart:, product:, price:, recurrence: product.is_recurring_billing? ? "monthly" : nil) }
          page = Checkout::StripePaymentPresenter.new(cart:, add_products: [], clear_cart: false, saved_credit_card: nil, ip: request.remote_ip).props[:elements_options]
          line_items = prices.map.with_index do |(product, price), index|
            { uid: "unique-id-#{index}", permalink: product.unique_permalink, perceived_price_cents: price, quantity: 1,
              price_id: (product.prices.alive.first.external_id if product.is_recurring_billing?), **line_item_params }.compact
          end
          mount = { payment_element_mount_currency: page[:currency], payment_method_list_token: page[:payment_method_list_token] } if page[:direct_listed_membership]

          post :create, params: { line_items:, email: "buyer@example.com", tax_country_election: "DE", stripe_payment_method_id: "pm_123",
                                  payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT, **mount.to_h }
          page[:currency]
        end

        it "charges the total the checkout showed, at signup and again at renewal" do
          expect(check_out(membership => 20_00)).to eq(Currency::EUR)

          expect(response.parsed_body.dig("line_items", "unique-id-0", "success")).to be(true)
          expect(stripe_charges).to match([hash_including("amount" => "2380", "currency" => Currency::EUR)])

          subscription = Subscription.last
          travel_to(subscription.end_time_of_subscription + 1.hour) { RecurringChargeWorker.new.perform(subscription.id) }

          expect(subscription.purchases.successful.count).to eq(2)
          expect(stripe_charges.last).to include("amount" => "2380", "currency" => Currency::EUR, "off_session" => "true")
        end

        it "charges the currency the checkout showed when a member billed in dollars restarts there" do
          buyer = create(:user)
          sign_in buyer
          check_out(membership => 20_00)
          subscription = Subscription.last
          subscription.later_charge_presentments.destroy_all
          subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, cancelled_by_buyer: true)

          travel_to(subscription.end_time_of_subscription + 1.day) do
            restart_intent = Checkout::RestartIntentToken.issue(product: membership, buyer:)
            expect(check_out({ membership => 20_00 }, { restart_intent: })).to eq(Currency::EUR)
          end

          expect(subscription.reload).to be_alive
          expect(stripe_charges.map { _1.slice("amount", "currency") }).to eq([{ "amount" => "2380", "currency" => Currency::EUR }] * 2)
        end

        it "charges two memberships in the currency the checkout showed" do
          expect(check_out(membership => 20_00, other_membership => 30_00)).to eq(Currency::EUR)

          expect(stripe_charges).to match([hash_including("amount" => "5950", "currency" => Currency::EUR)])
        end

        it "shows and charges dollars when the cart also has a one-time product" do
          expect(check_out(membership => 20_00, one_time_product => 10_00)).to eq(Currency::USD)

          expect(stripe_charges).to match([hash_including("currency" => Currency::USD)])
        end
      end

      context "when the seller has the Meta conversion sender on" do
        before do
          Feature.activate_user(:meta_conversions_api, seller_1)
          seller_1.update!(facebook_pixel_id: "1056510450054835")
          seller_1.create_meta_conversions_setting!(access_token: "seller-token")
        end

        it "saves the buyer user agent and the checkout host for the created purchase" do
          @request.headers["User-Agent"] = "Mozilla/5.0 (Macintosh)"

          post :create, params: single_purchase_params

          context = MetaConversions::PurchaseContext.fetch(Purchase.last.id)
          expect(context[:user_agent]).to eq("Mozilla/5.0 (Macintosh)")
          expect(context[:base_url]).to eq("http://#{@request.host_with_port}")
        end

        it "creates the purchase when the context cannot be saved" do
          allow(MetaConversions::PurchaseContext).to receive(:save_for).and_raise(Redis::CannotConnectError)
          allow(Rails.logger).to receive(:error)

          post :create, params: single_purchase_params

          expect(response.parsed_body["success"]).to be(true)
          expect(Purchase.last).to be_successful
          expect(Rails.logger).to have_received(:error).with(/Failed to save the Meta conversions purchase context/)
        end
      end

      context "when purchase fails" do
        let(:payment_params) { StripePaymentMethodHelper.decline.to_stripejs_params }

        it "responds with success: false for specific line item" do
          post :create, params: single_purchase_params

          expect(response.parsed_body["success"]).to be(true)
          expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(false)
          expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
        end

        it "creates an order and a failed purchase and a charge if purchase failed after charge attempt" do
          expect do
            expect do
              expect do
                post :create, params: single_purchase_params

                expect(response.parsed_body["success"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(false)
                expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
              end.to change(Purchase.failed, :count).by(1)
            end.to change(Order, :count).by(1)
          end.to change(Charge, :count).by(1)

          order = Order.last
          charge = Charge.last
          purchase = Purchase.last
          expect(order.purchases.count).to eq(1)
          expect(order.purchases.last).to eq(purchase)
          expect(purchase.is_part_of_combined_charge?).to be true
          expect(order.charges.count).to eq(1)
          expect(order.charges.last).to eq(charge)
          expect(SendChargeReceiptJob).not_to have_enqueued_sidekiq_job(charge.id)
        end
      end

      context "when gifting a subscription" do
        let(:subscription_price) { 10_00 }
        let(:product) { create(:membership_product, price_cents: subscription_price) }

        let(:single_purchase_params) do
          {
            is_gift: "true",
            giftee_email: "giftee@gumroad.com",
            gift_note: "Happy birthday!",
            line_items: [{
              uid: "unique-id-0",
              permalink: product.unique_permalink,
              perceived_price_cents: subscription_price,
              quantity: 1
            }]
          }.merge(common_purchase_params)
        end

        it "creates a gift purchase" do
          expect do
            post :create, params: single_purchase_params

            expect(response.parsed_body["success"]).to be(true)
          end.to change(Purchase.successful, :count).by(1).and change(Order, :count).by(1)

          subscription = product.subscriptions.last
          expect(subscription).to have_attributes(
            link: product,
            cancelled_at: nil,
            credit_card: nil,
            email: "giftee@gumroad.com"
          )

          purchase = Purchase.successful.first
          expect(purchase).to have_attributes(
            is_gift_sender_purchase: true,
            is_original_subscription_purchase: true
          )

          order = Order.last
          expect(order.purchases.count).to eq(1)
          expect(order.purchases.last).to eq(purchase)

          gift = purchase.gift_given
          expect(gift).to have_attributes(
            successful?: true,
            gift_note: "Happy birthday!",
            giftee_email: "giftee@gumroad.com",
            gifter_email: "buyer@gumroad.com"
          )

          expect(gift.giftee_purchase).to have_attributes(
            purchase_state: "gift_receiver_purchase_successful",
            is_gift_sender_purchase: false,
            is_gift_receiver_purchase: true,
            is_original_subscription_purchase: false,
            price_cents: 0,
            total_transaction_cents: 0,
            displayed_price_cents: 0
          )
        end
      end

      context "when purchasing a call", :freeze_time do
        before { travel_to(DateTime.parse("May 1 2024 UTC")) }

        let!(:call_product) { create(:call_product, :available_for_a_year, price_cents: 10_00) }
        let!(:call_duration) { 30.minutes }
        let!(:call_option_30_minute) { create(:variant, name: "30 minute", duration_in_minutes: call_duration.in_minutes, variant_category: call_product.variant_categories.first) }
        let!(:call_start_time) { DateTime.parse("May 1 2024 10:28:30.123456 UTC") }
        let!(:normalized_call_start_time) { DateTime.parse("May 1 2024 10:28:00 UTC") }

        context "with all required values" do
          let(:call_purchase_params) do
            {
              line_items: [{
                uid: "call-product-uid",
                permalink: call_product.unique_permalink,
                perceived_price_cents: 10_00,
                quantity: 1,
                variants: [call_option_30_minute.external_id],
                call_start_time: call_start_time.iso8601
              }]
            }.merge(common_purchase_params)
          end

          it "creates a purchase with the correct start and end time" do
            expect do
              post :create, params: call_purchase_params
            end.to change(Purchase.successful, :count).by(1)

            purchase = Purchase.successful.last
            expect(purchase.call.start_time).to eq(normalized_call_start_time)
            expect(purchase.call.end_time).to eq(normalized_call_start_time + call_duration)
          end
        end

        context "missing variant selection" do
          let(:call_purchase_params) do
            {
              line_items: [{
                uid: "call-product-uid",
                permalink: call_product.unique_permalink,
                perceived_price_cents: 10_00,
                quantity: 1,
                call_start_time: call_start_time.iso8601
              }]
            }.merge(common_purchase_params)
          end

          it "returns an error for the line item" do
            post :create, params: call_purchase_params

            expect(response.parsed_body["line_items"]["call-product-uid"]["error_message"]).to eq("Please select a start time.")
          end
        end

        context "missing call start time" do
          let(:call_purchase_params) do
            {
              line_items: [{
                uid: "call-product-uid",
                permalink: call_product.unique_permalink,
                perceived_price_cents: 10_00,
                quantity: 1,
                variants: [call_option_30_minute.external_id]
              }]
            }.merge(common_purchase_params)
          end

          it "returns an error for the line item" do
            post :create, params: call_purchase_params

            expect(response.parsed_body["line_items"]["call-product-uid"]["error_message"]).to eq("Please select a start time.")
          end
        end

        context "invalid call start time" do
          let(:call_purchase_params) do
            {
              line_items: [{
                uid: "call-product-uid",
                permalink: call_product.unique_permalink,
                perceived_price_cents: 10_00,
                quantity: 1,
                variants: [call_option_30_minute.external_id],
                call_start_time: "invalid"
              }]
            }.merge(common_purchase_params)
          end

          it "returns an error for the line item" do
            post :create, params: call_purchase_params

            expect(response.parsed_body["line_items"]["call-product-uid"]["error_message"]).to eq("Please select a start time.")
          end
        end

        context "selected time is no longer available" do
          let(:call_purchase_params) do
            {
              line_items: [{
                uid: "call-product-uid",
                permalink: call_product.unique_permalink,
                perceived_price_cents: 10_00,
                quantity: 1,
                variants: [call_option_30_minute.external_id],
                call_start_time: 1.day.ago.iso8601
              }]
            }.merge(common_purchase_params)
          end

          it "returns an error for the line item" do
            post :create, params: call_purchase_params

            expect(response.parsed_body["line_items"]["call-product-uid"]["error_message"]).to eq("Call Selected time is no longer available")
          end
        end
      end

      describe "purchase attribution to UTM links", :sidekiq_inline do
        let(:browser_guid) { "123" }

        before do
          cookies[:_gumroad_guid] = browser_guid
        end

        it "attributes the qualified purchase to the matching UTM link having a visit with the same browser guid" do
          expect(UtmLinkSaleAttributionJob).to receive(:perform_async).with(anything, browser_guid).and_call_original

          utm_link = create(:utm_link, seller: product_1.user)
          utm_link_visit = create(:utm_link_visit, utm_link:, browser_guid:)

          expect do
            post :create, params: single_purchase_params
          end.to change { utm_link.utm_link_driven_sales.count }.by(1)

          order = Order.last
          utm_link_driven_sale = utm_link.utm_link_driven_sales.sole
          expect(utm_link_driven_sale.purchase).to eq(order.purchases.successful.sole)
          expect(utm_link_driven_sale.utm_link_visit).to eq(utm_link_visit)
        end

        it "keeps the checkout successful when the attribution enqueue cannot reach Redis" do
          utm_link = create(:utm_link, seller: product_1.user)
          create(:utm_link_visit, utm_link:, browser_guid:)
          allow(UtmLinkSaleAttributionJob).to receive(:perform_async)
            .and_raise(RedisClient::CannotConnectError, "Waited 3 seconds (redis://production-redis-2)")
          allow(ErrorNotifier).to receive(:notify)

          expect { post :create, params: single_purchase_params }.to change { Order.count }.by(1)

          expect(Order.last.purchases.successful).to be_present
          expect(ErrorNotifier).to have_received(:notify)
            .with(instance_of(RedisClient::CannotConnectError), hash_including(source: "utm_sale_attribution_enqueue"))
        end

        it "does not attribute purchase when there is no matching UTM link visit" do
          utm_link = create(:utm_link, seller: product_1.user)

          expect do
            post :create, params: single_purchase_params
          end.not_to change { utm_link.utm_link_driven_sales.count }
        end

        it "does not attribute purchase when browser guid does not match" do
          utm_link = create(:utm_link, seller: product_1.user)
          create(:utm_link_visit, utm_link:, browser_guid: "different_guid")

          expect do
            post :create, params: single_purchase_params
          end.not_to change { utm_link.utm_link_driven_sales.count }
        end

        it "does not attribute a failed purchase" do
          utm_link = create(:utm_link, seller: product_1.user)
          create(:utm_link_visit, utm_link:, browser_guid:)

          product_1.update!(max_purchase_count: 0)

          expect do
            post :create, params: single_purchase_params
          end.not_to change { utm_link.utm_link_driven_sales.count }
        end
      end
    end

    context "multiple purchases" do
      let(:payment_params) { StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true) }
      let(:multiple_purchase_line_items) do
        [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: product_2.unique_permalink,
            perceived_price_cents: product_2.price_cents,
            quantity: 1
          }
        ]
      end
      let(:multiple_purchase_params) do
        { line_items: multiple_purchase_line_items }.merge(common_purchase_params)
      end

      it "creates an order, the associated purchases and a combined charge" do
        expect do
          expect do
            expect do
              post :create, params: multiple_purchase_params
            end.to change(Purchase.successful, :count).by(2)
          end.to change(Charge, :count).by(1)
        end.to change(Order, :count).by(1)

        order = Order.last
        charge = Charge.last
        expect(order.purchases.count).to eq(2)
        expect(order.purchases.to_a).to eq(Purchase.successful.last(2))
        expect(order.charges.count).to eq(1)
        expect(order.charges.to_a).to eq([charge])
        expect(charge.purchases.count).to eq(2)
        expect(charge.amount_cents).to eq(Purchase.successful.last(2).sum(&:total_transaction_cents))
        expect(charge.gumroad_amount_cents).to eq(Purchase.successful.last(2).sum(&:fee_cents))
        expect(charge.stripe_payment_intent_id).to be_present
        expect(charge.processor_transaction_id).to be_present
        expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(charge.id)
      end

      it "creates an order, the associated purchases and a combined charge for each seller" do
        multi_seller_purchase_params = {
          line_items: [
            {
              uid: "unique-id-0",
              permalink: product_1.unique_permalink,
              perceived_price_cents: product_1.price_cents,
              quantity: 1
            },
            {
              uid: "unique-id-1",
              permalink: product_2.unique_permalink,
              perceived_price_cents: product_2.price_cents,
              quantity: 1
            },
            {
              uid: "unique-id-2",
              permalink: product_3.unique_permalink,
              perceived_price_cents: product_3.price_cents,
              quantity: 1
            },
            {
              uid: "unique-id-3",
              permalink: product_4.unique_permalink,
              perceived_price_cents: product_4.price_cents,
              quantity: 1
            },
            {
              uid: "unique-id-4",
              permalink: product_5.unique_permalink,
              perceived_price_cents: product_5.price_cents,
              quantity: 1
            }
          ]
        }.merge(common_purchase_params)

        expect do
          expect do
            expect do
              post :create, params: multi_seller_purchase_params
            end.to change(Purchase.successful, :count).by(5)
          end.to change(Charge, :count).by(2)
        end.to change(Order, :count).by(1)

        expect(Order.last.purchases.count).to eq(5)
        expect(Order.last.purchases.to_a).to eq(Purchase.successful.last(5))
        expect(Order.last.charges.count).to eq(2)
        expect(Order.last.charges.to_a).to eq(Charge.last(2))

        charge_one = Charge.last(2).first
        expect(charge_one.purchases.count).to eq(2)
        expect(charge_one.amount_cents).to eq(charge_one.purchases.sum(&:total_transaction_cents))
        expect(charge_one.gumroad_amount_cents).to eq(charge_one.purchases.sum(&:fee_cents))
        expect(charge_one.stripe_payment_intent_id).to be_present
        expect(charge_one.processor_transaction_id).to be_present
        expect(charge_one.purchases.pluck(:stripe_transaction_id).uniq).to eq([charge_one.processor_transaction_id])
        expect(charge_one.purchases.pluck(:credit_card_id).uniq).to eq([charge_one.credit_card_id])
        expect(charge_one.purchases.pluck(:merchant_account_id).uniq).to eq([charge_one.merchant_account_id])
        expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(charge_one.id)

        charge_two = Charge.last
        expect(charge_two.purchases.count).to eq(3)
        expect(charge_two.purchases.is_part_of_combined_charge.count).to eq 3
        expect(charge_two.amount_cents).to eq(charge_two.purchases.sum(&:total_transaction_cents))
        expect(charge_two.gumroad_amount_cents).to eq(charge_two.purchases.sum(&:fee_cents))
        expect(charge_two.stripe_payment_intent_id).to be_present
        expect(charge_two.processor_transaction_id).to be_present
        expect(charge_two.purchases.pluck(:stripe_transaction_id).uniq).to eq([charge_two.processor_transaction_id])
        expect(charge_two.purchases.pluck(:credit_card_id).uniq).to eq([charge_two.credit_card_id])
        expect(charge_two.purchases.pluck(:merchant_account_id).uniq).to eq([charge_two.merchant_account_id])
        expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(charge_two.id)
      end

      describe "response format" do
        context "when all purchases succeed" do
          it "responds with success: true for every line item" do
            post :create, params: multiple_purchase_params

            expect(response.parsed_body["success"]).to be(true)
            expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
            expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(true)
            expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
          end
        end

        context "when all purchases fail" do
          let(:payment_params) { StripePaymentMethodHelper.decline.to_stripejs_params }

          it "responds with success: false for every line item" do
            post :create, params: multiple_purchase_params

            expect(response.parsed_body["success"]).to be(true)
            expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(false)
            expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
            expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
          end

          it "creates an order with purchases associated" do
            expect do
              expect do
                post :create, params: multiple_purchase_params
              end.to change(Purchase.failed, :count).by(2)
            end.to change(Order, :count).by(1)

            expect(Order.last.purchases.count).to eq(2)
            expect(Order.last.purchases.to_a).to eq(Purchase.failed.last(2))
          end

          # The cart is decided while the paid line is still being charged, so a decline afterwards
          # leaves every line failed with no cart to go back to.
          it "does not offer a refused new-customer code's way back once a declined sibling cleared the cart" do
            create(:offer_code, :for_new_customers, user: seller_1, products: [product_1], code: "firstorder", amount_cents: nil, amount_percentage: 100)
            create(:purchase, link: product_2, purchaser: nil, email: "repeat.buyer@example.com")
            cart = create(:cart, user: nil, browser_guid: cookies[:_gumroad_guid])
            line_items = [
              { uid: "unique-id-0", permalink: product_1.unique_permalink, perceived_price_cents: 0, quantity: 1, discount_code: "firstorder" },
              { uid: "unique-id-1", permalink: product_2.unique_permalink, perceived_price_cents: product_2.price_cents, quantity: 1 },
            ]

            post :create, params: { line_items: }.merge(common_purchase_params).merge(email: "repeat.buyer@example.com")

            responses = response.parsed_body["line_items"]
            expect(responses.values.map { _1["success"] }).to eq([false, false])
            expect(responses["unique-id-0"]).to include("new_customer_offer_code_refused" => true)
            expect(responses["unique-id-0"]).not_to have_key("cart_retained")
            expect(cart.reload).to be_deleted
          end
        end

        context "when some purchases fail and some succeed" do
          before do
            product_2.update_attribute(:max_purchase_count, 0)
          end

          it "responds with proper 'success' value for each line item" do
            post :create, params: multiple_purchase_params

            expect(response.parsed_body["success"]).to be(true)
            expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
            expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
            expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
          end

          it "creates an order with purchases associated" do
            expect do
              expect do
                expect do
                  expect do
                    post :create, params: multiple_purchase_params
                  end.to change(Purchase, :count).by(2)
                end.to change(Purchase.successful, :count).by(1)
              end.to change(Purchase.failed, :count).by(1)
            end.to change(Order, :count).by(1)

            expect(Order.last.purchases.count).to eq(2)
            expect(Order.last.purchases.to_a).to eq([Purchase.successful.last, Purchase.failed.last])
          end
        end
      end

      context "when product is not found" do
        it "handles gracefully" do
          multiple_purchase_params[:line_items][1][:permalink] = "non-existent"

          expect do
            expect do
              expect do
                post :create, params: multiple_purchase_params
              end.to change(Purchase.successful, :count).by(1)
            end.to change(Purchase, :count).by(1)
          end.to change(Order, :count).by(1)

          order = Order.last
          charge = Charge.last
          expect(order.purchases.count).to eq(1)
          expect(order.purchases.to_a).to eq([Purchase.successful.last])
          expect(order.charges.count).to eq(1)
          expect(charge.purchases.to_a).to eq([Purchase.successful.last])
          expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to eq(true)
          expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to eq(false)
          expect(response.parsed_body["line_items"]["unique-id-1"]["error_message"]).to eq("Product not found")
          expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
          expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(charge.id)
        end
      end

      context "when the saved cart holds a line for a cancelled membership", vcr: { cassette_name: "OrdersController/POST_create/multiple_purchases/when_the_saved_cart_holds_a_line_for_a_cancelled_membership" } do
        let(:buyer) { create(:user) }
        let(:membership) { create(:membership_product, user: seller_1, price_cents: 20_00) }
        let!(:subscription) do
          sub = create(:subscription, link: membership, user: buyer)
          create(:purchase, link: membership, purchaser: buyer, email: buyer.email, subscription: sub,
                            is_original_subscription_purchase: true, price_cents: membership.price_cents,
                            variant_attributes: membership.tiers.to_a)
          sub.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true, deactivated_at: 1.day.ago)
          sub
        end
        let(:membership_line) do
          { uid: "membership-line", permalink: membership.unique_permalink, perceived_price_cents: membership.price_cents,
            quantity: 1, price_id: membership.prices.alive.first.external_id }
        end
        let(:product_line) do
          { uid: "product-line", permalink: product_2.unique_permalink, perceived_price_cents: product_2.price_cents, quantity: 1 }
        end

        before do
          sign_in buyer
          cart = create(:cart, user: buyer, browser_guid: cookies[:_gumroad_guid])
          create(:cart_product, cart:, product: membership, created_at: 1.year.ago)
          create(:cart_product, cart:, product: product_2)
        end

        it "charges only the unrelated product and leaves the cancelled membership alone" do
          expect(Subscription::UpdaterService).not_to receive(:new)
          membership_purchases = Purchase.where(link: membership).count

          expect do
            post :create, params: { line_items: [membership_line, product_line] }.merge(common_purchase_params)
          end.to change(Charge, :count).by(1)

          expect(response.parsed_body["line_items"]["product-line"]["success"]).to be(true)
          expect(response.parsed_body["line_items"]["membership-line"]).to include(
            "success" => false,
            "error_message" => Purchase::CreateService.restart_not_requested_message(membership)
          )
          charge = Charge.last
          expect(charge.purchases.map(&:link)).to eq([product_2])
          expect(charge.amount_cents).to eq(product_2.price_cents)
          expect(Purchase.where(link: membership).count).to eq(membership_purchases)
          expect(Subscription.where(link: membership).count).to eq(1)
          expect(subscription.reload).not_to be_alive
          expect(subscription.deactivated_at).to be_present
        end

        it "charges only the unrelated product when the stale line is an ended membership" do
          subscription.update!(ended_at: 1.day.ago)
          expect(Subscription::UpdaterService).not_to receive(:new)
          membership_purchases = Purchase.where(link: membership).count

          expect do
            post :create, params: { line_items: [membership_line, product_line] }.merge(common_purchase_params)
          end.to change(Charge, :count).by(1)

          expect(response.parsed_body["line_items"]["membership-line"]).to include("success" => false, "error_message" => Purchase::CreateService.restart_not_requested_message(membership))
          expect(Charge.last.purchases.map(&:link)).to eq([product_2])
          expect(Purchase.where(link: membership).count).to eq(membership_purchases)
          expect(Subscription.where(link: membership).count).to eq(1)
        end

        it "restarts the membership when its line carries the intent signed on checkout arrival" do
          updater_service = instance_double(Subscription::UpdaterService)
          allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
          allow(updater_service).to receive(:perform) do
            subscription.reload.resubscribe!
            { success: true, success_message: "Membership restarted" }
          end
          intent = Checkout::RestartIntentToken.issue(product: membership, buyer:)

          post :create, params: { line_items: [membership_line.merge(restart_intent: intent), product_line] }.merge(common_purchase_params)

          expect(response.parsed_body["line_items"]["membership-line"]["success"]).to be(true)
          expect(response.parsed_body["line_items"]["product-line"]["success"]).to be(true)
          expect(subscription.reload).to be_alive
          expect(Subscription.where(link: membership).count).to eq(1)
        end
      end

      it "saves the referrer" do
        multiple_purchase_params[:line_items][0][:referrer] = "https://facebook.com"
        multiple_purchase_params[:line_items][1][:referrer] = "https://google.com"

        post :create, params: multiple_purchase_params

        expect(Purchase.second_to_last.referrer).to eq "https://facebook.com"
        expect(Purchase.last.referrer).to eq "https://google.com"
      end

      it "creates purchase events" do
        multiple_purchase_params.merge!({
                                          referrer: "https://facebook.com",
                                          plugins: "adblocker",
                                          friend: "friendy"
                                        })
        multiple_purchase_params[:line_items][0][:was_product_recommended] = true
        multiple_purchase_params[:line_items][1][:was_product_recommended] = false

        expect do
          post :create, params: multiple_purchase_params
        end.to change { Event.count }.by(2)

        purchase_1 = Purchase.second_to_last
        event_1 = Event.second_to_last
        expect(event_1.purchase_id).to eq(purchase_1.id)
        expect(event_1.link_id).to eq(purchase_1.link_id)
        expect(event_1.event_name).to eq("purchase")
        expect(event_1.purchase_state).to eq("successful")
        expect(event_1.price_cents).to eq(purchase_1.price_cents)
        expect(event_1.was_product_recommended?).to eq(true)

        purchase_2 = Purchase.last
        event_2 = Event.last
        expect(event_2.purchase_id).to eq(purchase_2.id)
        expect(event_2.link_id).to eq(purchase_2.link_id)
        expect(event_2.event_name).to eq("purchase")
        expect(event_2.purchase_state).to eq("successful")
        expect(event_2.price_cents).to eq(purchase_2.price_cents)
        expect(event_2.was_product_recommended?).to eq(false)
      end

      it "saves recommended information" do
        original_product = create(:product)
        allow_any_instance_of(Link).to receive(:recommendable?).and_return(true)

        multiple_purchase_params[:line_items] += [
          {
            uid: "unique-id-2",
            permalink: product_3.unique_permalink,
            perceived_price_cents: price_3,
            quantity: 1,
            was_product_recommended: true,
            recommended_by: "search"
          }, {
            uid: "unique-id-3",
            permalink: product_4.unique_permalink,
            perceived_price_cents: price_4,
            quantity: 1,
            was_product_recommended: true,
            recommended_by: "receipt"
          }, {
            uid: "unique-id-4",
            permalink: product_5.unique_permalink,
            perceived_price_cents: price_5,
            quantity: 1,
            was_product_recommended: true,
            recommended_by: original_product.unique_permalink
          }
        ]

        multiple_purchase_params[:line_items][0].merge!(was_product_recommended: true, recommended_by: "discover")
        multiple_purchase_params[:line_items][1].merge!(was_product_recommended: false)

        post :create, params: multiple_purchase_params

        purchase_1 = Purchase.first
        expect(purchase_1.was_product_recommended).to eq true
        expect(purchase_1.recommended_purchase_info).to be_present
        expect(purchase_1.recommended_purchase_info.recommendation_type).to eq RecommendationType::GUMROAD_DISCOVER_RECOMMENDATION
        expect(purchase_1.recommended_purchase_info.recommended_link).to eq purchase_1.link
        expect(purchase_1.recommended_purchase_info.recommended_by_link).to be_nil
        expect(purchase_1.recommended_purchase_info.discover_fee_per_thousand).to eq(100)
        expect(purchase_1.discover_fee_per_thousand).to eq(100)

        purchase_2 = Purchase.second
        expect(purchase_2.was_product_recommended).to eq false
        expect(purchase_2.recommended_purchase_info).to be_nil

        purchase_3 = Purchase.third
        expect(purchase_3.was_product_recommended).to eq true
        expect(purchase_3.recommended_purchase_info).to be_present
        expect(purchase_3.recommended_purchase_info.recommendation_type).to eq RecommendationType::GUMROAD_SEARCH_RECOMMENDATION
        expect(purchase_3.recommended_purchase_info.recommended_link).to eq purchase_3.link
        expect(purchase_3.recommended_purchase_info.recommended_by_link).to be_nil
        expect(purchase_3.recommended_purchase_info.discover_fee_per_thousand).to eq(100)
        expect(purchase_3.discover_fee_per_thousand).to eq(100)

        purchase_4 = Purchase.fourth
        expect(purchase_4.was_product_recommended).to eq true
        expect(purchase_4.recommended_purchase_info).to be_present
        expect(purchase_4.recommended_purchase_info.recommendation_type).to eq RecommendationType::GUMROAD_RECEIPT_RECOMMENDATION
        expect(purchase_4.recommended_purchase_info.recommended_link).to eq purchase_4.link
        expect(purchase_4.recommended_purchase_info.recommended_by_link).to be_nil
        expect(purchase_4.recommended_purchase_info.discover_fee_per_thousand).to eq(100)
        expect(purchase_4.discover_fee_per_thousand).to eq(100)

        purchase_5 = Purchase.fifth
        expect(purchase_5.was_product_recommended).to eq true
        expect(purchase_5.recommended_purchase_info).to be_present
        expect(purchase_5.recommended_purchase_info.recommendation_type).to eq RecommendationType::PRODUCT_RECOMMENDATION
        expect(purchase_5.recommended_purchase_info.recommended_link).to eq purchase_5.link
        expect(purchase_5.recommended_purchase_info.recommended_by_link).to eq original_product
        expect(purchase_5.recommended_purchase_info.discover_fee_per_thousand).to eq(300)
      end

      describe "chargeable construction" do
        let(:payment_params) { { stripe_payment_method_id: "stripe-payment-method-id" } }

        before do
          cookies[:_gumroad_guid] = "random-guid"
        end

        it "passes in the _gumroad_guid from cookies along with the purchase params" do
          expect(CardParamsHelper).to receive(:build_chargeable).with(
            hash_including(stripe_payment_method_id: "stripe-payment-method-id"),
            cookies[:_gumroad_guid]
          )

          post :create, params: multiple_purchase_params
        end
      end

      describe "paypal native" do
        let(:multiple_purchase_params_with_pp_native) do
          {
            line_items: [{
              uid: "unique-id-0",
              permalink: product_1.unique_permalink,
              perceived_price_cents: price_1,
              quantity: 1
            }]
          }.merge(common_purchase_params_with_native_pp)
        end

        before do
          allow_any_instance_of(User).to receive(:native_paypal_payment_enabled?).and_return(true)
          create(:merchant_account_paypal, user: product_1.user, charge_processor_merchant_id: "B66YJBBNCRW6L")
        end

        context "with a buyer-approved order" do
          let(:order_id) { "APPROVED-ORDER" }
          let(:api) { instance_double(PaypalRestApi) }
          let(:fee) { { "amount" => { "currency_code" => "USD", "value" => "1.00" }, "payee" => { "merchant_id" => "PLATFORM" } } }
          let(:unit) do
            {
              "amount" => { "currency_code" => "USD", "value" => "5.00" },
              "payee" => { "merchant_id" => "B66YJBBNCRW6L" },
              "items" => [{ "sku" => product_1.unique_permalink, "quantity" => "1" }],
              "payment_instruction" => { "platform_fees" => [fee] }
            }
          end
          let(:order) { { "id" => order_id, "status" => "APPROVED", "purchase_units" => [unit] } }
          let(:capture_status) { "COMPLETED" }
          let(:capture) do
            {
              "id" => "CHECKOUT-CAPTURE", "status" => capture_status, "amount" => unit.fetch("amount"),
              "status_details" => { "reason" => "PENDING_REVIEW" },
              "seller_receivable_breakdown" => { "platform_fees" => [fee] }
            }
          end
          let(:params) do
            multiple_purchase_params_with_pp_native.except(:billing_agreement_id).merge(
              paypal_order_id: order_id, visual: "buyer@example.com", card_country: "US",
              purchase: { country: "US", state: "OR", zip_code: "97201" }
            )
          end

          before do
            stub_const("PAYPAL_PARTNER_ID", "PLATFORM")
            allow(PaypalRestApi).to receive(:new).and_return(api)
            allow(api).to receive(:successful_response?).and_return(true)
            allow(api).to receive(:fetch_order).with(order_id:) do
              OpenStruct.new(result: JSON.parse(order.to_json, object_class: OpenStruct))
            end
            allow(api).to receive(:update_invoice_id).with(order_id:, invoice_id: a_string_starting_with("CH-"), platform_fee: anything) do |args|
              unit["invoice_id"] = args.fetch(:invoice_id)
              OpenStruct.new(status_code: 204)
            end
            allow(api).to receive(:capture).with(order_id:, billing_agreement_id: nil) do
              unit["payments"] = { "captures" => [capture] }
              OpenStruct.new(result: JSON.parse(order.to_json, object_class: OpenStruct))
            end
          end

          it "captures the approved order for the checkout charge and its purchase" do
            post :create, params: params

            expect(response.parsed_body.dig("line_items", "unique-id-0", "success")).to be(true)
            purchase = Purchase.successful.sole
            expect(purchase).to have_attributes(paypal_order_id: order_id, stripe_transaction_id: "CHECKOUT-CAPTURE")
            expect(purchase.charge).to have_attributes(paypal_order_id: order_id, processor_transaction_id: "CHECKOUT-CAPTURE")
          end

          it "updates the platform fee if the seller's rate changes after approval" do
            unit["payment_instruction"]["platform_fees"] = [fee.deep_merge("amount" => { "value" => "0.50" })]

            post :create, params: params

            expect(api).to have_received(:update_invoice_id).with(order_id:, invoice_id: a_string_starting_with("CH-"),
                                                                  platform_fee: { currency: "usd", fee: BigDecimal("1.00") })
            expect(Purchase.successful.sole.fee_cents).to eq(100)
          end

          it "recovers a capture after the response times out without a webhook" do
            allow(api).to receive(:capture).and_raise(Net::ReadTimeout)
            post :create, params: params

            purchase = Purchase.in_progress.sole
            charge_id = purchase.charge.id
            expect(ReconcilePaypalOrderJob).to have_enqueued_sidekiq_job(charge_id)
            ReconcilePaypalOrderJob.new.perform(charge_id)
            expect(purchase.reload).to be_in_progress
            expect(ReconcilePaypalOrderJob).to have_enqueued_sidekiq_job(charge_id, 1)

            expect(purchase.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
            expect(purchase.reload).to be_in_progress

            unit["payments"] = { "captures" => [capture] }
            ReconcilePaypalOrderJob.new.perform(charge_id, 1)
            expect(purchase.reload).to be_successful
            expect(purchase.stripe_transaction_id).to eq("CHECKOUT-CAPTURE")
            expect(api).to have_received(:capture).twice
          end

          context "when the capture call never reached PayPal" do
            let(:paypal_error) do
              lambda do |status_code, name, issue = nil|
                details = issue ? [OpenStruct.new(issue:)] : nil
                OpenStruct.new(status_code:, result: OpenStruct.new(name:, details:, message: name))
              end
            end

            before do
              allow(api).to receive(:successful_response?) { |response| response.status_code.nil? || response.status_code.between?(200, 299) }
              allow(api).to receive(:capture).and_raise(Net::ReadTimeout)
              post :create, params: params
              @purchase = Purchase.payment_settling.sole
              @charge_id = @purchase.charge.id
            end

            it "captures the approved order again and completes the purchase" do
              allow(api).to receive(:capture).with(order_id:, billing_agreement_id: nil) do
                unit["payments"] = { "captures" => [capture] }
                OpenStruct.new(result: JSON.parse(order.to_json, object_class: OpenStruct))
              end

              ReconcilePaypalOrderJob.new.perform(@charge_id)

              expect(@purchase.reload).to be_successful
              expect(@purchase.stripe_transaction_id).to eq("CHECKOUT-CAPTURE")
            end

            it "reads the existing capture when PayPal says the order is already captured" do
              allow(api).to receive(:capture).and_return(paypal_error.call(422, "UNPROCESSABLE_ENTITY", "ORDER_ALREADY_CAPTURED"))
              unit["payments"] = { "captures" => [capture] }

              ReconcilePaypalOrderJob.new.perform(@charge_id)

              expect(@purchase.reload).to be_successful
              expect(@purchase.stripe_transaction_id).to eq("CHECKOUT-CAPTURE")
            end

            it "fails the purchase when PayPal no longer has the order" do
              allow(api).to receive(:fetch_order).with(order_id:).and_return(paypal_error.call(404, "RESOURCE_NOT_FOUND"))

              ReconcilePaypalOrderJob.new.perform(@charge_id)

              expect(@purchase.reload).to be_failed
              expect(@purchase.stripe_status).to eq("order_not_found")
            end

            it "leaves the purchase in_progress when PayPal answers 404 without RESOURCE_NOT_FOUND" do
              allow(api).to receive(:fetch_order).with(order_id:).and_return(paypal_error.call(404, "SOMETHING_ELSE"))

              ReconcilePaypalOrderJob.new.perform(@charge_id)

              expect(@purchase.reload).to be_in_progress
            end

            it "leaves the purchase in_progress when reading the order fails" do
              allow(api).to receive(:fetch_order).with(order_id:).and_return(paypal_error.call(500, "INTERNAL_SERVER_ERROR"))

              ReconcilePaypalOrderJob.new.perform(@charge_id)

              expect(@purchase.reload).to be_in_progress
              expect(ReconcilePaypalOrderJob).to have_enqueued_sidekiq_job(@charge_id, 1)
            end

            it "still reconciles a purchase whose stripe_status is nil" do
              @purchase.update_column(:stripe_status, nil)
              allow(api).to receive(:capture).with(order_id:, billing_agreement_id: nil) do
                unit["payments"] = { "captures" => [capture] }
                OpenStruct.new(result: JSON.parse(order.to_json, object_class: OpenStruct))
              end

              ReconcilePaypalOrderJob.new.perform(@charge_id)

              expect(@purchase.reload).to be_successful
            end
          end

          it "releases a timed-out checkout after PayPal voids its uncaptured order" do
            allow(api).to receive(:capture).and_raise(Net::ReadTimeout)
            post :create, params: params
            purchase = Purchase.payment_settling.sole

            order["status"] = "VOIDED"
            ReconcilePaypalOrderJob.new.perform(purchase.charge.id)

            expect(purchase.reload).to be_failed
            expect(purchase.stripe_status).to eq("voided")
          end

          it "rejects an order for another item before capture" do
            unit.fetch("items").first["sku"] = "another-product"
            post :create, params: params

            expect(response.parsed_body.dig("line_items", "unique-id-0", "success")).to be(false)
            expect(api).not_to have_received(:update_invoice_id)
            expect(api).not_to have_received(:capture)
          end

          context "when PayPal reviews the payment" do
            let(:capture_status) { "PENDING" }

            %i[job webhook].each do |source|
              it "releases the purchase when the #{source} confirms PayPal denied the pending capture" do
                post :create, params: params
                purchase = Purchase.payment_settling.sole
                capture["status"] = "DENIED"

                if source == :job
                  ReconcilePaypalOrderJob.new.perform(purchase.charge.id)
                  expect(ReconcilePaypalOrderJob).not_to have_enqueued_sidekiq_job(purchase.charge.id, 1)
                else
                  PaypalChargeProcessor.handle_order_events(
                    "event_type" => PaypalEventType::PAYMENT_CAPTURE_DENIED, "resource" => { "id" => capture.fetch("id") }
                  )
                end

                expect(purchase.reload).to be_failed
                expect(Purchase.payment_settling).to be_empty
                expect(purchase.balance_transactions).to be_empty
              end
            end

            it "waits for verified settlement before fulfilling the purchase" do
              capture.delete("seller_receivable_breakdown")
              post :create, params: params
              expect(response.parsed_body.dig("line_items", "unique-id-0", "processing")).to be(true)
              purchase = Purchase.in_progress.sole
              expect(purchase.charge).not_to be_client_confirmed

              expect(purchase.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
              expect(purchase.reload).to be_in_progress
              capture["status"] = "COMPLETED"
              capture["seller_receivable_breakdown"] = { "platform_fees" => [fee], "paypal_fee" => { "currency_code" => "USD", "value" => "0.42" } }
              completed_event = {
                "event_type" => PaypalEventType::PAYMENT_CAPTURE_COMPLETED,
                "resource" => { "id" => capture.fetch("id"), "supplementary_data" => { "related_ids" => { "order_id" => order_id } } }
              }
              2.times { PaypalChargeProcessor.handle_order_events(completed_event) }
              expect(purchase.reload).to be_successful
              expect(purchase.stripe_status).to eq(PaypalApiPaymentStatus::COMPLETED)
              expect(purchase).to have_attributes(processor_fee_cents: 42, processor_fee_cents_currency: "USD")
              expect(purchase.charge).to have_attributes(processor_transaction_id: "CHECKOUT-CAPTURE", processor_fee_cents: 42)
            end
          end
        end

        it "preserves paypal_order_id for correct charging" do
          expect do
            post :create, params: multiple_purchase_params_with_pp_native
          end.to change { Purchase.count }.by 1

          p = Purchase.successful.last
          expect(p.paypal_order_id).to be_present
        end
      end

      describe "strong params for reusable Stripe payments" do
        it "passes reusable payment fields through to order creation" do
          order_purchases = double("order_purchases", successful: [])
          allow(order_purchases).to receive(:each).and_return([])
          order = double("order", persisted?: false, purchases: order_purchases, send_charge_receipts: nil)
          create_service = instance_double(Order::CreateService, perform: [order, {}, []])
          charge_service = instance_double(Order::ChargeService, perform: {})

          expect(Order::CreateService).to receive(:new).with(
            buyer: nil,
            params: hash_including(
              stripe_payment_method_id: "pm_123",
              stripe_customer_id: "cus_123",
              stripe_setup_intent_id: "seti_123",
              line_items: contain_exactly(hash_including(uid: "unique-id-0"))
            ),
            manage_cookie_verifier: anything,
            keep_saved_cart: false
          ).and_return(create_service)
          allow(Order::ChargeService).to receive(:new).and_return(charge_service)

          post :create, params: {
            email: "buyer@example.com",
            stripe_payment_method_id: "pm_123",
            stripe_customer_id: "cus_123",
            stripe_setup_intent_id: "seti_123",
            line_items: [{
              uid: "unique-id-0",
              permalink: product_1.unique_permalink,
              perceived_price_cents: price_1,
              quantity: 1
            }]
          }

          expect(response.parsed_body["success"]).to be(true)
        end
      end

      it "handles a request without line items" do
        allow(controller).to receive(:skip_recaptcha?).and_return(true)
        order_purchases = double("order_purchases", successful: [])
        allow(order_purchases).to receive(:each).and_return([])
        order = double("order", persisted?: false, purchases: order_purchases, send_charge_receipts: nil)
        allow(Order::CreateService).to receive(:new).and_return(instance_double(Order::CreateService, perform: [order, {}, []]))
        allow(Order::ChargeService).to receive(:new).and_return(instance_double(Order::ChargeService, perform: {}))

        post :create

        expect(response.parsed_body["success"]).to be(true)
      end

      it "lets a checkout restart check the membership's manage cookie" do
        allow(controller).to receive(:skip_recaptcha?).and_return(true)
        subscription = create(:subscription)
        other_subscription = create(:subscription)
        cookies.encrypted[subscription.cookie_key] = subscription.external_id
        order_purchases = double("order_purchases", successful: [])
        allow(order_purchases).to receive(:each).and_return([])
        order = double("order", persisted?: false, purchases: order_purchases, send_charge_receipts: nil)
        verifier = nil
        allow(Order::CreateService).to receive(:new) do |**kwargs|
          verifier = kwargs[:manage_cookie_verifier]
          instance_double(Order::CreateService, perform: [order, {}, []])
        end
        allow(Order::ChargeService).to receive(:new).and_return(instance_double(Order::ChargeService, perform: {}))

        post :create

        expect(verifier.call(subscription)).to be(true)
        expect(verifier.call(other_subscription)).to be(false)
      end

      it "returns once-per-cart codes when charging fails after order creation" do
        purchases = double("order_purchases", successful: [])
        allow(purchases).to receive(:each).and_return([])
        order = double("order", persisted?: true, purchases:, send_charge_receipts: nil)
        create_service = instance_double(Order::CreateService, perform: [order, {}, []])
        charge_service = instance_double(Order::ChargeService, perform: { "uid" => { success: false } })
        recovered = [{ code: "SAVE", products: { product_1.unique_permalink => { type: "fixed", cents: 100 } } }]

        allow(Order::CreateService).to receive(:new).and_return(create_service)
        allow(Order::ChargeService).to receive(:new).and_return(charge_service)
        allow(Order::OfferCodeRecoveryService).to receive(:for_order).with(order).and_return(recovered)

        post :create, params: { line_items: multiple_purchase_line_items }

        expect(response.parsed_body["offer_codes"]).to eq(JSON.parse(recovered.to_json))
      end

      it "returns a declined line's discount code so the retry keeps its discount" do
        offer_code = create(:percentage_offer_code, user: product_1.user, products: [product_1, product_2], amount_percentage: 50)
        purchases = double("order_purchases", successful: [])
        allow(purchases).to receive(:each).and_return([])
        order = double("order", persisted?: true, purchases:, send_charge_receipts: nil)
        charge_responses = { "unique-id-0" => { success: false }, "unique-id-1" => { success: true } }
        allow(Order::CreateService).to receive(:new).and_return(instance_double(Order::CreateService, perform: [order, {}, []]))
        allow(Order::ChargeService).to receive(:new).and_return(instance_double(Order::ChargeService, perform: charge_responses))
        allow(Order::OfferCodeRecoveryService).to receive(:for_order).with(order).and_return([])

        post :create, params: { line_items: multiple_purchase_line_items.map { _1.merge(discount_code: offer_code.code) } }

        discount = hash_including("type" => "percent", "percents" => 50)
        expect(response.parsed_body["offer_codes"]).to match([{ "code" => offer_code.code, "products" => { product_1.unique_permalink => discount } }])
      end

      it "removes a capped once-per-cart code after another line consumes its last use" do
        purchases = double("order_purchases", successful: [])
        allow(purchases).to receive(:each).and_return([])
        order = double("order", persisted?: true, purchases:, send_charge_receipts: nil)
        stale = [{
          code: "SAVE",
          products: {
            product_1.unique_permalink => {
              type: "fixed",
              cents: 0,
              once_per_cart: true,
              once_per_cart_id: "offer-code-1",
            },
          },
        }]
        create_service = instance_double(
          Order::CreateService,
          perform: [order, { "unique-id-0" => { success: false } }, stale]
        )
        charge_service = instance_double(Order::ChargeService, perform: {})
        discount_service = instance_double(
          OfferCodeDiscountComputingService,
          process: { products_data: {}, error_code: :sold_out }
        )

        allow(Order::CreateService).to receive(:new).and_return(create_service)
        allow(Order::ChargeService).to receive(:new).and_return(charge_service)
        allow(Order::OfferCodeRecoveryService).to receive(:for_order).with(order).and_return([])
        allow(OfferCodeDiscountComputingService).to receive(:new).and_return(discount_service)

        post :create, params: { line_items: multiple_purchase_line_items }

        expect(response.parsed_body["offer_codes"]).to eq([])
      end

      it "keeps a once-per-cart retry code until SCA resolves its active reservation",
         vcr: { cassette_name: "OrdersController/POST_create/multiple_purchases/doesn_t_allow_it_to_go_through_if_the_guid_is_blank" } do
        # The once-per-cart allocation breaks ties by permalink; pin them so product_1's line wins.
        product_1.update_column(:unique_permalink, "a_product")
        product_2.update_column(:unique_permalink, "b_product")
        offer_code = create(
          :offer_code,
          user: product_1.user,
          products: [product_1, product_2],
          amount_cents: 100,
          max_purchase_count: 1,
          once_per_cart: true
        )
        product_2.update!(max_purchase_count: 1)
        request_params = multiple_purchase_params.deep_dup
        request_params[:line_items].first.merge!(
          discount_code: offer_code.code,
          price_cents: product_1.price_cents,
          perceived_price_cents: product_1.price_cents - offer_code.amount_cents
        )
        request_params[:line_items].second.merge!(
          discount_code: offer_code.code,
          price_cents: product_2.price_cents * 2,
          perceived_price_cents: product_2.price_cents * 2,
          quantity: 2
        )
        charge_service = instance_double(
          Order::ChargeService,
          perform: { "unique-id-0" => { success: true, requires_card_action: true } }
        )

        allow(Order::ChargeService).to receive(:new).and_return(charge_service)

        post :create, params: request_params

        expect(response.parsed_body["offer_codes"]).to contain_exactly(
          hash_including(
            "code" => offer_code.code,
            "products" => hash_including(product_2.unique_permalink)
          )
        )
      end

      describe "single item purchases that require SCA" do
        let(:price) { 10_00 }
        let(:multiple_purchase_params_with_sca) do
          common_purchase_params_with_sca.merge(
            line_items: [{
              uid: "unique-uid-0",
              permalink: product.unique_permalink,
              perceived_price_cents: price,
              quantity: 1,
            }]
          )
        end

        describe "preorder" do
          let(:product) { create(:product, price_cents: price, is_in_preorder_state: true) }
          let!(:preorder_product) { create(:preorder_link, link: product) }

          before do
            allow_any_instance_of(StripeSetupIntent).to receive(:requires_action?).and_return(true)
          end

          it "creates an in_progress purchase and preorder and renders a proper response" do
            expect do
              expect do
                expect do
                  multiple_purchase_params_with_sca[:line_items][0].merge!(is_preorder: "true")
                  post :create, params: multiple_purchase_params_with_sca

                  expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(Purchase.last.id)

                  expect(response.parsed_body["success"]).to be(true)
                  expect(response.parsed_body["line_items"]["unique-uid-0"]["success"]).to be(true)
                  expect(response.parsed_body["line_items"]["unique-uid-0"]["requires_card_setup"]).to be(true)
                  expect(response.parsed_body["line_items"]["unique-uid-0"]["client_secret"]).to be_present
                  expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
                end.to change(Purchase.in_progress, :count).by(1)
              end.to change(Preorder.in_progress, :count).by(1)
            end.to change(Order, :count).by(1)

            expect(Order.last.purchases.count).to eq(1)
            expect(Order.last.purchases.to_a).to eq([Purchase.in_progress.last])
            expect(Order.last.charges.count).to eq(1)
          end
        end

        describe "classic product" do
          let(:product) { create(:product, price_cents: price) }

          before do
            allow_any_instance_of(StripeChargeIntent).to receive(:requires_action?).and_return(true)
          end

          it "creates an in_progress purchase and renders a proper response" do
            expect do
              expect do
                post :create, params: multiple_purchase_params_with_sca

                expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(Purchase.last.id)

                expect(response.parsed_body["success"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["success"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["requires_card_action"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["client_secret"]).to be_present
                expect(Order.find_by_secure_external_id(response.parsed_body["line_items"]["unique-uid-0"]["order"]["id"], scope: "confirm")).to eq(Order.last)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["order"]["stripe_connect_account_id"]).to be_nil
                expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
              end.to change(Purchase.in_progress, :count).by(1)
            end.to change(Order, :count).by(1)

            expect(Order.last.purchases.count).to eq(1)
            expect(Order.last.purchases.to_a).to eq([Purchase.in_progress.last])
          end

          it "creates an in_progress purchase and renders a proper response for stripe connect account" do
            allow_any_instance_of(User).to receive(:check_merchant_account_is_linked).and_return(true)
            create(:merchant_account_stripe_connect, charge_processor_merchant_id: "acct_1SOb0DEwFhlcVS6d", user: product.user)

            expect do
              expect do
                post :create, params: multiple_purchase_params_with_sca

                expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(Purchase.last.id)

                expect(response.parsed_body["success"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["success"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["requires_card_action"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["client_secret"]).to be_present
                expect(Order.find_by_secure_external_id(response.parsed_body["line_items"]["unique-uid-0"]["order"]["id"], scope: "confirm")).to eq(Order.last)
                expect(response.parsed_body["line_items"]["unique-uid-0"]["order"]["stripe_connect_account_id"]).to eq("acct_1SOb0DEwFhlcVS6d")
                expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
              end.to change(Purchase.in_progress, :count).by(1)
            end.to change(Order, :count).by(1)

            expect(Order.last.purchases.count).to eq(1)
            expect(Order.last.purchases.to_a).to eq([Purchase.in_progress.last])
          end
        end

        describe "membership" do
          let(:product) { create(:subscription_product, price_cents: price) }

          before do
            allow_any_instance_of(StripeChargeIntent).to receive(:requires_action?).and_return(true)
          end

          it "creates an in_progress purchase and renders a proper response" do
            expect do
              expect do
                expect do
                  post :create, params: multiple_purchase_params_with_sca

                  expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(Purchase.last.id)

                  expect(response.parsed_body["success"]).to be(true)
                  expect(response.parsed_body["line_items"]["unique-uid-0"]["success"]).to be(true)
                  expect(response.parsed_body["line_items"]["unique-uid-0"]["requires_card_action"]).to be(true)
                  expect(response.parsed_body["line_items"]["unique-uid-0"]["client_secret"]).to be_present
                  expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)
                end.to change(Purchase.in_progress, :count).by(1)
              end.not_to change(Subscription, :count)
            end.to change(Order, :count).by(1)

            expect(Order.last.purchases.count).to eq(1)
            expect(Order.last.purchases.to_a).to eq([Purchase.in_progress.last])
          end
        end
      end

      it "filters sensitive parameters" do
        sensitive_params = %i[password cc_number number expiry_date cc_expiry cvc account_number account_number_repeated passphrase chargeable]
        received_params = nil
        multiple_purchase_params.merge!(sensitive_params.reduce({}) do |h, key|
          h.merge(key => (0...50).map { ("a".."z").to_a[rand(26)] })
        end)
        expect(Rails.logger).to receive(:info).at_least(3).times do |e|
          received_params = eval(e.gsub(/Parameters:/, "").strip).symbolize_keys if e.include?("Parameters")
        end

        run_with_log_level(Logger::INFO) do
          post(:create, params: multiple_purchase_params)
        end

        sensitive_params.each { |key| expect(received_params[key]).to eq("[FILTERED]") }
      end

      describe "allow user to test buying their own links" do
        before do
          @user = create(:user)
          sign_in(@user)
          @product = create(:product, user: @user)
          @redirect = create(:url_redirect, link: @product)
          @variant = create(:variant, name: "blue", variant_category: create(:variant_category, link: @product))
          @variant2 = create(:variant, name: "small", variant_category: create(:variant_category, link: @product))

          multiple_purchase_params[:line_items] = [{
            uid: "unique-uid-0",
            permalink: @product.unique_permalink,
            perceived_price_cents: @product.price_cents,
            variants: [@variant.external_id, @variant2.external_id],
            quantity: 1
          }]
          multiple_purchase_params.merge!(
            email: "buyer@gumroad.com",
            full_name: "gumroad buyer",
            )
        end

        it "creates a test purchase" do
          expect do
            expect do
              post :create, params: multiple_purchase_params
              expect(response.parsed_body["line_items"]["unique-uid-0"]["success"]).to be true
              expect(response.parsed_body["can_buyer_sign_up"]).to eq(false)
            end.to change { Purchase.count }.by 1
          end.to change { Order.count }.by(1)
        end

        it "sends the notification webhook if user requested" do
          @user.update_attribute(:notification_endpoint, "http://example.com")
          post :create, params: multiple_purchase_params

          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, nil)
        end

        it "sends the correct receipt" do
          allow(UrlRedirect).to receive(:create!).and_return(@redirect)
          expect(CustomerMailer).not_to receive(:receipt)

          expect { post :create, params: multiple_purchase_params }.to change { Charge.count }.by(1)

          expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(Charge.last.id)
        end
      end

      it "doesn't allow it to go through if the guid is blank" do
        cookies[:_gumroad_guid] = ""
        expect do
          post :create, params: multiple_purchase_params
          expect(response.parsed_body["success"]).to be(false)
        end.not_to change(Purchase, :count)
      end

      describe "free downloads held by the product and ip_address block" do
        let(:free_product) { create(:product, user: seller_1, price_cents: 0) }
        let(:free_download_params) do
          {
            line_items: [{ uid: "free-download", permalink: free_product.unique_permalink, perceived_price_cents: "0", quantity: 1 }],
          }.merge(common_purchase_params_without_payment)
        end

        before do
          allow_any_instance_of(Link).to receive(:require_captcha?).and_return(false)
          PlatformBlock.add!(
            object_type: PlatformBlock::TYPES[:product_ip_address],
            object_value: "#{free_product.id}:#{request.remote_ip}",
            expires_in: 24.hours,
          )
        end

        it "tells a guest refused by the block that the seller's own sign-in lifts it, keeping the generic message" do
          expect do
            post :create, params: free_download_params
          end.not_to change(Purchase.successful, :count)

          line_item = response.parsed_body["line_items"]["free-download"]
          expect(line_item).to include(
            "success" => false,
            "error_message" => "The transaction could not complete.",
            "error_code" => PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT,
            "owner_sign_in_remedy" => true,
          )
        end

        it "sends the same response to a guest who types the seller's email, which discloses nothing" do
          post :create, params: free_download_params.merge(email: seller_1.email)

          line_item = response.parsed_body["line_items"]["free-download"]
          expect(line_item).to include("error_code" => PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT, "owner_sign_in_remedy" => true)
          expect(line_item["error_message"]).to eq("The transaction could not complete.")
        end

        it "sends the same response to a guest who types an existing non-seller account's email" do
          other_user = create(:user)

          post :create, params: free_download_params.merge(email: other_user.email)

          expect(Purchase.last.purchaser).to eq other_user
          line_item = response.parsed_body["line_items"]["free-download"]
          expect(line_item).to include(
            "success" => false,
            "error_message" => "The transaction could not complete.",
            "error_code" => PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT,
            "owner_sign_in_remedy" => true,
          )
        end

        it "sends the same response to a guest who types a fresh email" do
          post :create, params: free_download_params.merge(email: "fresh-guest@example.com")

          line_item = response.parsed_body["line_items"]["free-download"]
          expect(line_item).to include("error_code" => PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT, "owner_sign_in_remedy" => true)
          expect(line_item["error_message"]).to eq("The transaction could not complete.")
        end

        it "does not offer the remedy to a signed-in buyer who is not the seller" do
          sign_in create(:user)

          post :create, params: free_download_params

          line_item = response.parsed_body["line_items"]["free-download"]
          expect(line_item).to include(
            "success" => false,
            "error_message" => "The transaction could not complete.",
            "error_code" => PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT,
          )
          expect(line_item).not_to have_key("owner_sign_in_remedy")
        end

        it "lets the signed-in seller download their own product" do
          sign_in seller_1

          expect do
            post :create, params: free_download_params
          end.to change { free_product.sales.count }.by(1)

          expect(response.parsed_body["line_items"]["free-download"]).to include("success" => true)
          expect(free_product.sales.sole.purchaser).to eq seller_1
        end

        it "does not offer the remedy on a refusal unrelated to the block" do
          PlatformBlock.add!(object_type: PlatformBlock::TYPES[:email_domain], object_value: "gumroad.com")

          post :create, params: free_download_params.merge(email: "guest@gumroad.com")

          line_item = response.parsed_body["line_items"]["free-download"]
          expect(line_item).to include("success" => false, "error_code" => PurchaseErrorCode::BLOCKED_EMAIL_DOMAIN)
          expect(line_item).not_to have_key("owner_sign_in_remedy")
        end
      end

      describe "reCAPTCHA skipping behavior" do
        it "does not attempt to verify reCAPTCHA if all purchases are free and don't require captcha" do
          allow_any_instance_of(Link).to receive(:require_captcha?).and_return(false)

          product_1.update!(price_cents: 0)
          product_2.update!(price_cents: 0)

          multiple_purchase_params[:line_items][0][:perceived_price_cents] = "0"
          multiple_purchase_params[:line_items][1][:perceived_price_cents] = "0"

          expect_any_instance_of(OrdersController).to_not receive(:valid_recaptcha_response_and_hostname?)

          expect do
            post :create, params: multiple_purchase_params
          end.to change(Purchase.successful, :count).by(2)
        end

        it "does not attempt to verify reCAPTCHA when line_items are submitted as hash-like params" do
          allow_any_instance_of(Link).to receive(:require_captcha?).and_return(false)

          product_1.update!(price_cents: 0)
          product_2.update!(price_cents: 0)

          hash_params = multiple_purchase_params.dup
          hash_params[:line_items] = {
            "0" => { uid: "unique-id-0", permalink: product_1.unique_permalink, perceived_price_cents: "0", quantity: 1 },
            "1" => { uid: "unique-id-1", permalink: product_2.unique_permalink, perceived_price_cents: "0", quantity: 1 }
          }

          expect_any_instance_of(OrdersController).to_not receive(:valid_recaptcha_response_and_hostname?)

          expect do
            post :create, params: hash_params
          end.to change(Purchase.successful, :count).by(2)
        end

        it "still requires reCAPTCHA, without 500ing, when line_items is entirely absent from the request" do
          # GUMROAD-7B: a request with no :line_items key used to crash (#all? on a bare
          # ActionController::Parameters). A cartless request must not earn the free-cart
          # exemption either -- vacuous [].all? would skip reCAPTCHA for exactly the
          # bot/scanner traffic that omits line_items.
          expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

          expect do
            post :create, params: { email: "test@test.com", price: "100", product_permalink: product_1.unique_permalink }
          end.not_to raise_error

          expect(response.parsed_body["success"]).to be(false)
        end

        it "still requires reCAPTCHA, without 500ing, when a permalink arrives as a nested object" do
          # A forged form body with a nested permalink gives the free-cart exemption
          # an ActionController::Parameters to quote in Link.find_by, which raised
          # TypeError instead of failing the exemption.
          expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

          expect do
            post :create, params: { email: "test@test.com", line_items: [{ uid: "u0", permalink: { " " => "wescnu" }, perceived_price_cents: "0", quantity: 1 }] }
          end.not_to raise_error

          expect(response.parsed_body["success"]).to be(false)
        end

        it "still requires reCAPTCHA, without 500ing, when the email arrives as a nested object" do
          # The same forged shape on the top-level email: the affiliate lookup and the
          # sign-up check both used to hand the raw ActionController::Parameters to
          # ActiveRecord, which cannot quote it.
          expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

          expect do
            post :create, params: { email: { " " => "test@test.com" }, line_items: [{ uid: "u0", permalink: product_1.unique_permalink, perceived_price_cents: "0", quantity: 1 }] }
          end.not_to raise_error

          expect(response.parsed_body["success"]).to be(false)
        end

        it "ignores a line item's affiliate_id that arrives as a nested object" do
          # The affiliate lookup calls #to_i on the id; a forged nested affiliate_id has no
          # #to_i and used to raise NoMethodError instead of being ignored.
          product_1.update!(price_cents: 0)
          allow_any_instance_of(Link).to receive(:require_captcha?).and_return(false)

          expect do
            post :create, params: { email: "test@test.com", line_items: [{ uid: "u0", permalink: product_1.unique_permalink, perceived_price_cents: "0", quantity: 1, affiliate_id: { "a" => "1" } }] }
          end.to change(Purchase.successful, :count).by(1)
        end

        it "still requires reCAPTCHA, without 500ing, when a line item's permalink matches no product" do
          # The stale-checkout / deleted-product shape: a bogus permalink must fail the
          # free-cart exemption (not 500 on the nil deref, and not pass it -- a
          # `!product_link&.require_captcha?` would read `!nil` as captcha-free).
          expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

          expect do
            post :create, params: { email: "test@test.com", line_items: [{ uid: "u0", permalink: "no-such-permalink", perceived_price_cents: "0", quantity: 1 }] }
          end.not_to raise_error

          expect(response.parsed_body["success"]).to be(false)
        end

        it "verifies reCAPTCHA if any of the purchases require it" do
          allow_any_instance_of(Link).to receive(:require_captcha?).and_return(true)

          product_1.update!(price_cents: 0)
          product_2.update!(price_cents: 0)

          multiple_purchase_params[:line_items][0][:perceived_price_cents] = "0"
          multiple_purchase_params[:line_items][1][:perceived_price_cents] = "0"

          expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)

          expect do
            post :create, params: multiple_purchase_params
          end.to change(Purchase.successful, :count).by(2)
        end

        context "when payment is made using a wallet" do
          let(:payment_method) do
            payment_method = StripePaymentMethodHelper.success.to_stripejs_wallet_payment_method
            allow(Stripe::PaymentMethod).to receive(:retrieve).and_return(payment_method)
            payment_method
          end
          let(:payment_params) { { wallet_type: "apple_pay", stripe_payment_method_id: payment_method.id } }

          it "verifies reCAPTCHA for a wallet whose buyers type a card, such as Link" do
            expect(Stripe::PaymentMethod).not_to receive(:retrieve)
            expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

            post :create, params: multiple_purchase_params.merge(wallet_type: "link", stripe_payment_method_id: "pm_link")

            expect(response.parsed_body["success"]).to be false
          end

          it "does not attempt to verify reCAPTCHA if payment is made using a wallet" do
            expect_any_instance_of(OrdersController).to_not receive(:valid_recaptcha_response_and_hostname?)

            post :create, params: multiple_purchase_params
          end
        end
      end

      describe "reCAPTCHA pass from the card setup" do
        let(:pass) { CheckoutRecaptchaPass.issue(browser_guid: cookies[:_gumroad_guid], purpose: "checkout") }
        let(:failed_card_params) do
          multiple_purchase_params.except(:stripe_payment_method_id, :stripe_customer_id, :stripe_setup_intent_id)
            .merge(checkout_recaptcha_pass: pass.token, stripe_error: { type: "api_error", message: "Your card was declined.", code: "card_declined" })
        end

        it "accepts a pass that covers the submitted card without verifying a second CAPTCHA, once" do
          pass.spend_card_attempt("pm_setup")
          expect_any_instance_of(OrdersController).not_to receive(:valid_recaptcha_response_and_hostname?)
          order_params = multiple_purchase_params.merge(stripe_payment_method_id: "pm_setup", checkout_recaptcha_pass: pass.token)
          allow_any_instance_of(Order::CreateService).to receive(:perform).and_raise(ActionController::BadRequest)

          expect { post :create, params: order_params }.to raise_error(ActionController::BadRequest)
          post :create, params: order_params

          expect(response.parsed_body).to include("success" => false, "recaptcha_required" => true)
        end

        it "keeps the pass alive when the order only records a failed card" do
          pass.spend_card_attempt("pm_setup")
          expect_any_instance_of(OrdersController).not_to receive(:valid_recaptcha_response_and_hostname?)

          expect { post :create, params: failed_card_params }.to change(Purchase.failed, :count).by(2)
            .and change(Purchase.successful, :count).by(0)

          expect(CheckoutRecaptchaPass.find(pass.token, browser_guid: cookies[:_gumroad_guid], purpose: "checkout")).to be_present
        end

        it "spends the pass when an order with a failed card still delivers a free product" do
          allow_any_instance_of(Link).to receive(:require_captcha?).and_return(true)
          product_1.update!(price_cents: 0)
          multiple_purchase_params[:line_items][0][:perceived_price_cents] = "0"
          pass.spend_card_attempt("pm_setup")

          expect { post :create, params: failed_card_params }.to change(Purchase.successful, :count).by(1)
          expect { post :create, params: failed_card_params }.not_to change(Purchase, :count)

          expect(response.parsed_body).to include("success" => false, "recaptcha_required" => true)
        end

        it "refuses a pass for a card that was not set up under it" do
          pass.spend_card_attempt("pm_setup")

          expect do
            post :create, params: multiple_purchase_params.merge(stripe_payment_method_id: "pm_other", checkout_recaptcha_pass: pass.token)
          end.not_to change(Purchase, :count)

          expect(response.parsed_body).to include("success" => false, "recaptcha_required" => true)
        end

        it "does not accept a pass for a payment confirmed in the browser, even with a reported card error" do
          pass.spend_card_attempt("pm_setup")

          post :prepare, params: multiple_purchase_params.except(:stripe_payment_method_id)
            .merge(confirmation_token: "ctoken_test", checkout_recaptcha_pass: pass.token, stripe_error: { message: "Declined", code: "card_declined" })

          expect(response.parsed_body).to include("success" => false, "recaptcha_required" => true)
        end
      end

      describe "reCAPTCHA score-based cohort" do
        before do
          @buyer = create(:user)
          sign_in @buyer
          allow(GlobalConfig).to receive(:get).and_call_original
          allow(GlobalConfig).to receive(:get).with("RECAPTCHA_MONEY_SCORE_SITE_KEY").and_return("money_score_site_key")
        end

        it "verifies against the score key and surface for a buyer in the cohort" do
          Feature.activate_user(:recaptcha_score_checkout, @buyer)

          expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
            .with(site_key: "money_score_site_key", surface: :checkout_score).and_return(true)

          post :create, params: multiple_purchase_params
        end

        it "verifies against the challenge key and surface for a buyer not in the cohort" do
          expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
            .with(site_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"), surface: :checkout).and_return(true)

          post :create, params: multiple_purchase_params
        end

        # A score key never renders a challenge, so a buyer it scores as risky used to have no way
        # to prove otherwise — the largest production bucket sat one notch under the bar
        # (gumroad-private#1590). The recourse is a retry against the challenge key.
        describe "challenge fallback" do
          before { Feature.activate_user(:recaptcha_score_checkout, @buyer) }

          # The concern's own spec covers when this is set; here it stands in for a real score-only
          # refusal so the controller's composition is what gets exercised.
          def refuse_on_score_only
            allow_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?) do |controller, **|
              controller.instance_variable_set(:@recaptcha_failed_on_score_only, true)
              false
            end
          end

          # Stands in for the refusal that would have issued the offer, so examples about redeeming
          # one do not depend on the example that earns it.
          def issue_offer
            "an-offer".tap { |offer| $redis.set(RedisKey.recaptcha_challenge_offer(offer), "1") }
          end

          it "offers a challenge retry alongside the low-score message when the score alone refused the order" do
            refuse_on_score_only

            expect do
              post :create, params: multiple_purchase_params
            end.not_to change(Purchase, :count)

            expect(response.parsed_body["success"]).to eq false
            expect(response.parsed_body["error_message"]).to eq ValidateRecaptcha::CAPTCHA_LOW_SCORE_MESSAGE
            offer = response.parsed_body["recaptcha_challenge_offer"]
            expect(offer).to be_present
            expect($redis.ttl(RedisKey.recaptcha_challenge_offer(offer))).to be_between(1, 15.minutes.to_i)
          end

          it "verifies a challenge-fallback token against the challenge key on the unscored checkout surface" do
            offer = issue_offer
            expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
              .with(site_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"), surface: :checkout).and_return(true)

            expect do
              post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: offer)
            end.to change(Purchase, :count).by(2)

            expect(response.parsed_body["success"]).to eq true
          end

          # A browser keeps no Gumroad cookie for a checkout in a frame on another site, so there
          # each request comes with a new browser id.
          it "honours the offer when the retry comes with another browser id" do
            allow_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?) do |controller, surface:, **|
              controller.instance_variable_set(:@recaptcha_failed_on_score_only, surface == :checkout_score)
              surface == :checkout
            end
            post :create, params: multiple_purchase_params
            offer = response.parsed_body["recaptcha_challenge_offer"]

            cookies[:_gumroad_guid] = SecureRandom.uuid
            post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: offer)

            expect(response.parsed_body["success"]).to eq true
          end

          it "refuses the order with the generic message when the challenge token is invalid" do
            offer = issue_offer
            allow_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

            expect do
              post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: offer)
            end.not_to change(Purchase, :count)

            expect(response.parsed_body["error_message"]).to eq ValidateRecaptcha::CAPTCHA_FAILURE_MESSAGE
            expect(response.parsed_body["recaptcha_challenge_offer"]).to be_nil
          end

          # Terminal after one retry even if :checkout ever gets a score threshold of its own —
          # otherwise the client and server could hand the same refusal back and forth.
          it "does not offer the fallback a second time to a request that already carried the marker" do
            offer = issue_offer
            refuse_on_score_only

            post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: offer)

            expect(response.parsed_body["success"]).to eq false
            expect(response.parsed_body["recaptcha_challenge_offer"]).to be_nil
          end

          # Verifying a token against a blank key errors out to the infrastructure-error path, and
          # that path fails OPEN for :checkout — so an unconfigured challenge key must not turn the
          # offer into a way around the score check.
          it "ignores the marker when the challenge key is not configured" do
            offer = issue_offer
            allow(GlobalConfig).to receive(:get).with("RECAPTCHA_MONEY_SITE_KEY").and_return(nil)

            expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
              .with(site_key: "money_score_site_key", surface: :checkout_score).and_return(true)

            post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: offer)
          end

          # Advertising the fallback without a key to render the challenge with would hand the
          # client an offer and a null challenge key — a dead end dressed up as recourse.
          it "does not offer the fallback when the challenge key is not configured" do
            allow(GlobalConfig).to receive(:get).with("RECAPTCHA_MONEY_SITE_KEY").and_return(nil)
            refuse_on_score_only

            post :create, params: multiple_purchase_params

            expect(response.parsed_body["success"]).to eq false
            expect(response.parsed_body["recaptcha_challenge_offer"]).to be_nil
          end

          # :checkout carries no score threshold, so an unearned offer is a way to opt out of the
          # score gate entirely on the first attempt.
          it "ignores a marker the server never offered and still verifies against the score key" do
            issue_offer
            expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
              .with(site_key: "money_score_site_key", surface: :checkout_score).and_return(true)

            post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: "another-offer")
          end

          it "spends the offer, so a replayed marker falls back to the score key" do
            offer = issue_offer

            expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
              .with(site_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"), surface: :checkout).and_return(true)
            post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: offer)

            expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
              .with(site_key: "money_score_site_key", surface: :checkout_score).and_return(true)
            post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: offer)
          end

          it "keeps verifying against the score key when no marker is sent" do
            issue_offer
            expect_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?)
              .with(site_key: "money_score_site_key", surface: :checkout_score).and_return(true)

            post :create, params: multiple_purchase_params.merge(recaptcha_challenge_offer: nil)
          end
        end

        # A buyer outside the cohort already checks out against the challenge key, so there is
        # nothing to fall back to. The score-only marker is set here deliberately: without it the
        # example passes whether or not the cohort is checked at all.
        it "does not offer a challenge retry to a buyer outside the cohort" do
          allow_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?) do |controller, **|
            controller.instance_variable_set(:@recaptcha_failed_on_score_only, true)
            false
          end

          post :create, params: multiple_purchase_params

          expect(response.parsed_body["recaptcha_challenge_offer"]).to be_nil
        end
      end

      it "doesn't allow purchasing if reCAPTCHA verification fails" do
        allow_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

        expect do
          expect do
            post :create, params: multiple_purchase_params
          end.not_to change(Purchase, :count)
        end.not_to change(Purchase, :count)

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to eq false
        expect(response.parsed_body["error_message"]).to eq ValidateRecaptcha::CAPTCHA_FAILURE_MESSAGE
        expect(response.parsed_body["can_buyer_sign_up"]).to be_nil
      end

      it "allows purchasing if reCAPTCHA verification succeeds" do
        allow_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)

        expect do
          post :create, params: multiple_purchase_params
        end.to change(Purchase, :count).by(2)
      end

      it "saves the user's locale in json_data" do
        expect do
          post :create, params: multiple_purchase_params.merge(locale: "de")
        end.to change(Purchase.successful, :count).by(2)

        expect(Purchase.second_to_last.locale).to eq "de"
        expect(Purchase.last.locale).to eq "de"
      end

      it "does not expire the product action cache" do
        Rails.cache.write("views/#{product_1.unique_permalink}_en.html", "<html>hello</html>")
        post :create, params: multiple_purchase_params
        expect(Rails.cache.read("views/#{product_1.unique_permalink}_en.html")).to_not be(nil)
      end

      describe "purchase with variants" do
        let(:category) { create(:variant_category, title: "sizes", link: product_2) }
        let(:variant) { create(:variant, name: "small", max_purchase_count: 2, variant_category: category) }

        context "when variant is sold out" do
          before do
            2.times { |i| create(:purchase, link: product_2, email: "test+#{i}@gumroad.com", variant_attributes: [variant]) }
          end

          it "blocks the purchase if the variant is sold out" do
            multiple_purchase_params[:line_items][1][:variants] = [variant.external_id]

            post :create, params: multiple_purchase_params

            expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
            expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
            expect(response.parsed_body["line_items"]["unique-id-1"]["error_message"]).to eq "Sold out, please go back and pick another option."
          end
        end

        context "when variant is available" do
          it "allows the purchase" do
            multiple_purchase_params[:line_items][1][:variants] = [variant.external_id]

            expect do
              post :create, params: multiple_purchase_params
            end.to change(Purchase.successful, :count).by(2)
          end
        end

        describe "multi-quanity" do
          it "allows a multi-quantity purchase" do
            multiple_purchase_params[:line_items][1].merge!(
              variants: [variant.external_id],
              perceived_price_cents: product_2.price_cents * 2,
              quantity: 2
            )

            expect do
              post :create, params: multiple_purchase_params
            end.to change(Purchase.successful, :count).by(2)
          end

          it "does not allow a multi-quantity purchase if the quantity exceeds the variant availability" do
            multiple_purchase_params[:line_items][1].merge!(
              variants: [variant.external_id],
              perceived_price_cents: product_2.price_cents * 4,
              quantity: 4
            )

            expect do
              post :create, params: multiple_purchase_params
            end.to change(Purchase, :count).by(2)

            expect(Purchase.second_to_last.purchase_state).to eq("successful")

            expect(Purchase.last.purchase_state).to eq("failed")
            expect(Purchase.last.error_code).to eq "exceeding_variant_quantity"
          end
        end

        describe "physical product with skus" do
          let(:product_2) { create(:physical_product, price_cents: price_2) }

          it "adds the default sku to the purchase and allow the purchase" do
            post :create, params: multiple_purchase_params

            expect(Purchase.last.variant_attributes.count).to eq(1)
            expect(Purchase.last.variant_attributes).to eq(product_2.skus.is_default_sku)
          end

          it "does not add the default sku to the purchase if one exists" do
            Product::SkusUpdaterService.new(product: product_2).perform
            sku = Sku.last
            multiple_purchase_params[:line_items][1][:variants] = { "0" => sku.external_id }

            post :create, params: multiple_purchase_params

            expect(Purchase.last.variant_attributes.count).to eq(1)
            expect(Purchase.last.variant_attributes.first).to eq(sku)
          end
        end

        describe "variants with price_difference_cents" do
          let(:variant) { create(:variant, name: "small", price_difference_cents: 200, max_purchase_count: 2, variant_category: category) }

          describe "fixed price" do
            context "when perceived_price_cents is incorrect" do
              it "rejects the purchase" do
                multiple_purchase_params[:line_items][1][:variants] = [variant.external_id]
                post :create, params: multiple_purchase_params

                expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
                expect(response.parsed_body["line_items"]["unique-id-1"]["error_code"]).to eq("perceived_price_cents_not_matching")
              end
            end

            describe "perceived_price_cents is correct" do
              it "allows the purchase" do
                multiple_purchase_params[:line_items][1].merge!(
                  variants: [variant.external_id],
                  perceived_price_cents: price_2 + 200
                )
                expect do
                  post :create, params: multiple_purchase_params
                end.to change(Purchase.successful, :count).by(2)
              end
            end
          end

          describe "variable pricing" do
            before do
              product_2.update(price_range: "3+")
            end

            it "rejects purchase if range is not great enough" do
              multiple_purchase_params[:line_items][1].merge!(
                variants: [variant.external_id],
                price_range: 3,
                perceived_price_cents: 3
              )

              post :create, params: multiple_purchase_params
              expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
              expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
              expect(response.parsed_body["line_items"]["unique-id-1"]["error_code"]).to eq("contribution_too_low")
            end

            it "allows purchase if price_range sufficient" do
              multiple_purchase_params[:line_items][1].merge!(
                variants: [variant.external_id],
                price_range: 6,
                perceived_price_cents: 5_00
              )

              expect do
                post :create, params: multiple_purchase_params
              end.to change(Purchase.successful, :count).by(2)
            end

            describe "multiple quantity" do
              it "rejects purchase if range is not great enough" do
                multiple_purchase_params[:line_items][1].merge!(
                  variants: [variant.external_id],
                  quantity: 2,
                  price_range: 3,
                  perceived_price_cents: 3
                )

                post :create, params: multiple_purchase_params
                expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(true)
                expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
                expect(response.parsed_body["line_items"]["unique-id-1"]["error_code"]).to eq("contribution_too_low")
              end

              it "allows purchase if price_range sufficient" do
                multiple_purchase_params[:line_items][1].merge!(
                  variants: [variant.external_id],
                  quantity: 2,
                  price_range: 12,
                  perceived_price_cents: 12_00
                )

                expect do
                  post :create, params: multiple_purchase_params
                  expect(response.parsed_body["line_items"]["unique-id-1"]["non_formatted_price"]).to eq(1200)
                end.to change(Purchase.successful, :count).by(2)
              end
            end
          end
        end
      end

      it "does not add the purchases made into the session anymore" do
        post :create, params: multiple_purchase_params
        expect(session["purchased_links"]).to be(nil)
      end

      describe "custom fields" do
        let(:country_field) { create(:custom_field, name: "country", required: true) }
        let(:zip_field) { create(:custom_field, name: "zip", required: false) }
        let(:checkbox_field) { create(:custom_field, name: "Brazilian", type: CustomField::TYPE_CHECKBOX, required: false) }

        before { product_2.custom_fields << [country_field, zip_field, checkbox_field] }

        it "fails the purchase if required custom fields are not filled in" do
          expect { post :create, params: multiple_purchase_params }.to change(Purchase, :count).by(1)

          expect(response).to be_successful
          expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to eq true
          expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to eq false
          expect(response.parsed_body["line_items"]["unique-id-1"]["error_message"]).to eq "Purchase custom fields is invalid"
        end

        it "adds custom fields to the purchase object" do
          multiple_purchase_params[:line_items][1][:custom_fields] = [{ id: country_field.external_id, value: "Brazil" }, { id: zip_field.external_id, value: "12356" }]
          post :create, params: multiple_purchase_params
          expect(Purchase.last.custom_fields).to eq(
            [
              { name: "country", value: "Brazil", type: CustomField::TYPE_TEXT },
              { name: "zip", value: "12356", type: CustomField::TYPE_TEXT },
              { name: "Brazilian", value: false, type: CustomField::TYPE_CHECKBOX }
            ]
          )
        end

        it "does not set custom fields that are not set on the product" do
          other_field = create(:custom_field)
          multiple_purchase_params[:line_items][1][:custom_fields] = [{ id: country_field.external_id, value: "Brazil" }, { id: zip_field.external_id, value: "12356" }, { id: other_field.external_id, value: "not-permitted" }]
          post :create, params: multiple_purchase_params
          expect(Purchase.last.custom_fields).to eq(
            [
              { name: "country", value: "Brazil", type: CustomField::TYPE_TEXT },
              { name: "zip", value: "12356", type: CustomField::TYPE_TEXT },
              { name: "Brazilian", value: false, type: CustomField::TYPE_CHECKBOX }
            ]
          )
        end

        context "for terms and checkbox fields" do
          let(:terms_field) { create(:custom_field, name: "https://example.com", type: "terms") }

          before { product_2.custom_fields << terms_field }

          it "transforms field values to boolean for terms" do
            multiple_purchase_params[:line_items][1][:custom_fields] = [{ id: country_field.external_id, value: "Brazil" }, { id: terms_field.external_id, value: true }]
            post :create, params: multiple_purchase_params
            expect(Purchase.last.custom_fields).to eq(
              [
                { name: "country", value: "Brazil", type: CustomField::TYPE_TEXT },
                { name: "Brazilian", value: false, type: CustomField::TYPE_CHECKBOX },
                { name: "https://example.com", value: true, type: CustomField::TYPE_TERMS }
              ]
            )
          end

          it "transforms field values to boolean for checkbox" do
            multiple_purchase_params[:line_items][1][:custom_fields] = [{ id: country_field.external_id, value: "Brazil" }, { id: terms_field.external_id, value: true }, { id: checkbox_field.external_id, value: true }]
            post :create, params: multiple_purchase_params
            expect(Purchase.last.custom_fields).to eq(
              [
                { name: "country", value: "Brazil", type: CustomField::TYPE_TEXT },
                { name: "Brazilian", value: true, type: CustomField::TYPE_CHECKBOX },
                { name: "https://example.com", value: true, type: CustomField::TYPE_TERMS }
              ]
            )
          end
        end

        describe "bundles" do
          let(:bundle_text_field) { create(:custom_field, name: "Text field") }
          let(:bundle_checkbox_field) { create(:custom_field, name: "Checkbox field", type: CustomField::TYPE_CHECKBOX) }
          let(:bundle_terms_field) { create(:custom_field, name: "https://example.com", type: CustomField::TYPE_TERMS) }

          let(:product_in_bundle) do
            create(
              :product,
              user: seller_1,
              custom_fields: [bundle_text_field, bundle_checkbox_field, bundle_terms_field]
            )
          end

          let(:product_2) do
            create(
             :product,
             :bundle,
             user: seller_1,
             bundle_products: [
               build(:bundle_product, product: product_in_bundle)
             ]
           )
          end
          let(:bundle_product) { product_2.bundle_products.first }

          it "sets the bundle custom fields" do
            multiple_purchase_params[:line_items][1][:custom_fields] = [
              { id: country_field.external_id, value: "UK" }
            ]
            multiple_purchase_params[:line_items][1][:bundle_products] = [
              {
                product_id: bundle_product.product.external_id,
                quantity: 1,
                custom_fields: [
                  { id: bundle_text_field.external_id, value: "Hi" },
                  { id: bundle_checkbox_field.external_id, value: true },
                  { id: bundle_terms_field.external_id, value: true }
                ]
              }
            ]
            post :create, params: multiple_purchase_params

            purchase = Purchase.is_bundle_purchase.last
            expect(purchase.purchase_custom_fields.size).to eq(2)
            expect(purchase.purchase_custom_fields.first).to have_attributes(name: "country", value: "UK", bundle_product: nil)
            expect(purchase.purchase_custom_fields.second).to have_attributes(name: "Brazilian", value: false, bundle_product: nil)
            product_purchase = purchase.product_purchases.sole
            expect(product_purchase.purchase_custom_fields.size).to eq(3)
            expect(product_purchase.purchase_custom_fields.first).to have_attributes(name: "Text field", value: "Hi", bundle_product: nil)
            expect(product_purchase.purchase_custom_fields.second).to have_attributes(name: "Checkbox field", value: true, bundle_product: nil)
            expect(product_purchase.purchase_custom_fields.third).to have_attributes(name: "https://example.com", value: true, bundle_product: nil)
          end
        end
      end

      describe "affiliates" do
        let(:price_1) { 10_00 }
        let(:affiliate_user) { create(:affiliate_user) }
        let(:direct_affiliate) { create(:direct_affiliate, affiliate_user:, seller: product_1.user, affiliate_basis_points: 1000, products: [product_1]) }

        before do
          cookies["#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{direct_affiliate.external_id}"] = Time.current.to_i
        end

        it "allows an affiliate purchase to go through and associates the purchase to the affiliate through AffiliateCredit" do
          expect do
            post :create, params: multiple_purchase_params
          end.to change(Purchase.successful, :count).by(2)

          purchase_1 = Purchase.second_to_last
          expect(purchase_1.affiliate_credit_cents).to eq(79)
          expect(purchase_1.affiliate).to eq(direct_affiliate)
          expect(purchase_1.affiliate_credit.affiliate).to eq(direct_affiliate)
          expect(product_1.user.unpaid_balance_cents).to eq(1503) # 712 (price - fee - affiliate) + 791 (price - fee)
          expect(affiliate_user.unpaid_balance_cents).to eq(79)

          purchase_2 = Purchase.last
          expect(purchase_2.affiliate_credit_cents).to eq(0)
          expect(purchase_2.affiliate).to be_nil
          expect(purchase_2.affiliate_credit).to be_nil
          expect(product_2.user.unpaid_balance_cents).to eq(1503) # product 1 and 2 sellers are same
        end

        it "completes the order with no affiliate when a cookie names a collaborator" do
          # The outer before sets the direct affiliate's cookie too; this example is about the
          # collaborator cookie alone.
          cookies.delete("#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{direct_affiliate.external_id}")
          collaborator = create(:collaborator, seller: product_1.user)
          cookies["#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{collaborator.external_id}"] = Time.current.to_i + 10

          expect do
            post :create, params: multiple_purchase_params
          end.to change(Purchase.successful, :count).by(2)

          purchase_1 = Purchase.second_to_last
          expect(purchase_1.affiliate).to be_nil
          expect(purchase_1.affiliate_credit_cents).to eq(0)
        end

        context "when multiple affiliates have referred the buyer" do
          let(:affiliate_user_1) { create(:affiliate_user) }
          let(:affiliate_user_2) { create(:affiliate_user) }
          let(:direct_affiliate_1) { create(:direct_affiliate, affiliate_user: affiliate_user_1, seller: product_1.user, affiliate_basis_points: 1500, products: [product_1]) }
          let(:direct_affiliate_2) { create(:direct_affiliate, affiliate_user: affiliate_user_2, seller: product_1.user, affiliate_basis_points: 1500, products: [product_1]) }

          before do
            cookies["#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{direct_affiliate_2.external_id}"] = Time.current.to_i
            cookies["#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{direct_affiliate_1.external_id}"] = Time.current.to_i + 10

            affiliate_user_1.flag_for_fraud!(author_id: User.last.id)
            affiliate_user_1.suspend_for_fraud!(author_id: User.last.id)
            affiliate_user_2.flag_for_tos_violation!(author_id: User.last.id, product_id: Link.last.id)
            affiliate_user_2.suspend_for_tos_violation!(author_id: User.last.id)
          end

          it "gives credit to the last non-suspended affiliate that referred the buyer" do
            post :create, params: multiple_purchase_params

            affiliate_purchase = Purchase.second_to_last
            expect(affiliate_purchase.affiliate).to eq(direct_affiliate) # affiliate_1 & affiliate_2 are suspended
            expect(affiliate_purchase.affiliate_credit_cents).to eq(79)
            expect(affiliate_purchase.affiliate_credit.affiliate).to eq(direct_affiliate)
            expect(product_1.user.unpaid_balance_cents).to eq(1503)
            expect(direct_affiliate.affiliate_user.unpaid_balance_cents).to eq(79)
          end

          it "credits a direct affiliate if a cookie is set for a different product by that seller" do
            direct_affiliate.products = [create(:product, user: product_1.user)]
            create(:product_affiliate, affiliate: direct_affiliate, product: product_1, affiliate_basis_points: 20_00)

            post :create, params: multiple_purchase_params

            affiliate_purchase = Purchase.second_to_last
            expect(affiliate_purchase.affiliate).to eq(direct_affiliate) # affiliate_1 & affiliate_2 are suspended
            expect(affiliate_purchase.affiliate_credit_cents).to eq(158)
            expect(affiliate_purchase.affiliate_credit.affiliate).to eq(direct_affiliate)
            expect(product_1.user.unpaid_balance_cents).to eq(1424)
            expect(direct_affiliate.affiliate_user.unpaid_balance_cents).to eq(158)
          end

          it "does not credit the affiliate if a cookie is set for a product by a different seller" do
            other_product = create(:product)
            direct_affiliate.update!(seller_id: other_product.user_id)
            direct_affiliate.products = [other_product]
            create(:direct_affiliate, affiliate_user:, seller: product_1.user, affiliate_basis_points: 2000, products: [product_1])

            post :create, params: multiple_purchase_params

            affiliate_purchase = Purchase.second_to_last
            expect(affiliate_purchase.affiliate).to be_nil
          end

          it "credits the direct affiliate over the global affiliate if both exist" do
            product = create(:product, :recommendable)
            global_affiliate = affiliate_user.global_affiliate
            product_affiliate = create(:direct_affiliate, affiliate_user:, seller: product.user, affiliate_basis_points: 2000, products: [product])

            cookies["#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{global_affiliate.external_id}"] = Time.current.to_i

            params = multiple_purchase_params
            params[:line_items][0][:permalink] = product.unique_permalink
            params[:line_items][0][:perceived_price_cents] = product.price_cents

            post(:create, params:)

            affiliate_purchase = Purchase.second_to_last
            expect(affiliate_purchase.affiliate).to eq(product_affiliate)
          end

          it "does not credit a global affiliate that does not have a cookie set, even if another cookie is set for that seller's products" do
            product = create(:product, :recommendable)
            product_affiliate = create(:direct_affiliate, affiliate_user:, seller: product.user, affiliate_basis_points: 2000, products: [create(:product, :recommendable, user: product.user)])

            cookies["#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{product_affiliate.external_id}"] = Time.current.to_i

            params = multiple_purchase_params
            params[:line_items][0][:permalink] = product.unique_permalink
            params[:line_items][0][:perceived_price_cents] = product.price_cents

            post(:create, params:)

            affiliate_purchase = Purchase.second_to_last
            expect(affiliate_purchase.affiliate).to be_nil
          end

          it "does not credit a global affiliate that makes the purchase themself (to fraudently obtain a discount)" do
            common_purchase_params[:email] = affiliate_user.email
            product = create(:product, :recommendable)
            global_affiliate = affiliate_user.global_affiliate

            params = multiple_purchase_params
            params[:line_items][0][:permalink] = product.unique_permalink
            params[:line_items][0][:affiliate_id] = global_affiliate.external_id_numeric
            params[:line_items][0][:perceived_price_cents] = product.price_cents

            post(:create, params:)

            affiliate_purchase = Purchase.second_to_last
            expect(affiliate_purchase.affiliate).to be_nil
          end

          it "does not set the (externally supplied) `affiliate_id` for an ineligible affiliate purchase" do
            product = create(:product)
            affiliate = affiliate_user.global_affiliate

            params = multiple_purchase_params
            params[:line_items][0][:permalink] = product.unique_permalink
            params[:line_items][0][:affiliate_id] = affiliate.external_id_numeric
            params[:line_items][0][:perceived_price_cents] = product.price_cents

            post(:create, params:)

            purchase = Purchase.second_to_last
            expect(purchase.affiliate_id).to be_nil
          end
        end

        describe "recommended product" do
          before do
            multiple_purchase_params[:line_items][0].merge!(was_product_recommended: true, recommended_by: "discover")
            multiple_purchase_params[:line_items][1].merge!(was_product_recommended: true, recommended_by: "discover")
            allow_any_instance_of(Link).to receive(:recommendable?).and_return(true)
          end

          it "allows the purchase to go through as a recommended product purchase, not associated with an affiliate" do
            post :create, params: multiple_purchase_params

            purchase_1 = Purchase.second_to_last
            expect(purchase_1.was_product_recommended).to eq(true)
            expect(purchase_1.affiliate_credit_cents).to eq(0)
            expect(purchase_1.affiliate).to be_nil
            expect(purchase_1.affiliate_credit).to be_nil
            expect(purchase_1.fee_cents).to eq(300)
            expect(product_1.user.unpaid_balance_cents).to eq(1400)

            purchase_2 = Purchase.last
            expect(purchase_2.was_product_recommended).to eq(true)
            expect(purchase_2.affiliate_credit_cents).to eq(0)
            expect(purchase_2.affiliate).to be_nil
            expect(purchase_2.affiliate_credit).to be_nil
            expect(purchase_2.fee_cents).to eq(300)
            expect(product_2.user.unpaid_balance_cents).to eq(1400)
          end
        end

        context "when 'affiliate_id' is passed in as a request parameter" do
          before(:each) do
            multiple_purchase_params[:line_items][0][:affiliate_id] = direct_affiliate.external_id_numeric
            multiple_purchase_params[:line_items][1][:affiliate_id] = direct_affiliate.external_id_numeric
          end

          context "when a matching affiliate cookie exists" do
            it "doesn't make use of 'affiliate_id' from params" do
              expect(controller).not_to receive(:affiliate_from_params).with(product_1, anything)

              expect do
                post :create, params: multiple_purchase_params
              end.to change { Purchase.successful.count }.by(2)

              affiliate_purchase = Purchase.second_to_last
              expect(affiliate_purchase.affiliate_credit_cents).to eq(79)
              expect(affiliate_purchase.affiliate).to eq(direct_affiliate)
            end
          end

          context "when a matching affiliate cookie doesn't exist" do
            before(:each) do
              cookies.delete "#{Affiliate::AFFILIATE_COOKIE_NAME_PREFIX}#{direct_affiliate.external_id}"
            end

            it "fetches affiliate using the 'affiliate_id' parameter" do
              expect(controller).to receive(:affiliate_from_params).with(product_1, anything).and_call_original
              allow(controller).to receive(:affiliate_from_params).with(product_2, anything).and_call_original

              expect do
                post :create, params: multiple_purchase_params
              end.to change { Purchase.successful.count }.by(2)

              affiliate_purchase = Purchase.second_to_last
              expect(affiliate_purchase.affiliate_credit_cents).to eq(79)
              expect(affiliate_purchase.affiliate).to eq(direct_affiliate)
            end

            context "when the 'affiliate_id' parameter doesn't match with the product's affiliates" do
              let(:another_direct_affiliate) { create(:direct_affiliate, affiliate_user:, affiliate_basis_points: 1500) }

              it "doesn't credit the affiliate commission" do
                multiple_purchase_params[:line_items][0][:affiliate_id] = another_direct_affiliate.external_id_numeric
                multiple_purchase_params[:line_items][1][:affiliate_id] = another_direct_affiliate.external_id_numeric

                expect(controller).to receive(:affiliate_from_params).with(product_1, anything).and_call_original
                allow(controller).to receive(:affiliate_from_params).with(product_2, anything).and_call_original

                expect do
                  post :create, params: multiple_purchase_params
                end.to change { Purchase.successful.count }.by(2)

                purchase = Purchase.last
                expect(purchase.affiliate_credit_cents).to eq(0)
                expect(purchase.affiliate).to be_nil
              end
            end
          end
        end
      end

      describe "test purchases" do
        before do
          sign_in product_2.user
        end

        it "creates a successful test purchase" do
          expect do
            expect do
              post :create, params: multiple_purchase_params
              expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(true)
              expect(response.parsed_body["line_items"]["unique-id-1"]["test"]).to be(true)
              expect(response.parsed_body["can_buyer_sign_up"]).to eq(false)
            end.to change(Purchase.test_successful, :count).by(2)
          end.to change(Order, :count).by(1)

          expect(Purchase.last.purchase_state).to eq "test_successful"
        end

        it "sends the ping webhook" do
          WebMock.stub_request(:post, "http://example.com").with(body: "https://news.ycombinator.com")
          product_1.user.update_attribute(:notification_endpoint, "http://example.com")
          product_2.user.update_attribute(:notification_endpoint, "http://example.com")

          post :create, params: multiple_purchase_params

          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.second_to_last.id, nil)
          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, nil)
        end

        it "sends the correct receipt" do
          redirect_1 = create(:url_redirect, link: product_1)
          redirect_2 = create(:url_redirect, link: product_2)

          allow(UrlRedirect).to receive(:create!).and_return(redirect_1)
          allow(UrlRedirect).to receive(:create!).and_return(redirect_2)

          expect(CustomerMailer).not_to receive(:receipt)

          expect { post :create, params: multiple_purchase_params }.to change { Charge.count }.by(1)

          expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(Charge.last.id)
        end

        describe "subscriptions" do
          let(:product_2) { create(:subscription_product) }

          it "creates a successful purchase" do
            price = product_2.prices.alive.first
            multiple_purchase_params[:line_items][1].merge!(
              price_id: price.external_id,
              perceived_price_cents: price.price_cents
            )
            expect do
              post :create, params: multiple_purchase_params
            end.to change { product_2.subscriptions.count }.by(1)
            expect(Subscription.last.original_purchase.purchase_state).to eq "test_successful"
          end
        end

        describe "preorder" do
          let(:product_2) { create(:product, price_cents: price_2, is_in_preorder_state: true) }

          before do
            create(:preorder_link, link: product_2)
          end

          it "creates a successful purchase" do
            multiple_purchase_params[:line_items][1][:is_preorder] = true
            expect do
              post :create, params: multiple_purchase_params
            end.to change(Preorder, :count).by(1)
            expect(Purchase.last.purchase_state).to eq "test_preorder_successful"
          end
        end
      end

      describe "preorders" do
        let(:product_1) { create(:product, price_cents: price_1, is_in_preorder_state: true) }
        let(:product_2) { create(:product, price_cents: price_2, is_in_preorder_state: true) }

        before do
          create(:preorder_link, link: product_1)
          create(:preorder_link, link: product_2)

          multiple_purchase_params[:line_items][0][:is_preorder] = true
          multiple_purchase_params[:line_items][1][:is_preorder] = true
        end

        describe "logged in" do
          describe "saved card" do
            let(:user) { create(:user) }

            before do
              sign_in user
            end

            it "assigns the new credit card to the logged in user" do
              post :create, params: multiple_purchase_params

              expect(response.parsed_body["can_buyer_sign_up"]).to eq(false)

              preorder = Preorder.last
              purchase = Purchase.last

              expect(preorder.state).to eq "authorization_successful"
              expect(preorder.authorization_purchase).to eq purchase
              expect(preorder.authorization_purchase.credit_card).to be_present
              expect(purchase.purchase_state).to eq "preorder_authorization_successful"
              expect(purchase.url_redirect).to_not be_present
              expect(purchase.purchaser).to eq user
              expect(user.reload.credit_card).to eq preorder.authorization_purchase.credit_card
              expect(product_2.user.balances.empty?).to be(true)
            end

            it "uses the buyer's existing credit card" do
              user.credit_card = create(:credit_card)
              user.save!
              post :create, params: multiple_purchase_params

              preorder = Preorder.last
              purchase = Purchase.last

              expect(preorder.state).to eq "authorization_successful"
              expect(preorder.authorization_purchase).to eq purchase
              expect(preorder.authorization_purchase.credit_card).to be_present
              expect(purchase.purchase_state).to eq "preorder_authorization_successful"
              expect(purchase.url_redirect).to_not be_present
              expect(purchase.purchaser).to eq user
              expect(user.reload.credit_card).to eq preorder.authorization_purchase.credit_card

              expect(product_2.user.balances.empty?).to be(true)
            end
          end
        end
      end

      describe "gift purchases" do
        before do
          multiple_purchase_params.merge!(
            is_gift: "true",
            giftee_email: "giftee@gumroad.com",
            gift_note: "Happy birthday!"
          )
        end

        it "creates the gift" do
          expect do
            expect do
              expect do
                expect(Purchase::CreateService).to receive(:new).with(
                  product: product_1,
                  params: hash_including(
                    gift: { gift_note: "Happy birthday!", giftee_email: "giftee@gumroad.com" },
                    is_gift: "true"
                  ),
                  buyer: anything,
                  manage_cookie_verifier: anything
                ).and_call_original
                expect(Purchase::CreateService).to receive(:new).with(
                  product: product_2,
                  params: hash_including(
                    gift: { gift_note: "Happy birthday!", giftee_email: "giftee@gumroad.com" },
                    is_gift: "true"
                  ),
                  buyer: anything,
                  manage_cookie_verifier: anything
                ).and_call_original

                post :create, params: multiple_purchase_params

                expect(response.parsed_body["can_buyer_sign_up"]).to eq(true)

                purchase_1 = Purchase.successful.first
                expect(purchase_1.is_gift_sender_purchase).to be(true)

                gift = purchase_1.gift_given
                expect(gift).to be_successful
                expect(gift.gift_note).to eq "Happy birthday!"
                expect(gift.giftee_email).to eq "giftee@gumroad.com"
                expect(gift.gifter_email).to eq "buyer@gumroad.com"

                giftee_purchase = gift.giftee_purchase
                expect(giftee_purchase.purchase_state).to eq "gift_receiver_purchase_successful"
                expect(giftee_purchase.is_gift_sender_purchase).to be false
                expect(giftee_purchase.is_gift_receiver_purchase).to be true
                expect(giftee_purchase.price_cents).to eq 0
                expect(giftee_purchase.total_transaction_cents).to eq 0
                expect(giftee_purchase.displayed_price_cents).to eq 0

                purchase_2 = Purchase.successful.last
                expect(purchase_2.is_gift_sender_purchase).to be(true)

                gift = purchase_2.gift_given
                expect(gift).to be_successful
                expect(gift.gift_note).to eq "Happy birthday!"
                expect(gift.giftee_email).to eq "giftee@gumroad.com"
                expect(gift.gifter_email).to eq "buyer@gumroad.com"

                giftee_purchase = gift.giftee_purchase
                expect(giftee_purchase.purchase_state).to eq "gift_receiver_purchase_successful"
                expect(giftee_purchase.is_gift_sender_purchase).to be false
                expect(giftee_purchase.is_gift_receiver_purchase).to be true
                expect(giftee_purchase.price_cents).to eq 0
                expect(giftee_purchase.total_transaction_cents).to eq 0
                expect(giftee_purchase.displayed_price_cents).to eq 0
              end.to change(Purchase.successful, :count).by(2)
            end.to change(Gift, :count).by(2)
          end.to change(Order, :count).by(1)

          expect(Order.last.purchases.count).to eq(2)
          expect(Order.last.purchases.successful.count).to eq(2)
        end

        it "does not allow sign-up when gifter already has an account set up" do
          create(:user, email: "buyer@gumroad.com")

          expect(Purchase::CreateService).to receive(:new).with(
            product: product_1,
            params: hash_including(
              gift: { gift_note: "Happy birthday!", giftee_email: "giftee@gumroad.com" },
              is_gift: "true"
            ),
            buyer: anything,
            manage_cookie_verifier: anything
          ).and_call_original
          expect(Purchase::CreateService).to receive(:new).with(
            product: product_2,
            params: hash_including(
              gift: { gift_note: "Happy birthday!", giftee_email: "giftee@gumroad.com" },
              is_gift: "true"
            ),
            buyer: anything,
            manage_cookie_verifier: anything
          ).and_call_original

          post :create, params: multiple_purchase_params

          expect(response.parsed_body["can_buyer_sign_up"]).to eq(false)
        end

        it "passes through giftee_id when provided instead of email" do
          user = create(:user, email: "sahil@gumroad.com")

          multiple_purchase_params.delete(:giftee_email)
          multiple_purchase_params.merge!(giftee_id: user.external_id)

          expect(Purchase::CreateService).to receive(:new).with(
            product: product_1,
            params: hash_including(
              gift: { gift_note: "Happy birthday!", giftee_id: user.external_id },
              is_gift: "true"
            ),
            buyer: anything,
            manage_cookie_verifier: anything
          ).and_call_original
          expect(Purchase::CreateService).to receive(:new).with(
            product: product_2,
            params: hash_including(
              gift: { gift_note: "Happy birthday!", giftee_id: user.external_id },
              is_gift: "true"
            ),
            buyer: anything,
            manage_cookie_verifier: anything
          ).and_call_original

          post :create, params: multiple_purchase_params
        end

        it "hides the gifter from the recipient when hide_gifter is set" do
          multiple_purchase_params.merge!(hide_gifter: true)

          post :create, params: multiple_purchase_params

          expect(Gift.successful.map(&:is_gifter_hidden).uniq).to eq([true])
        end
      end

      describe "saved cards" do
        let(:payment_params) { {} }
        let(:credit_card) { create(:credit_card) }
        let(:user) { create(:user, credit_card:) }

        before do
          sign_in user
        end

        it "allows the purchase with no cc creds" do
          expect do
            post :create, params: multiple_purchase_params
            expect(response.parsed_body["can_buyer_sign_up"]).to eq(false)
          end.to change(Purchase.successful, :count).by(2)
        end
      end

      it "stores the ip address of the client" do
        post :create, params: multiple_purchase_params
        expect(Purchase.last.ip_address).to_not be(nil)
      end

      describe "failed purchase" do
        let(:payment_params) { StripePaymentMethodHelper.decline.to_stripejs_params }

        it "does not error with empty card country string" do
          allow_any_instance_of(Purchase).to receive(:card_country).and_return("")

          expect do
            post :create, params: multiple_purchase_params
          end.to change(Purchase.failed, :count).by(2)

          expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(false)
          expect(response.parsed_body["line_items"]["unique-id-0"]["card_country"]).to be_nil
          expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
          expect(response.parsed_body["line_items"]["unique-id-1"]["card_country"]).to be_nil
        end
      end

      describe "successful purchase" do
        it "sets the proper payment attributes" do
          post :create, params: multiple_purchase_params

          purchase_1 = Purchase.second_to_last
          expect(purchase_1.purchase_state).to eq "successful"
          expect(purchase_1.card_country).to be_present
          expect(purchase_1.stripe_fingerprint).to be_present
          expect(purchase_1.succeeded_at).to be_present

          purchase_2 = Purchase.last
          expect(purchase_2.purchase_state).to eq "successful"
          expect(purchase_2.card_country).to be_present
          expect(purchase_2.stripe_fingerprint).to be_present
          expect(purchase_2.succeeded_at).to be_present
        end
      end

      describe "is_mobile" do
        it "sets to false if not mobile" do
          @request.user_agent = "Some Desktopish User Agent"
          post :create, params: multiple_purchase_params
          expect(Purchase.second_to_last.is_mobile).to be(false)
          expect(Purchase.last.is_mobile).to be(false)
        end

        it "sets to true if mobile" do
          @request.user_agent = "Some Mobile User Agent"
          post :create, params: multiple_purchase_params
          expect(Purchase.second_to_last.is_mobile).to be(true)
          expect(Purchase.last.is_mobile).to be(true)
        end
      end

      describe "url_parameters" do
        before do
          product_2.user.update!(notification_endpoint: "https://example.com")

          product_2.update!(custom_permalink: "test_custom_permalink", price_cents: 0)
          multiple_purchase_params[:url_parameters] = "{}"
        end

        context "when url_parameters is empty and referrer contains product URL with query string" do
          context "when query string param contains one value" do
            it "sets url_parameters from referrer" do
              multiple_purchase_params[:referrer] = short_link_url(product_2.custom_permalink, test: 1234, host: UrlService.domain_with_protocol)

              post :create, params: multiple_purchase_params

              expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, { "test" => "1234" })
            end
          end

          context "when query string param contains multiple values" do
            it "sets url_parameters from referrer with values in an array" do
              multiple_purchase_params[:referrer] = short_link_url(product_2.custom_permalink, host: UrlService.domain_with_protocol) + "?test=1234&test=5678"

              post :create, params: multiple_purchase_params

              expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, { "test" => ["1234", "5678"] })
            end
          end

          context "when product URL is a subdomain URL" do
            it "sets url_parameters from referrer" do
              multiple_purchase_params[:referrer] = "#{product_2.long_url}?test=1234"

              post :create, params: multiple_purchase_params

              expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, { "test" => "1234" })
            end
          end
        end

        context "when url_paramers is empty and referrer doesn't contain a valid product url" do
          it "doesn't set url_parameters from referrer" do
            multiple_purchase_params[:referrer] = short_link_url(product_2.custom_permalink, test: 1234, host: "example-invalid-domain.com")

            post :create, params: multiple_purchase_params

            expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, nil)
          end
        end

        context "when url_parameters is set and referrer contains product URL with query string" do
          it "sends the ping using the configured url_parameters" do
            multiple_purchase_params[:referrer] = "#{product_2.long_url}?test=1234"
            multiple_purchase_params[:url_parameters] = { test: "abcd" }.to_json

            post :create, params: multiple_purchase_params

            expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, { "test" => "abcd" })
          end
        end
      end

      describe "when it creates a url redirect" do
        it "returns the url_redirect location in the response" do
          post :create, params: multiple_purchase_params
          expect(response.parsed_body["line_items"]["unique-id-0"]["content_url"]).to eq UrlRedirect.second_to_last.download_page_url
          expect(response.parsed_body["line_items"]["unique-id-1"]["content_url"]).to eq UrlRedirect.last.download_page_url
        end

        it "returns url_redirect for 0+ links" do
          product_1.update!(price_range: "0+")
          product_2.update!(price_range: "0+")

          multiple_purchase_params[:line_items][0].merge!(perceiver_price_cents: 0, price_range: "0")
          multiple_purchase_params[:line_items][1].merge!(perceiver_price_cents: 0, price_range: "0")

          post :create, params: multiple_purchase_params
          expect(response.parsed_body["line_items"]["unique-id-0"]["content_url"]).to eq UrlRedirect.second_to_last.download_page_url
          expect(response.parsed_body["line_items"]["unique-id-1"]["content_url"]).to eq UrlRedirect.last.download_page_url
        end
      end

      describe "remember who made the purchase" do
        it "tracks a valid user purchase" do
          sign_in create(:user)

          post :create, params: multiple_purchase_params

          expect(Purchase.second_to_last.purchaser).to be_present
          expect(Purchase.second_to_last.session_id).to be_present

          expect(Purchase.last.purchaser).to be_present
          expect(Purchase.last.session_id).to be_present
        end

        it "tracks a valid anonymous purchase" do
          post :create, params: multiple_purchase_params

          expect(Purchase.second_to_last.purchaser).to be_nil
          expect(Purchase.second_to_last.session_id).to be_present

          expect(Purchase.last.purchaser).to be_nil
          expect(Purchase.last.session_id).to be_present
        end

        it "sets the purchaser if buyer is logged out user" do
          user = create(:user)

          post :create, params: multiple_purchase_params.merge(email: user.email)
          expect(Purchase.second_to_last.purchaser).to eq(user)
          expect(Purchase.last.purchaser).to eq(user)
        end

        it "does not set the purchaser if buyer is seller" do
          post :create, params: multiple_purchase_params.merge(email: product_2.user.email)

          expect(Purchase.second_to_last.purchaser).to be_nil
          expect(Purchase.last.purchaser).to be_nil
        end
      end

      describe "payment options" do
        let(:payment_params) { StripePaymentMethodHelper.decline.to_stripejs_params }

        it "fails the purchase gracefully if the credit card is bad, even in production where tell_chat fully runs" do
          allow(Rails.env).to receive(:production?).and_return(true)
          # Assume reCAPTCHA passes
          allow_any_instance_of(OrdersController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)

          expect do
            post :create, params: multiple_purchase_params

            expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(false)
            expect(response.parsed_body["line_items"]["unique-id-0"]["error_message"]).to be_present

            expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
            expect(response.parsed_body["line_items"]["unique-id-1"]["error_message"]).to be_present
          end.to change(Purchase.failed, :count).by(2)
        end
      end

      describe "repeat purchases" do
        it "does not allow a repeat purchase from the same user" do
          expect do
            post :create, params: multiple_purchase_params
          end.to change(Purchase.successful, :count).by(2)

          # Verify that the double-submit fails
          expect do
            post :create, params: multiple_purchase_params

            expect(response.parsed_body["line_items"]["unique-id-0"]["success"]).to be(false)
            expect(response.parsed_body["line_items"]["unique-id-0"]["error_message"]).to be_present

            expect(response.parsed_body["line_items"]["unique-id-1"]["success"]).to be(false)
            expect(response.parsed_body["line_items"]["unique-id-1"]["error_message"]).to be_present
          end.not_to change(Purchase.successful, :count)
        end
      end

      describe "cookies" do
        context "when cookies are turned off" do
          before do
            cookies[:_gumroad_guid] = nil
          end

          context "when all purchases are free" do
            before do
              product_1.update!(price_range: "0+")
              product_2.update!(price_range: "0+")

              multiple_purchase_params[:line_items][0].merge!(perceived_price_cents: 0, price_range: "0")
              multiple_purchase_params[:line_items][1].merge!(perceived_price_cents: 0, price_range: "0")
            end

            it "succeeds" do
              expect do
                post :create, params: multiple_purchase_params
              end.to change(Purchase.successful, :count).by(2)
            end
          end

          context "when at least one paid purchase" do
            before do
              product_1.update!(price_range: "0+")

              multiple_purchase_params[:line_items][0].merge!(perceived_price_cents: 0, price_range: "0")
            end

            it "blocks the request" do
              expect do
                post :create, params: multiple_purchase_params

                expect(response.parsed_body["success"]).to be(false)
                expect(response.parsed_body["can_buyer_sign_up"]).to be_nil
                expect(response.parsed_body["error_message"]).to eq("Cookies are not enabled on your browser. Please enable cookies and refresh this page before continuing.")
              end.not_to change(Purchase.successful, :count)
            end
          end

          it "blocks the request" do
            expect do
              post :create, params: multiple_purchase_params

              expect(response.parsed_body["success"]).to be(false)
              expect(response.parsed_body["can_buyer_sign_up"]).to be_nil
              expect(response.parsed_body["error_message"]).to eq("Cookies are not enabled on your browser. Please enable cookies and refresh this page before continuing.")
            end.not_to change(Purchase.successful, :count)
          end
        end
      end

      describe "bots" do
        it "detects the bot and does not create a purchase" do
          @request.env["HTTP_USER_AGENT"] = "EventMachine HttpClient"
          expect do
            post :create, params: multiple_purchase_params
            expect(response.parsed_body["success"]).to be(true) # fooling the bots ;)
          end.to change(Purchase, :count).by(0)
        end
      end

      describe "purchase attribution to UTM links", :sidekiq_inline do
        let(:browser_guid) { "123" }

        before do
          product_2.update!(user: seller_2)
          cookies[:_gumroad_guid] = browser_guid
        end

        it "attributes all successful purchases in the order" do
          utm_link = create(:utm_link, seller: product_1.user)
          utm_link_visit = create(:utm_link_visit, utm_link:, browser_guid:)

          expect do
            post :create, params: multiple_purchase_params
          end.to change { utm_link.utm_link_driven_sales.count }.by(1)

          order = Order.last
          utm_link_driven_sales = utm_link.utm_link_driven_sales
          expect(utm_link_driven_sales.pluck(:purchase_id)).to match_array(order.purchases.successful.where(link: product_1).pluck(:id))
          expect(utm_link_driven_sales.pluck(:utm_link_visit_id)).to all(eq(utm_link_visit.id))
        end

        it "only attributes successful purchases when some fail" do
          utm_link1 = create(:utm_link, seller: product_1.user)
          utm_link2 = create(:utm_link, seller: product_2.user)
          utm_link1_visit = create(:utm_link_visit, utm_link: utm_link1, browser_guid:)
          create(:utm_link_visit, utm_link: utm_link2, browser_guid:)

          country_field = create(:custom_field, name: "country", required: true)
          product_2.custom_fields << country_field

          expect do
            post :create, params: multiple_purchase_params
          end.to change { utm_link1.utm_link_driven_sales.count }.by(1)
              .and change { Purchase.successful.count }.by(1)

          purchase = Purchase.successful.last
          expect(purchase.link).to eq(product_1)
          expect(utm_link1.utm_link_driven_sales.sole.utm_link_visit).to eq(utm_link1_visit)
          expect(utm_link1.utm_link_driven_sales.sole.purchase_id).to eq(purchase.id)
          expect(utm_link2.utm_link_driven_sales.count).to eq(0)
        end
      end
    end

    context "when purchaser's email is empty" do
      let(:purchase_params) do
        {
          line_items: [{
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: price_1,
            quantity: 1
          }]
        }.merge(common_purchase_params)
      end

      it "saves the purchase email as purchaser's unconfirmed email" do
        user = create(:user, confirmed_at: nil)
        user.email = ""
        user.save(validate: false)
        sign_in user
        expect_any_instance_of(User).to receive(:send_confirmation_instructions)

        post :create, params: purchase_params

        expect(user.reload.email).to eq("")
        expect(user.reload.unconfirmed_email).to eq(purchase_params[:email])
      end

      it "does not update purchaser's email if an account already exists with the email" do
        create(:user, email: purchase_params[:email])
        user = create(:user)
        user.email = ""
        user.save(validate: false)
        sign_in user
        expect_any_instance_of(User).to_not receive(:send_confirmation_instructions)

        post :create, params: purchase_params

        expect(user.reload.email).to eq("")
        expect(user.reload.unconfirmed_email).to eq(nil)
      end

      it "does not update purchaser's email if current email is not empty" do
        user = create(:user)
        existing_email = user.email
        sign_in user
        expect_any_instance_of(User).to_not receive(:send_confirmation_instructions)

        post :create, params: purchase_params

        expect(user.reload.email).to eq(existing_email)
        expect(user.reload.unconfirmed_email).to eq(nil)
      end
    end
  end

  describe "POST confirm" do
    let(:chargeable) { build(:chargeable, card: StripePaymentMethodHelper.success_sca_not_required) }
    let(:order) { create(:order) }
    let(:purchase) { create(:purchase_in_progress, chargeable:, was_product_recommended: true, recommended_by: "discover") }
    let(:secure_id) { order.secure_external_id(scope: "confirm", expires_at: 1.hour.from_now) }

    before do
      order.purchases << purchase
      purchase.process!
    end

    it "returns 404 for plain external_id" do
      expect do
        post :confirm, params: { id: order.external_id }
      end.to raise_error(ActionController::RoutingError)
    end

    it "returns 404 for expired token" do
      expired_token = order.secure_external_id(scope: "confirm", expires_at: 1.minute.ago)
      expect do
        post :confirm, params: { id: expired_token }
      end.to raise_error(ActionController::RoutingError)
    end

    context "when purchase was marked as failed" do
      before do
        purchase.mark_failed!
      end

      it "renders an error" do
        post :confirm, params: {
          id: secure_id
        }

        expect(ChargeProcessor).not_to receive(:confirm_payment_intent!)

        line_items = response.parsed_body["line_items"]
        expect(line_items.values.first["success"]).to eq(false)
        expect(line_items.values.first["error_message"]).to eq("There is a temporary problem, please try again (your card was not charged).")
        expect(SendChargeReceiptJob.jobs.size).to eq(0)
      end
    end

    context "when SCA fails" do
      it "marks purchase as failed and renders an error" do
        post :confirm, params: {
          id: secure_id,
          stripe_error: {
            code: "invalid_request_error",
            message: "We are unable to authenticate your payment method."
          }
        }

        expect(purchase.reload.purchase_state).to eq("failed")

        line_items = response.parsed_body["line_items"]
        expect(line_items.values.first["success"]).to eq(false)
        expect(line_items.values.first["error_message"]).to eq("We are unable to authenticate your payment method.")
        expect(SendChargeReceiptJob.jobs.size).to eq(0)
      end
    end

    context "when confirmation fails" do
      before do
        allow(ChargeProcessor).to receive(:confirm_payment_intent!).and_raise(ChargeProcessorUnavailableError)
      end

      it "marks purchase as failed and renders an error" do
        post :confirm, params: { id: secure_id }

        expect(purchase.reload.purchase_state).to eq("failed")

        line_items = response.parsed_body["line_items"]
        expect(line_items.values.first["success"]).to eq(false)
        expect(line_items.values.first["error_message"]).to eq("There is a temporary problem, please try again (your card was not charged).")
        expect(SendChargeReceiptJob.jobs.size).to eq(0)
      end

      it "does not delete the bundle cookie" do
        cookies["gumroad-bundle"] = "bundle cookie"

        post :confirm, params: { id: secure_id }
        cookies.update(response.cookies)

        expect(cookies["gumroad-bundle"]).to be_present
      end
    end

    context "when confirmation succeeds" do
      before do
        allow_any_instance_of(Stripe::PaymentIntent).to receive(:confirm)
      end

      it "confirms the purchases in the order" do
        expect(purchase.reload.successful?).to eq(false)
        expect(Purchase::ConfirmService).to receive(:new).with(hash_including(purchase:)).and_call_original

        post :confirm, params: { id: secure_id }

        line_items = response.parsed_body["line_items"]
        expect(line_items.values.first["success"]).to eq(true)
        expect(line_items.values.first).to eq(purchase.reload.purchase_response.as_json)

        expect(purchase.reload.successful?).to eq(true)
      end

      context "when the purchase doesn't belong to a Charge" do
        it "does not send the charge receipt" do
          expect(purchase.reload.successful?).to eq(false)
          expect(Purchase::ConfirmService).to receive(:new).with(hash_including(purchase:)).and_call_original

          post :confirm, params: { id: secure_id }
          expect(purchase.reload.successful?).to eq(true)
          expect(SendChargeReceiptJob.jobs.size).to eq(0)
        end
      end

      context "when the purchase belongs to a Charge" do
        let!(:charge) { create(:charge, order:, purchases: [purchase]) }

        it "sends the charge receipt" do
          expect(purchase.reload.successful?).to eq(false)
          expect(Purchase::ConfirmService).to receive(:new).with(hash_including(purchase:)).and_call_original

          post :confirm, params: { id: secure_id }
          expect(purchase.reload.successful?).to eq(true)
          expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(charge.id)
        end
      end
    end
  end

  describe "POST prepare" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 10_00) }
    let(:line_items) { [{ uid: "unique-id-0", permalink: product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 }] }
    let(:common_params) do
      {
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Edgar Gumstein", street_address: "123 Gum Road", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" }
      }
    end

    def confirmation_token_id
      response = Stripe.raw_request(:post, "/v1/test_helpers/confirmation_tokens", { payment_method: "pm_card_visa" })
      Stripe.deserialize(response.http_body).id
    end

    it "builds the order and returns a client_secret for the browser to confirm, without charging" do
      expect(Order::ChargeService).not_to receive(:new)

      expect do
        post :prepare, params: { line_items:, confirmation_token: confirmation_token_id }.merge(common_params)
      end.to change(Order, :count).by(1)
        .and change(Charge, :count).by(1)
        .and change(ProcessorPaymentIntent, :count).by(1)

      expect(response.parsed_body["success"]).to be(true)
      line_item = response.parsed_body["line_items"]["unique-id-0"]
      expect(line_item["requires_payment_confirmation"]).to be(true)
      expect(line_item["client_secret"]).to be_present
      expect(line_item["order"]["id"]).to be_present

      expect(Purchase.successful.count).to eq(0)
      expect(Purchase.last).to be_in_progress
      expect(Charge.last.stripe_payment_intent_id).to be_present

      expect(Event.purchase.where(purchase_id: Purchase.last.id)).to be_empty
    end

    context "when the seller has the Meta conversion sender on" do
      let(:purchases) { double("order_purchases") }
      let(:order) { double("order", persisted?: true, purchases:) }

      before do
        allow(purchases).to receive(:each).and_return([])
        allow(Order::CreateService).to receive(:new)
          .and_return(instance_double(Order::CreateService, perform: [order, {}, []]))
        allow(Order::PreparePaymentIntentService).to receive(:new)
          .and_return(instance_double(Order::PreparePaymentIntentService, perform: { "unique-id-0" => { success: false } }))
        allow(Order::OfferCodeRecoveryService).to receive(:for_order).with(order).and_return([])

        Feature.activate_user(:meta_conversions_api, seller)
        seller.update!(facebook_pixel_id: "1056510450054835")
        seller.create_meta_conversions_setting!(access_token: "seller-token")
      end

      it "saves the buyer user agent and the checkout host, since the purchase succeeds later" do
        @request.headers["User-Agent"] = "Mozilla/5.0 (Macintosh)"

        expect(MetaConversions::PurchaseContext).to receive(:save_for).with(
          purchases,
          user_agent: "Mozilla/5.0 (Macintosh)",
          base_url: "http://#{@request.host_with_port}"
        )

        post :prepare, params: { line_items:, confirmation_token: "ctoken-test" }.merge(common_params)

        expect(response.parsed_body["success"]).to be(true)
      end
    end

    it "lets a checkout restart check the membership's manage cookie" do
      subscription = create(:subscription)
      other_subscription = create(:subscription)
      cookies.encrypted[subscription.cookie_key] = subscription.external_id
      purchases = double("order_purchases")
      allow(purchases).to receive(:each).and_return([])
      order = double("order", persisted?: true, purchases:)
      verifier = nil
      allow(Order::CreateService).to receive(:new) do |**kwargs|
        verifier = kwargs[:manage_cookie_verifier]
        instance_double(Order::CreateService, perform: [order, {}, []])
      end
      allow(Order::PreparePaymentIntentService).to receive(:new)
        .and_return(instance_double(Order::PreparePaymentIntentService, perform: { "unique-id-0" => { success: false } }))
      allow(Order::OfferCodeRecoveryService).to receive(:for_order).with(order).and_return([])

      post :prepare, params: { line_items:, confirmation_token: "ctoken-test" }.merge(common_params)

      expect(verifier.call(subscription)).to be(true)
      expect(verifier.call(other_subscription)).to be(false)
    end

    it "returns once-per-cart codes when preparing the payment fails after order creation" do
      purchases = double("order_purchases")
      allow(purchases).to receive(:each).and_return([])
      order = double("order", persisted?: true, purchases:)
      create_service = instance_double(Order::CreateService, perform: [order, {}, []])
      prepare_service = instance_double(Order::PreparePaymentIntentService, perform: { "unique-id-0" => { success: false } })
      recovered = [{ code: "SAVE", products: { product.unique_permalink => { type: "fixed", cents: 100 } } }]

      allow(Order::CreateService).to receive(:new).and_return(create_service)
      allow(Order::PreparePaymentIntentService).to receive(:new).and_return(prepare_service)
      allow(Order::OfferCodeRecoveryService).to receive(:for_order).with(order).and_return(recovered)

      post :prepare, params: { line_items:, confirmation_token: "ctoken-test" }.merge(common_params)

      expect(response.parsed_body["offer_codes"]).to eq(JSON.parse(recovered.to_json))
    end

    it "keeps a once-per-cart retry code until client confirmation resolves its active reservation" do
      purchases = double("order_purchases")
      allow(purchases).to receive(:each).and_return([])
      order = double("order", persisted?: true, purchases:)
      retry_discount = {
        type: "fixed",
        cents: 100,
        once_per_cart: true,
        once_per_cart_id: "offer-code-1",
      }
      create_service = instance_double(
        Order::CreateService,
        perform: [order, { "unique-id-1" => { success: false } }, [{
          code: "SAVE",
          products: { product.unique_permalink => retry_discount },
        }]]
      )
      prepare_service = instance_double(
        Order::PreparePaymentIntentService,
        perform: { "unique-id-0" => { success: true, requires_payment_confirmation: true } }
      )
      discount_service = instance_double(
        OfferCodeDiscountComputingService,
        process: {
          products_data: { "unique-id-1" => { discount: retry_discount } },
          error_code: nil,
        }
      )

      allow(Order::CreateService).to receive(:new).and_return(create_service)
      allow(Order::PreparePaymentIntentService).to receive(:new).and_return(prepare_service)
      allow(Order::OfferCodeRecoveryService).to receive(:for_order).with(order).and_return([])
      expect(OfferCodeDiscountComputingService).to receive(:new).with(
        "SAVE",
        { "unique-id-1" => hash_including("permalink" => product.unique_permalink, "quantity" => "1") },
        buyer: nil,
        key_by_input: true,
        excluding_order: order
      ).and_return(discount_service)

      post :prepare, params: {
        line_items: [
          *line_items,
          { uid: "unique-id-1", permalink: product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 },
        ],
        confirmation_token: "ctoken-test",
      }.merge(common_params)

      expect(response.parsed_body["offer_codes"]).to eq(
        [{
          "code" => "SAVE",
          "products" => { product.unique_permalink => JSON.parse(retry_discount.to_json) },
        }]
      )
    end

    it "records the client-confirm lane in the purchase's payment-flow analytics row" do
      post :prepare, params: { line_items:, confirmation_token: confirmation_token_id, payment_details_source: "payment_element" }.merge(common_params)

      expect(response.parsed_body["success"]).to be(true)
      flow = Purchase.last.purchase_payment_flow
      expect(flow).to be_present
      expect(flow.payment_details_source).to eq("payment_element")
      expect(flow.payment_details_transport).to eq("confirmation_token")
      expect(flow.stripe_payment_method_type).to eq("card")
    end

    it "passes the Payment Element mount currency to the prepare service" do
      expect(Order::PreparePaymentIntentService).to receive(:new).with(
        hash_including(params: hash_including(payment_element_mount_currency: "eur"))
      ).and_call_original

      post :prepare, params: { line_items:, confirmation_token: confirmation_token_id, payment_element_mount_currency: "eur" }.merge(common_params)

      expect(response.parsed_body["success"]).to be(true)
    end

    # Both halves of the token's threading are pinned here: the controller has to merge it into the
    # order params, and Order::CreateService has to keep it OUT of the Purchase attributes. The POST
    # runs the real Order::CreateService, so letting the token through would raise
    # UnknownAttributeError in build_purchase before this expectation could even be reached.
    it "passes the signed payment-method list token to the prepare service without treating it as a Purchase attribute" do
      token = Checkout::PaymentMethodListToken.issue(payment_method_types: %w[card link], sellers: [seller])

      expect(Order::PreparePaymentIntentService).to receive(:new).with(
        hash_including(params: hash_including(payment_method_list_token: token))
      ).and_call_original

      post :prepare, params: { line_items:, confirmation_token: confirmation_token_id, payment_method_list_token: token }.merge(common_params)

      expect(response.parsed_body["line_items"]["unique-id-0"]["requires_payment_confirmation"]).to be(true)
    end

    it "passes the signed direct-listed amount token only to the prepare service" do
      prepare_service = instance_double(Order::PreparePaymentIntentService, perform: {})

      expect(Order::PreparePaymentIntentService).to receive(:new).with(
        hash_including(params: hash_including(direct_listed_amount_token: "signed-amount-token"))
      ).and_return(prepare_service)

      post :prepare, params: { line_items:, confirmation_token: "ctoken-test", direct_listed_amount_token: "signed-amount-token" }.merge(common_params)
    end

    it "enforces reCAPTCHA before building the order or issuing a client_secret" do
      allow(CheckoutRecaptcha).to receive(:site_key).and_return("test-site-key")
      allow_any_instance_of(described_class).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

      expect do
        post :prepare, params: { line_items:, confirmation_token: "ctoken-unused" }.merge(common_params)
      end.not_to change(Order, :count)

      expect(response.parsed_body["success"]).to be(false)
    end
  end

  describe "POST finalize" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 10_00) }
    let(:line_items) { [{ uid: "unique-id-0", permalink: product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 }] }
    let(:common_params) do
      {
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Edgar Gumstein", street_address: "123 Gum Road", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" }
      }
    end

    def confirmation_token_id
      response = Stripe.raw_request(:post, "/v1/test_helpers/confirmation_tokens", { payment_method: "pm_card_visa" })
      Stripe.deserialize(response.http_body).id
    end

    it "finalizes the confirmed order, marks the purchase successful, and sends the receipt" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      Order::PreparePaymentIntentService.new(order:, params:, confirmation_token: confirmation_token_id).perform
      charge = order.charges.find { _1.stripe_payment_intent_id.present? }
      Stripe::PaymentIntent.confirm(charge.stripe_payment_intent_id, { payment_method: "pm_card_visa" })
      purchase = order.purchases.first

      post :finalize, params: { id: order.secure_external_id(scope: "confirm") }

      uid = "#{purchase.link.unique_permalink} #{purchase.variant_attributes.first&.external_id}"
      expect(response.parsed_body["success"]).to be(true)
      expect(response.parsed_body["line_items"][uid]["success"]).to be(true)
      expect(purchase.reload).to be_successful
      expect(SendChargeReceiptJob).to have_enqueued_sidekiq_job(charge.id)
    end

    it "records each purchase event only once when finalize is called again" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      Order::PreparePaymentIntentService.new(order:, params:, confirmation_token: confirmation_token_id).perform
      charge = order.charges.find { _1.stripe_payment_intent_id.present? }
      Stripe::PaymentIntent.confirm(charge.stripe_payment_intent_id, { payment_method: "pm_card_visa" })
      purchase = order.purchases.first
      token = order.secure_external_id(scope: "confirm")

      post :finalize, params: { id: token }
      expect(purchase.reload).to be_successful
      expect(Event.purchase.where(purchase_id: purchase.id).count).to eq(1)

      expect do
        post :finalize, params: { id: token }
      end.not_to change { Event.purchase.where(purchase_id: purchase.id).count }

      expect(response.parsed_body["success"]).to be(true)
    end

    it "raises not-found for an unknown order token" do
      expect do
        post :finalize, params: { id: "invalid-token" }
      end.to raise_error(ActionController::RoutingError)
    end
  end

  describe "POST confirm_error" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 10_00) }
    let(:line_items) { [{ uid: "unique-id-0", permalink: product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 }] }
    let(:common_params) do
      {
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Edgar Gumstein", street_address: "123 Gum Road", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" }
      }
    end

    def add_once_per_cart_reservation(purchase, product:)
      offer_code = create(
        :offer_code,
        user: product.user,
        products: [product],
        amount_cents: 1_00,
        once_per_cart: true,
        max_purchase_count: 1
      )
      purchase.update!(offer_code:)
      purchase.create_purchase_offer_code_discount!(
        offer_code:,
        offer_code_amount: 1_00,
        offer_code_is_percent: false,
        once_per_cart: true,
        once_per_cart_allocation_id: SecureRandom.uuid,
        pre_discount_minimum_price_cents: product.price_cents,
        pre_discount_displayed_price_cents: product.price_cents
      )
      offer_code
    end

    it "reports the browser-side confirm failure to the error notifier" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform

      expect(ErrorNotifier).to receive(:notify).with(
        "Client-confirm browser error",
        hash_including(
          order_id: order.id,
          stage: "confirm",
          payment_method_type: "ideal",
          stripe_error_type: "invalid_request_error",
          stripe_error_code: "payment_intent_unexpected_state",
          stripe_error_message: "Bad state.",
        )
      )
      expect(ApplicationRecord).to receive(:connected_to).with(role: :writing).and_call_original

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        stage: "confirm",
        payment_method_type: "ideal",
        stripe_error_type: "invalid_request_error",
        stripe_error_code: "payment_intent_unexpected_state",
        stripe_error_message: "Bad state.",
      }

      expect(response.parsed_body["success"]).to be(true)
    end

    it "leaves attempts without a once-per-cart reservation in progress" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      purchase = order.purchases.first
      purchase.create_processor_payment_intent!(intent_id: "pi_without_reservation")
      expect(ChargeProcessor).not_to receive(:get_charge_intent)

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        processor_intent_id: "pi_without_reservation",
        stripe_error_code: "card_declined",
      }

      expect(response.parsed_body).to include("success" => true, "reservations_released" => false)
      expect(purchase.reload).to be_in_progress
    end

    it "releases a once-per-cart reservation when Stripe confirms the attempt is still pre-charge" do
      offer_code = create(
        :offer_code,
        user: seller,
        products: [product],
        amount_cents: 1_00,
        once_per_cart: true,
        max_purchase_count: 1
      )
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      purchase = order.purchases.first
      purchase.update!(offer_code:)
      purchase.create_purchase_offer_code_discount!(
        offer_code:,
        offer_code_amount: 1_00,
        offer_code_is_percent: false,
        once_per_cart: true,
        once_per_cart_allocation_id: SecureRandom.uuid,
        pre_discount_minimum_price_cents: product.price_cents,
        pre_discount_displayed_price_cents: product.price_cents
      )
      purchase.create_processor_payment_intent!(intent_id: "pi_pre_charge")
      charge_intent = instance_double(
        ChargeIntent,
        payment_intent: double(status: StripeIntentStatus::REQUIRES_PAYMENT_METHOD)
      )
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(charge_intent)
      expect(ChargeProcessor).to receive(:cancel_payment_intent!).with(purchase.merchant_account, "pi_pre_charge")
      expect(offer_code.quantity_left).to eq(0)

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        stripe_error_code: "card_declined",
      }

      expect(response.parsed_body).to include("success" => true, "reservations_released" => true)
      expect(response.parsed_body["unavailable_once_per_cart_ids"]).to eq([])
      expect(purchase.reload).to be_failed
      expect(offer_code.quantity_left).to eq(1)
    end

    it "releases a SetupIntent reservation when Stripe confirms the attempt is still pre-charge" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      purchase = order.purchases.first
      add_once_per_cart_reservation(purchase, product:)
      purchase.update!(processor_setup_intent_id: "seti_pre_charge")
      setup_intent = instance_double(
        SetupIntent,
        setup_intent: double(status: StripeIntentStatus::REQUIRES_PAYMENT_METHOD)
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      expect(ChargeProcessor).to receive(:cancel_setup_intent!).with(purchase.merchant_account, "seti_pre_charge")

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        stripe_error_code: "setup_intent_unexpected_state",
      }

      expect(response.parsed_body).to include("success" => true, "reservations_released" => true)
      expect(purchase.reload).to be_failed
    end

    it "keeps the reservation when Stripe no longer shows a safely cancelable attempt" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      purchase = order.purchases.first
      add_once_per_cart_reservation(purchase, product:)
      purchase.create_processor_payment_intent!(intent_id: "pi_processing")
      charge_intent = instance_double(
        ChargeIntent,
        payment_intent: double(status: StripeIntentStatus::PROCESSING)
      )
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(charge_intent)
      expect(ChargeProcessor).not_to receive(:cancel_payment_intent!)

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        stripe_error_code: "payment_intent_unexpected_state",
      }

      expect(response.parsed_body).to include("success" => true, "reservations_released" => false)
      expect(purchase.reload).to be_in_progress
    end

    it "rate-limits processor lookups when the same cleanup request is replayed" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      purchase = order.purchases.first
      add_once_per_cart_reservation(purchase, product:)
      purchase.create_processor_payment_intent!(intent_id: "pi_processing")
      charge_intent = instance_double(
        ChargeIntent,
        payment_intent: double(status: StripeIntentStatus::PROCESSING)
      )
      expect(ChargeProcessor).to receive(:get_charge_intent).once.and_return(charge_intent)

      2.times do
        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          processor_intent_id: "pi_processing",
          stripe_error_code: "payment_intent_unexpected_state",
        }

        expect(response.parsed_body).to include("success" => true, "reservations_released" => false)
      end
      expect(purchase.reload).to be_in_progress
    end

    it "allows cleanup to retry after a processor error" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      purchase = order.purchases.first
      add_once_per_cart_reservation(purchase, product:)
      purchase.create_processor_payment_intent!(intent_id: "pi_retry_cleanup")
      charge_intent = instance_double(
        ChargeIntent,
        payment_intent: double(status: StripeIntentStatus::REQUIRES_PAYMENT_METHOD)
      )
      attempts = 0
      expect(ChargeProcessor).to receive(:get_charge_intent).twice do
        attempts += 1
        raise ChargeProcessorError, "temporary failure" if attempts == 1

        charge_intent
      end
      expect(ChargeProcessor).to receive(:cancel_payment_intent!).with(purchase.merchant_account, "pi_retry_cleanup")

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        processor_intent_id: "pi_retry_cleanup",
        stripe_error_code: "card_declined",
      }
      expect(response.parsed_body).to include("success" => true, "reservations_released" => false)

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        processor_intent_id: "pi_retry_cleanup",
        stripe_error_code: "card_declined",
      }
      expect(response.parsed_body).to include("success" => true, "reservations_released" => true)
      expect(purchase.reload).to be_failed
    end

    it "fails only purchases sharing the checked intent" do
      second_product = create(:product, user: seller, price_cents: 10_00)
      params = {
        line_items: [
          line_items.first,
          { uid: "unique-id-1", permalink: second_product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 },
        ],
      }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      first_purchase, second_purchase = order.purchases.order(:id)
      add_once_per_cart_reservation(first_purchase, product:)
      first_purchase.create_processor_payment_intent!(intent_id: "pi_failed")
      second_purchase.create_processor_payment_intent!(intent_id: "pi_other")
      charge_intent = instance_double(
        ChargeIntent,
        payment_intent: double(status: StripeIntentStatus::REQUIRES_PAYMENT_METHOD)
      )
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(charge_intent)
      expect(ChargeProcessor).to receive(:cancel_payment_intent!).with(first_purchase.merchant_account, "pi_failed")

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        processor_intent_id: "pi_failed",
        stripe_error_code: "card_declined",
      }

      expect(response.parsed_body).to include("success" => true, "reservations_released" => true)
      expect(first_purchase.reload).to be_failed
      expect(second_purchase.reload).to be_in_progress
    end

    it "reports once-per-cart codes that are still reserved or already used" do
      second_product = create(:product, user: seller, price_cents: 10_00)
      completed_product = create(:product, user: seller, price_cents: 10_00)
      offer_code = create(
        :offer_code,
        user: seller,
        products: [second_product],
        amount_cents: 1_00,
        once_per_cart: true,
        max_purchase_count: 1
      )
      completed_offer_code = create(
        :offer_code,
        user: seller,
        products: [completed_product],
        amount_cents: 1_00,
        once_per_cart: true,
        max_purchase_count: 1
      )
      params = {
        line_items: [
          line_items.first,
          { uid: "unique-id-1", permalink: second_product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 },
          { uid: "unique-id-2", permalink: completed_product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 },
        ],
      }.merge(common_params)
      order, = Order::CreateService.new(params:).perform
      first_purchase, second_purchase, completed_purchase = order.purchases.order(:id)
      first_purchase.create_processor_payment_intent!(intent_id: "pi_failed")
      second_purchase.create_processor_payment_intent!(intent_id: "pi_pending")
      second_purchase.update!(offer_code:)
      second_purchase.create_purchase_offer_code_discount!(
        offer_code:,
        offer_code_amount: 1_00,
        offer_code_is_percent: false,
        once_per_cart: true,
        once_per_cart_allocation_id: SecureRandom.uuid,
        pre_discount_minimum_price_cents: second_product.price_cents,
        pre_discount_displayed_price_cents: second_product.price_cents
      )
      completed_purchase.update!(offer_code: completed_offer_code)
      completed_purchase.create_purchase_offer_code_discount!(
        offer_code: completed_offer_code,
        offer_code_amount: 1_00,
        offer_code_is_percent: false,
        once_per_cart: true,
        once_per_cart_allocation_id: SecureRandom.uuid,
        pre_discount_minimum_price_cents: completed_product.price_cents,
        pre_discount_displayed_price_cents: completed_product.price_cents
      )
      completed_purchase.update_column(:purchase_state, "successful")
      charge_intent = instance_double(
        ChargeIntent,
        payment_intent: double(status: StripeIntentStatus::REQUIRES_PAYMENT_METHOD)
      )
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(charge_intent)
      expect(ChargeProcessor).not_to receive(:cancel_payment_intent!)

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        processor_intent_id: "pi_failed",
        stripe_error_code: "card_declined",
      }

      expect(response.parsed_body).to include("success" => true, "reservations_released" => false)
      expect(response.parsed_body["unavailable_once_per_cart_ids"]).to contain_exactly(
        offer_code.external_id,
        completed_offer_code.external_id
      )
      expect(first_purchase.reload).to be_in_progress
      expect(second_purchase.reload).to be_in_progress
      expect(completed_purchase.reload).to be_successful
      expect(offer_code.quantity_left).to eq(0)
    end

    it "truncates oversized values so the endpoint cannot be used to flood the notifier" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform

      expect(ErrorNotifier).to receive(:notify) do |_message, **context|
        expect(context[:stripe_error_message].length).to eq(500)
        expect(context[:stripe_error_code].length).to eq(100)
      end

      post :confirm_error, params: {
        id: order.secure_external_id(scope: "confirm"),
        stripe_error_code: "x" * 5_000,
        stripe_error_message: "y" * 50_000,
      }

      expect(response.parsed_body["success"]).to be(true)
    end

    it "raises not-found for an unknown order token" do
      expect(ErrorNotifier).not_to receive(:notify)

      expect do
        post :confirm_error, params: { id: "invalid-token", stripe_error_code: "anything" }
      end.to raise_error(ActionController::RoutingError)
    end

    it "stops notifying (but keeps responding OK) once the per-order rate limit is hit" do
      params = { line_items: line_items.map(&:dup) }.merge(common_params)
      order, = Order::CreateService.new(params:).perform

      limit = described_class::CONFIRM_ERROR_NOTIFY_LIMIT_PER_ORDER
      expect(ErrorNotifier).to receive(:notify).exactly(limit).times

      (limit + 2).times do
        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          stripe_error_code: "payment_intent_unexpected_state",
        }
        expect(response.parsed_body["success"]).to be(true)
      end
    end

    context "when the failure is already visible server-side" do
      # These declines already land in purchases.stripe_error_code via
      # payment_intent.payment_failed, and every report here shares one fixed message — so
      # reporting them buries the redirect-method signal in the same Sentry issue.
      %w[card link].each do |payment_method_type|
        it "logs but does not notify for #{payment_method_type}" do
          params = { line_items: line_items.map(&:dup) }.merge(common_params)
          order, = Order::CreateService.new(params:).perform

          expect(ErrorNotifier).not_to receive(:notify)
          expect(Rails.logger).to receive(:error).with(/Client-confirm browser error for order #{order.id}/)

          post :confirm_error, params: {
            id: order.secure_external_id(scope: "confirm"),
            stage: "confirm",
            payment_method_type:,
            stripe_error_type: "card_error",
            stripe_error_code: "card_declined",
            stripe_error_message: "Your card was declined.",
          }

          expect(response.parsed_body["success"]).to be(true)
        end
      end

      # The shape production actually sends. Stripe only attaches payment_method to an error when
      # it involved one, and a plain issuer decline does not — so on the overwhelming majority of
      # card declines payment_method_type arrives BLANK and only the selected row identifies them.
      # Without this the denylist above never matched in production (gumroad-private#1514).
      # apple_pay/google_pay are wallet ROW names the Payment Element reports; the PaymentMethod
      # behind them is a card, so the decline is recorded server-side exactly like a typed card.
      %w[card link apple_pay google_pay].each do |selected_payment_method_type|
        it "logs but does not notify for #{selected_payment_method_type} when Stripe named no method" do
          params = { line_items: line_items.map(&:dup) }.merge(common_params)
          order, = Order::CreateService.new(params:).perform

          expect(ErrorNotifier).not_to receive(:notify)
          expect(Rails.logger).to receive(:error).with(/Client-confirm browser error for order #{order.id}/)

          post :confirm_error, params: {
            id: order.secure_external_id(scope: "confirm"),
            stage: "confirm",
            selected_payment_method_type:,
            stripe_error_type: "card_error",
            stripe_error_code: "payment_intent_payment_attempt_failed",
            stripe_error_message: "Your card was declined.",
          }

          expect(response.parsed_body["success"]).to be(true)
        end
      end

      it "does not consume the per-order notify budget, so a later redirect-leg failure still reports" do
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform
        token = order.secure_external_id(scope: "confirm")

        expect(ErrorNotifier).to receive(:notify).once.with(
          "Client-confirm browser error",
          hash_including(payment_method_type: "ideal")
        )

        (described_class::CONFIRM_ERROR_NOTIFY_LIMIT_PER_ORDER + 3).times do
          post :confirm_error, params: { id: token, payment_method_type: "card", stripe_error_type: "card_error", stripe_error_code: "card_declined" }
        end
        # card_error here for the same reason as the sibling context below: any other type returns
        # early at the attempt check, so this post would pass even if ideal were suppressed.
        post :confirm_error, params: { id: token, payment_method_type: "ideal", stripe_error_type: "card_error", stripe_error_code: "payment_intent_unexpected_state" }

        expect(response.parsed_body["success"]).to be(true)
      end

      # The type says invalid_request_error, but the code proves an attempt happened, so
      # `payment_intent.payment_failed` records it on the purchase.
      {
        "payment_intent_authentication_failure" => "card",
        "payment_intent_payment_attempt_failed" => "link",
      }.each do |stripe_error_code, method_type|
        it "logs but does not notify for #{stripe_error_code} on #{method_type}" do
          params = { line_items: line_items.map(&:dup) }.merge(common_params)
          order, = Order::CreateService.new(params:).perform

          expect(ErrorNotifier).not_to receive(:notify)
          expect(Rails.logger).to receive(:error).with(/Client-confirm browser error for order #{order.id}/)

          post :confirm_error, params: {
            id: order.secure_external_id(scope: "confirm"),
            payment_method_type: method_type,
            stripe_error_type: "invalid_request_error",
            stripe_error_code:,
          }

          expect(response.parsed_body["success"]).to be(true)
        end
      end

      # `_<decline_code>` is the form the server composes onto purchases.stripe_error_code; a
      # browser never posts it. Matching exactly means an unrecognised code stays visible.
      it "notifies for a composed decline code, which no browser posts" do
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).to receive(:notify).with(
          "Client-confirm browser error",
          hash_including(stripe_error_code: "payment_intent_authentication_failure_generic_decline")
        )

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          payment_method_type: "card",
          stripe_error_type: "invalid_request_error",
          stripe_error_code: "payment_intent_authentication_failure_generic_decline",
        }

        expect(response.parsed_body["success"]).to be(true)
      end

      it "does not notify when only the selected row names the method on an attempt code" do
        # The blank-payment_method_type case from gumroad-private#1514.
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).not_to receive(:notify)

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          selected_payment_method_type: "card",
          stripe_error_type: "invalid_request_error",
          stripe_error_code: "payment_intent_authentication_failure",
        }

        expect(response.parsed_body["success"]).to be(true)
      end
    end

    context "when the failure leaves no server-side trace" do
      # A rejected confirm here creates no charge and no webhook — the browser is the only witness.
      #
      # stripe_error_type is card_error in these so the denylist is actually consulted: any other
      # type returns early at the attempt check, and the examples would pass even if the method
      # were suppressed.
      StripeIntentStatus::CLIENT_REDIRECT_PAYMENT_METHOD_TYPES.each do |payment_method_type|
        it "notifies for #{payment_method_type}" do
          params = { line_items: line_items.map(&:dup) }.merge(common_params)
          order, = Order::CreateService.new(params:).perform

          expect(ErrorNotifier).to receive(:notify).with(
            "Client-confirm browser error",
            hash_including(payment_method_type:)
          )

          post :confirm_error, params: {
            id: order.secure_external_id(scope: "confirm"),
            payment_method_type:,
            stripe_error_type: "card_error",
            stripe_error_code: "payment_intent_unexpected_state",
          }

          expect(response.parsed_body["success"]).to be(true)
        end
      end

      it "notifies for an unrecognised payment method so a newly-added one stays visible" do
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).to receive(:notify).with(
          "Client-confirm browser error",
          hash_including(payment_method_type: "some_new_method")
        )

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          payment_method_type: "some_new_method",
          stripe_error_type: "card_error",
          stripe_error_code: "payment_intent_unexpected_state",
        }

        expect(response.parsed_body["success"]).to be(true)
      end

      it "notifies when neither Stripe nor the client named a payment method" do
        # Nothing to key on at all, so this is the denylist's genuine fail-open direction.
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).to receive(:notify).with(
          "Client-confirm browser error",
          hash_including(payment_method_type: "", selected_payment_method_type: "")
        )

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          stripe_error_type: "card_error",
          stripe_error_code: "card_declined",
        }

        expect(response.parsed_body["success"]).to be(true)
      end

      it "notifies when Stripe named no method and the buyer had a redirect method selected" do
        # The signal the endpoint exists for: a rejected iDEAL confirm carries no payment_method,
        # so only the selected row identifies it.
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).to receive(:notify).with(
          "Client-confirm browser error",
          hash_including(payment_method_type: "", selected_payment_method_type: "ideal")
        )

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          selected_payment_method_type: "ideal",
          stripe_error_type: "card_error",
          stripe_error_code: "payment_intent_unexpected_state",
        }

        expect(response.parsed_body["success"]).to be(true)
      end

      it "notifies when Stripe contradicts the selected row, since Stripe is what actually charged" do
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).to receive(:notify).with(
          "Client-confirm browser error",
          hash_including(payment_method_type: "ideal", selected_payment_method_type: "card")
        )

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          payment_method_type: "ideal",
          selected_payment_method_type: "card",
          stripe_error_type: "card_error",
          stripe_error_code: "card_declined",
        }

        expect(response.parsed_body["success"]).to be(true)
      end

      it "notifies for a card error that never reached an attempt, so no webhook recorded it" do
        # A card-typed invalid_request_error (consumed ConfirmationToken, intent in an unexpected
        # state) leaves the intent untransitioned, so no webhook records it and this endpoint is
        # again the only witness.
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).to receive(:notify).with(
          "Client-confirm browser error",
          hash_including(payment_method_type: "card", stripe_error_type: "invalid_request_error")
        )

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          payment_method_type: "card",
          stripe_error_type: "invalid_request_error",
          stripe_error_code: "payment_intent_unexpected_state",
        }

        expect(response.parsed_body["success"]).to be(true)
      end

      it "notifies for an attempt code on a redirect method, whose failure nothing else records" do
        # The suppression is two mandatory conditions, and this pins the second: a redirect method
        # is never in the server-recorded denylist, so an attempt code cannot suppress it.
        params = { line_items: line_items.map(&:dup) }.merge(common_params)
        order, = Order::CreateService.new(params:).perform

        expect(ErrorNotifier).to receive(:notify).with(
          "Client-confirm browser error",
          hash_including(selected_payment_method_type: "ideal")
        )

        post :confirm_error, params: {
          id: order.secure_external_id(scope: "confirm"),
          selected_payment_method_type: "ideal",
          stripe_error_type: "invalid_request_error",
          stripe_error_code: "payment_intent_authentication_failure",
        }

        expect(response.parsed_body["success"]).to be(true)
      end
    end
  end
end
