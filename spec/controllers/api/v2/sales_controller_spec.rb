# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorized_oauth_v1_api_method"

describe Api::V2::SalesController do
  before do
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
      create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_#{SecureRandom.hex(8)}")
    MerchantAccount.gumroad(PaypalChargeProcessor.charge_processor_id) ||
      create(:merchant_account_paypal, user: nil, charge_processor_merchant_id: "paypal_#{SecureRandom.hex(8)}")
    MerchantAccount.gumroad(BraintreeChargeProcessor.charge_processor_id) ||
      create(:merchant_account, user: nil, charge_processor_id: BraintreeChargeProcessor.charge_processor_id,
                                charge_processor_merchant_id: "braintree_#{SecureRandom.hex(8)}")

    @seller = create(:user)
    @purchaser = create(:user)
    @app = create(:oauth_application, owner: create(:user))
    @product = create(:product, user: @seller, price_cents: 100_00)
    @purchase = create(:purchase, purchaser: @purchaser, link: @product)
    @purchase_by_seller = create(:purchase, purchaser: @seller, link: create(:product, user: @purchaser))

    # other purchases
    membership = create(:membership_product, :with_free_trial_enabled, user: @seller)
    @free_trial_purchase = create(:free_trial_membership_purchase, link: membership, seller: @seller)
    %w(
      failed
      gift_receiver_purchase_successful
      preorder_authorization_successful
      test_successful
    ).map do |purchase_state|
      create(:purchase, link: @product, seller: @seller, purchase_state:)
    end
  end

  describe "GET 'index'" do
    before do
      @params = {}
    end

    describe "when logged in with sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "returns the right response" do
        travel_to(Time.current + 5.minutes) do
          get :index, params: @params
          sales_json = [@purchase.as_json(version: 2), @free_trial_purchase.as_json(version: 2)].map(&:as_json)

          expect(response.parsed_body.keys).to match_array ["success", "sales"]
          expect(response.parsed_body["success"]).to eq true
          expect(response.parsed_body["sales"]).to match_array sales_json
        end
      end

      it "serializes buyer_presentment on index without per-sale presentment or refund queries" do
        create(:purchase_presentment, purchase: @purchase)
        create(:purchase_presentment, purchase: @free_trial_purchase)

        per_row_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          sql = payload[:sql].to_s
          if sql.include?("purchase_presentments") || sql.include?("charge_presentments") || sql.include?("FROM `refunds`")
            # IN-lists are the batched preload; equality probes are the N+1 shape.
            per_row_queries << sql if sql.match?(/purchase_id`? = /)
          end
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :index, params: @params
        end

        expect(response.parsed_body["success"]).to eq true
        presentment_sales = response.parsed_body["sales"].select { |sale| sale["buyer_presentment"].present? }
        expect(presentment_sales.size).to eq(2)
        expect(per_row_queries).to be_empty
      end

      it "serializes url_params on index without per-sale url parameter queries" do
        @purchase.url_parameters = { "gclid" => "abc123" }
        @purchase.save!
        @free_trial_purchase.url_parameters = { "plan" => "pro" }
        @free_trial_purchase.save!

        per_row_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          sql = payload[:sql].to_s
          # IN-lists are the batched preload; equality probes are the N+1 shape.
          per_row_queries << sql if sql.include?("purchase_url_parameters") && sql.match?(/purchase_id`? = /)
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :index, params: @params
        end

        expect(response.parsed_body["success"]).to eq true
        sales_with_params = response.parsed_body["sales"].select { |sale| sale["url_params"].present? }
        expect(sales_with_params.size).to eq(2)
        expect(per_row_queries).to be_empty
      end

      it "serializes offer codes on index without per-sale discount or offer code queries" do
        offer_code = create(:offer_code, user: @seller, products: [@product], amount_cents: 2000)
        2.times { create(:purchase, purchaser: create(:user), link: @product, seller: @seller, offer_code:) }

        per_row_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          sql = payload[:sql].to_s
          next unless sql.include?("purchase_offer_code_discounts") || sql.include?("`offer_codes`")
          # IN-lists are the batched preload; equality probes are the N+1 shape.
          per_row_queries << sql if sql.match?(/\bpurchase_id`? = \d+|`offer_codes`\.`id` = \d+ LIMIT 1/)
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :index, params: @params
        end

        expect(response.parsed_body["success"]).to eq true
        sales_with_offer_codes = response.parsed_body["sales"].select { |sale| sale["offer_code"].present? }
        expect(sales_with_offer_codes.size).to eq(2)
        expect(per_row_queries).to be_empty
      end

      it "reports is_following when the stored follower email uses different casing" do
        mixed = "Buyer.Case@Example.COM"
        purchase = create(:purchase, purchaser: create(:user), link: @product, email: mixed)
        create(:active_follower, user: @seller, email: mixed)

        expect(purchase.reload.email).to eq(mixed.downcase)
        expect(Follower.find_by(followed_id: @seller.id, email: mixed).email).to eq(mixed)

        get :index, params: @params

        sale = response.parsed_body["sales"].find { _1["id"] == purchase.external_id }
        expect(sale["is_following"]).to eq(true)
      end

      it "reports is_following when the stored purchase email uses different casing" do
        purchase = create(:purchase, purchaser: create(:user), link: @product, email: "lookup.case@example.com")
        purchase.update_columns(email: "Lookup.Case@Example.COM")
        create(:active_follower, user: @seller, email: "lookup.case@example.com")

        get :index, params: @params

        sale = response.parsed_body["sales"].find { _1["id"] == purchase.external_id }
        expect(sale["is_following"]).to eq(true)
      end

      it "leaves out the upsell of the affiliate who made the sale" do
        affiliate = create(:direct_affiliate, seller: @seller, products: [@product])
        Feature.activate_user(:affiliate_cross_sells, affiliate.affiliate_user)
        upsell = create(:upsell, seller: affiliate.affiliate_user, product: @product, cross_sell: true)
        purchase = create(:upsell_purchase, upsell:, selected_product: create(:product, user: affiliate.affiliate_user)).purchase

        get :index, params: @params

        sale = response.parsed_body["sales"].find { _1["id"] == purchase.external_id }
        expect(sale["product_id"]).to eq(@product.external_id)
        expect(sale).not_to have_key("upsell")
      end

      it "serializes a full page without per-sale association lookups" do
        # This spec budgets queries per association, not the shipped page size: stub a small page so
        # the eleven-row-per-purchase fixtures stay cheap now that a real page is 100 sales.
        stub_const("Api::V2::SalesController::RESULTS_PER_PAGE", 4)
        purchases_with_upsells = (Api::V2::SalesController::RESULTS_PER_PAGE - 2).times.map do |index|
          product = create(:physical_product, user: @seller, name: "Product #{index}")
          variant_category = create(:variant_category, link: product, title: "Format")
          variant = create(:variant, variant_category:, name: "Premium #{index}")
          purchase = create(:physical_purchase, purchaser: create(:user), link: product, variant_attributes: [variant])
          create(:purchase_custom_field, purchase:, name: "Company", value: "Buyer #{index}")
          create(:shipment, purchase:)
          create(:product_review, purchase:, rating: 5, message: "Review #{index}")
          upsell = create(:upsell, seller: @seller, product:, name: "Upsell #{index}")
          upsell_variant = create(:upsell_variant, upsell:, selected_variant: variant, offered_variant: variant)
          create(:upsell_purchase, purchase:, upsell:, selected_product: product, upsell_variant:)
          purchase
        end

        query_counts = Hash.new(0)
        callback = lambda do |_name, _start, _finish, _id, payload|
          table = payload[:sql].to_s[/FROM [`](users|links|base_variants|variant_categories|purchase_custom_fields|followers|upsells|upsell_purchases|upsell_variants|shipments|product_review_stats|product_reviews)[`]/, 1]
          query_counts[table] += 1 if table
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :index, params: @params
        end

        expect(response).to be_successful
        sales = response.parsed_body["sales"]
        expect(sales.size).to eq(Api::V2::SalesController::RESULTS_PER_PAGE)
        purchases_with_upsells.each_with_index do |purchase, index|
          expect(sales.find { _1["id"] == purchase.external_id }).to include(
            "product_name" => "Product #{index}",
            "variants" => { "Format" => "Premium #{index}" },
            "upsell" => {
              "name" => "Upsell #{index}",
              "discount" => nil,
              "selected_product" => "Product #{index}",
              "selected_version" => "Premium #{index}",
            },
          )
        end
        expect(query_counts).to include(
          "followers" => 1,
          "purchase_custom_fields" => 1,
          "shipments" => 1,
          "product_reviews" => 2,
          "upsells" => 1,
          "upsell_purchases" => 1,
          "upsell_variants" => 1,
        )
        expect(query_counts.fetch("users", 0)).to be <= 9
        expect(query_counts.fetch("links", 0)).to be <= 3
        # 2 for the variants themselves, 1 for the link alive_variants preload the licensed-sale
        # serialization reads instead of probing per sale.
        expect(query_counts.fetch("base_variants", 0)).to be <= 3
        expect(query_counts.fetch("variant_categories", 0)).to be <= 2
        expect(query_counts.fetch("product_review_stats", 0)).to be <= 1
      end

      it "serializes a page of licensed sales without per-sale license, merchant account or variant lookups" do
        stub_const("Api::V2::SalesController::RESULTS_PER_PAGE", 2)
        stripe_connect = create(:merchant_account_stripe_connect, user: @seller)

        # One more than the page holds, so the overflow row the index reads to decide
        # `has_next_page` is a licensed sale too — otherwise the shared fixtures' free-trial
        # membership sale is preloaded with the page and its subscription adds its own lookups.
        3.times do |index|
          product = create(:product, user: @seller, is_licensed: true, name: "Licensed #{index}")
          purchase = create(:purchase, purchaser: create(:user), link: product, seller: @seller)
          purchase.update!(merchant_account: stripe_connect)
          create(:license, purchase:, link: product)
          create(:product_review, purchase:, link: product, rating: 5, message: "Review #{index}")
        end

        query_counts = Hash.new(0)
        variant_exists_probes = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          sql = payload[:sql].to_s
          table = sql[/FROM [`](\w+)[`]/, 1]
          query_counts[table] += 1 if table
          variant_exists_probes << sql if sql.include?("SELECT 1 AS one FROM `base_variants`")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :index, params: @params
        end

        expect(response).to be_successful
        expect(response.parsed_body["sales"].size).to eq(Api::V2::SalesController::RESULTS_PER_PAGE)
        response.parsed_body["sales"].each do |sale_json|
          expect(sale_json).to include(
            "payment_processor" => "stripe_connect",
            "product_rating" => 5
          )
          expect(sale_json["license_key"]).to be_present
          expect(sale_json["review"]).to match(/\AReview \d+\z/)
        end

        # One batched query each — a per-sale lookup would scale with the page size.
        expect(query_counts.fetch("licenses", 0)).to eq(1)
        expect(query_counts.fetch("merchant_accounts", 0)).to eq(1)
        expect(query_counts.fetch("product_reviews", 0)).to eq(1)
        # license_json reaches the license through has_product_level_rich_content?, which reads
        # link.alive_variants per sale unless that is preloaded.
        expect(variant_exists_probes).to be_empty
      end

      it "serializes a page of subscription sales without walking each subscription per sale" do
        stub_const("Api::V2::SalesController::RESULTS_PER_PAGE", 2)

        purchases = 2.times.map do |index|
          product = create(:membership_product, user: @seller, name: "Membership #{index}")
          purchase = create(:membership_purchase, link: product, seller: @seller)
          create(:product_review, purchase: purchase.true_original_purchase, link: product, rating: 4, message: "Membership #{index}")
          purchase
        end

        query_counts = Hash.new(0)
        callback = lambda do |_name, _start, _finish, _id, payload|
          table = payload[:sql].to_s[/FROM [`](\w+)[`]/, 1]
          query_counts[table] += 1 if table
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :index, params: @params
        end

        expect(response).to be_successful
        purchases.each_with_index do |purchase, index|
          expect(response.parsed_body["sales"].find { _1["id"] == purchase.external_id }).to include(
            "product_rating" => 4,
            "review" => "Membership #{index}"
          )
        end

        # alive_original_product_review and subscription_duration walk the subscription's original
        # purchase, its review and its payment option; each is one batched query when preloaded and
        # one per sale when it is not.
        expect(query_counts.fetch("product_reviews", 0)).to eq(2)
        expect(query_counts.fetch("payment_options", 0)).to eq(1)
        expect(query_counts.fetch("purchases", 0)).to be <= 4
      end

      it "includes web CSV parity fields in the response" do
        add_web_csv_api_fields(@purchase)

        get :index, params: @params

        sale_json = response.parsed_body["sales"].find { _1["id"] == @purchase.external_id }
        expect(sale_json).to include(
          "utm_source" => "newsletter",
          "utm_medium" => "email",
          "utm_campaign" => "launch",
          "utm_term" => "founders",
          "utm_content" => "hero",
          "tip_cents" => 350,
          "tax_cents" => 123,
          "shipping_cents" => 456,
          "tax_label" => "Sales tax",
          "tax_included_in_price" => true,
          "price_including_listed_tax_cents" => @purchase.price_cents,
          "payment_processor" => "stripe_connect",
          "processor_transaction_id" => "ch_123",
          "processor_fee_cents" => 78,
          "processor_fee_currency" => "usd",
          "access_revoked" => true,
          "variants_price_cents" => 250,
          "review" => "Worth it",
          "sent_abandoned_cart_email" => true
        )
        expect(sale_json.keys).to include("preorder_authorization_time", "cancellation_date", "subscription_end_date")
      end

      it "returns a link to the next page if there are more sales than fit on one page" do
        stub_const("Api::V2::SalesController::RESULTS_PER_PAGE", 5)
        per_page = Api::V2::SalesController::RESULTS_PER_PAGE
        create_list(:purchase, per_page, link: @product)
        expected_sales = @seller.sales.for_sales_api.order(created_at: :desc, id: :desc).to_a

        travel_to(Time.current + 5.minutes) do
          get :index, params: @params
          expected_page_key = "#{expected_sales[per_page - 1].created_at.to_fs(:usec)}-#{ObfuscateIds.encrypt_numeric(expected_sales[per_page - 1].id)}"
          expect(response.parsed_body).to include({
            success: true,
            sales: expected_sales.first(per_page).as_json(version: 2),
            next_page_url: "/v2/sales.json?page_key=#{expected_page_key}",
            next_page_key: expected_page_key,
          }.as_json)
          total_found = response.parsed_body["sales"].size

          @params[:page_key] = response.parsed_body["next_page_key"]
          get :index, params: @params
          expect(response.parsed_body).to eq({
            success: true,
            sales: expected_sales[per_page..].as_json(version: 2)
          }.as_json)
          total_found += response.parsed_body["sales"].size
          expect(total_found).to eq(expected_sales.size)

          # It should also work in the same way with the deprecated `page` param:
          @params.delete(:page_key)
          @params[:page] = 1
          get :index, params: @params
          expect(response.parsed_body).to eq({
            success: true,
            sales: expected_sales.first(per_page).as_json(version: 2),
            next_page_url: "/v2/sales.json?page_key=#{expected_page_key}",
            next_page_key: expected_page_key,
          }.as_json)
          total_found = response.parsed_body["sales"].size

          @params[:page] = 2
          get :index, params: @params
          expect(response.parsed_body).to eq({
            success: true,
            sales: expected_sales[per_page..].as_json(version: 2)
          }.as_json)
          total_found += response.parsed_body["sales"].size
          expect(total_found).to eq(expected_sales.size)
        end
      end

      it "returns the full page the API documents, so a large history costs few requests" do
        expect(Api::V2::SalesController::RESULTS_PER_PAGE).to eq(100)
        create_list(:purchase, Api::V2::SalesController::RESULTS_PER_PAGE, link: @product)
        expected_total = @seller.sales.for_sales_api.count

        get :index, params: @params
        expect(response.parsed_body["sales"].size).to eq(Api::V2::SalesController::RESULTS_PER_PAGE)
        expect(response.parsed_body["next_page_key"]).to be_present

        @params[:page_key] = response.parsed_body["next_page_key"]
        get :index, params: @params
        expect(response.parsed_body["sales"].size).to eq(expected_total - Api::V2::SalesController::RESULTS_PER_PAGE)
      end

      it "returns the correct link to the next pages from second page onwards" do
        stub_const("Api::V2::SalesController::RESULTS_PER_PAGE", 5)
        per_page = Api::V2::SalesController::RESULTS_PER_PAGE
        create_list(:purchase, (per_page * 3), link: @product)
        expected_sales = @seller.sales.for_sales_api.order(created_at: :desc, id: :desc).to_a

        @params[:page_key] = "#{expected_sales[per_page].created_at.to_fs(:usec)}-#{ObfuscateIds.encrypt_numeric(expected_sales[per_page].id)}"
        get :index, params: @params

        expected_page_key = "#{expected_sales[per_page * 2].created_at.to_fs(:usec)}-#{ObfuscateIds.encrypt_numeric(expected_sales[per_page * 2].id)}"
        expected_next_page_url = "/v2/sales.json?page_key=#{expected_page_key}"

        expect(response.parsed_body["next_page_url"]).to eq expected_next_page_url
      end

      it "does not return sales outside of date range" do
        @params.merge!(after: 5.days.ago.strftime("%Y-%m-%d"), before: 2.days.ago.strftime("%Y-%m-%d"))
        create(:purchase, link: @product, created_at: 7.days.ago)
        in_range_purchase = create(:purchase, link: @product, created_at: 3.days.ago)
        get :index, params: @params
        expect(response.parsed_body).to eq({
          success: true,
          sales: [in_range_purchase.as_json(version: 2)]
        }.as_json)
      end

      it "filters sales by email if one is specified" do
        create(:purchase, link: @product, created_at: 7.days.ago)
        create(:purchase, link: @product, created_at: 3.days.ago)
        expected_sale = create(:purchase, link: @product, created_at: 3.days.ago)

        @params.merge!(after: 5.days.ago.strftime("%Y-%m-%d"),
                       before: 2.days.ago.strftime("%Y-%m-%d"),
                       email: "  #{expected_sale.email}  ")
        get :index, params: @params

        expect(response.parsed_body).to eq({
          success: true,
          sales: [expected_sale.as_json(version: 2)]
        }.as_json)
      end

      it "filters sales by order_id if one is specified" do
        create(:purchase, link: @product, created_at: 3.days.ago)
        expected_sale = create(:purchase, link: @product, created_at: 2.days.ago)

        @params.merge!(order_id: expected_sale.external_id_numeric)
        get :index, params: @params

        expect(response.parsed_body).to eq({
          success: true,
          sales: [expected_sale.as_json(version: 2)]
        }.as_json)
      end

      it "filters sales by customer name (case-insensitive, partial match) when name is specified" do
        matching_purchase = create(:purchase, purchaser: @purchaser, link: @product, full_name: "Ada Lovelace")
        create(:purchase, purchaser: @purchaser, link: @product, full_name: "Grace Hopper")

        get :index, params: @params.merge(name: "ada")

        expect(response.parsed_body).to eq({
          success: true,
          sales: [matching_purchase.as_json(version: 2)]
        }.as_json)
      end

      it "filters sales by license key when license_key is specified" do
        @product.update!(is_licensed: true)
        matching_purchase = create(:purchase, purchaser: @purchaser, link: @product)
        matching_purchase.create_license!
        other_purchase = create(:purchase, purchaser: @purchaser, link: @product)
        other_purchase.create_license!

        get :index, params: @params.merge(license_key: matching_purchase.license.serial.downcase)

        expect(response.parsed_body).to eq({
          success: true,
          sales: [matching_purchase.as_json(version: 2)]
        }.as_json)
      end

      it "returns the gift sender sale when license_key belongs to a gifted purchase" do
        @product.update!(is_licensed: true)
        sender = create(:purchase, :gift_sender, purchaser: @purchaser, link: @product)
        giftee = create(:purchase, :gift_receiver, link: @product, seller: @seller, price_cents: 0)
        create(:gift, link: @product, gifter_purchase: sender, giftee_purchase: giftee,
                      gifter_email: sender.email, giftee_email: giftee.email)
        giftee.create_license!

        get :index, params: @params.merge(license_key: giftee.license.serial)

        expect(response.parsed_body["success"]).to eq(true)
        expect(response.parsed_body["sales"].map { _1["id"] }).to eq([sender.external_id])
        expect(response.parsed_body["sales"].first["license_key"]).to eq(giftee.license.serial)
        expect(response.parsed_body["sales"].map { _1["id"] }).not_to include(giftee.external_id)
      end

      it "returns the gift sender sale for a gifted license_key on the deprecated page path" do
        @product.update!(is_licensed: true)
        sender = create(:purchase, :gift_sender, purchaser: @purchaser, link: @product)
        giftee = create(:purchase, :gift_receiver, link: @product, seller: @seller, price_cents: 0)
        create(:gift, link: @product, gifter_purchase: sender, giftee_purchase: giftee,
                      gifter_email: sender.email, giftee_email: giftee.email)
        giftee.create_license!

        get :index, params: @params.merge(license_key: giftee.license.serial, page: 1)

        expect(response.parsed_body["success"]).to eq(true)
        expect(response.parsed_body["sales"].map { _1["id"] }).to eq([sender.external_id])
        expect(response.parsed_body["sales"].first["license_key"]).to eq(giftee.license.serial)
      end

      describe "checkout_id" do
        before do
          Feature.activate_user(:sale_checkout_id, @seller)
          @order = create(:order, purchaser: @purchaser)
          @second_purchase = create(:purchase, purchaser: @purchaser, link: create(:product, user: @seller))
          @order.purchases << [@purchase, @second_purchase, @purchase_by_seller]
        end

        it "returns the same checkout_id on every sale of one checkout and omits it on the others" do
          get :index, params: @params

          checkout_ids = response.parsed_body["sales"].to_h { [_1["id"], _1["checkout_id"]] }
          expect(checkout_ids).to eq(
            @purchase.external_id => @order.external_id,
            @second_purchase.external_id => @order.external_id,
            @free_trial_purchase.external_id => nil
          )
          expect(response.parsed_body["sales"].find { _1["id"] == @free_trial_purchase.external_id }).not_to have_key("checkout_id")
        end

        it "omits checkout_id while the feature is off for the seller" do
          Feature.deactivate_user(:sale_checkout_id, @seller)

          get :index, params: @params

          expect(response.parsed_body["sales"].size).to eq(3)
          expect(response.parsed_body["sales"]).to all(satisfy { !_1.key?("checkout_id") })
        end

        [{}, { page: 1 }].each do |paging|
          it "returns only the seller's own sales of that checkout, with the products of a bundle, when paging with #{paging.presence || "page_key"}" do
            bundle_product_purchase = create(:purchase, link: create(:product, user: @seller), is_bundle_product_purchase: true)
            BundleProductPurchase.create!(bundle_purchase: @second_purchase, product_purchase: bundle_product_purchase)

            get :index, params: @params.merge(checkout_id: @order.external_id, **paging)

            expect(response.parsed_body["sales"].map { _1["id"] }).to match_array(
              [@purchase, @second_purchase, bundle_product_purchase].map(&:external_id)
            )
            expect(response.parsed_body["sales"].map { _1["checkout_id"] }.uniq).to eq([@order.external_id])
          end

          it "returns no sales for a checkout without any of the seller's sales when paging with #{paging.presence || "page_key"}" do
            get :index, params: @params.merge(checkout_id: create(:order).external_id, **paging)

            expect(response.parsed_body).to include("success" => true, "sales" => [])
          end
        end

        ["", "not-a-checkout", ["x"], { a: "b" }].each do |checkout_id|
          it "returns a 400 error when checkout_id is #{checkout_id.inspect}" do
            get :index, params: @params.merge(checkout_id:)

            expect(response).to have_http_status(:bad_request)
            expect(response.parsed_body["error"]).to eq("Invalid checkout ID.")
          end
        end

        it "keeps the filter in the URL of the next page" do
          stub_const("Api::V2::SalesController::RESULTS_PER_PAGE", 1)

          get :index, params: @params.merge(checkout_id: @order.external_id)

          next_params = Rack::Utils.parse_query(URI.parse(response.parsed_body["next_page_url"]).query)
          expect(next_params["checkout_id"]).to eq(@order.external_id)
        end

        it "reads the orders of bundle products in batches" do
          2.times do
            bundle_purchase = create(:purchase, link: create(:product, user: @seller))
            product_purchase = create(:purchase, link: create(:product, user: @seller), is_bundle_product_purchase: true)
            BundleProductPurchase.create!(bundle_purchase:, product_purchase:)
            create(:order).purchases << bundle_purchase
          end
          query_counts = Hash.new(0)
          callback = lambda do |_name, _start, _finish, _id, payload|
            table = payload[:sql].to_s[/FROM [`](\w+)[`]/, 1]
            query_counts[table] += 1 if table
          end

          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get :index, params: @params }

          expect(response.parsed_body["sales"].count { _1["checkout_id"] }).to eq(6)
          # One batch for the listed sales and one for the bundles they belong to.
          expect(query_counts.fetch("orders", 0)).to be <= 2
          expect(query_counts.fetch("order_purchases", 0)).to be <= 2
          expect(query_counts.fetch("bundle_product_purchases", 0)).to be <= 1
        end
      end

      it "does not list gift-receiver purchases when license_key is absent" do
        create(:purchase, :gift_receiver, link: @product, seller: @seller, price_cents: 0)

        get :index, params: @params

        expect(response.parsed_body["sales"].map { _1["id"] }).to match_array(
          [@purchase, @free_trial_purchase].map(&:external_id)
        )
      end

      it "returns a 400 error when the page_key query times out" do
        allow(WithMaxExecutionTime).to receive(:timeout_queries).and_raise(WithMaxExecutionTime::QueryTimeoutError)

        get :index, params: @params
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Query timed out. Try narrowing your date range with 'after'/'before' or filtering by product_id."
        }.as_json)
      end

      it "runs the page_key query inside a query timeout guard" do
        expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 15).and_call_original

        get :index, params: @params
        expect(response.code).to eq "200"
      end

      it "uses the Redis-configured timeout for the page_key query when set" do
        $redis.set(RedisKey.api_v2_sales_page_key_query_timeout, 42)
        expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 42).and_call_original

        get :index, params: @params
        expect(response.code).to eq "200"
      ensure
        $redis.del(RedisKey.api_v2_sales_page_key_query_timeout)
      end

      it "falls back to the default timeout when the Redis read stalls" do
        allow($redis).to receive(:get).and_call_original
        allow($redis).to receive(:get).with(RedisKey.api_v2_sales_page_key_query_timeout)
          .and_raise(Redis::TimeoutError.new("Waited 1.0 seconds"))
        expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 15).and_call_original

        get :index, params: @params

        expect(response.code).to eq "200"
      end

      it "falls back to the default timeout on the deprecated page path when the Redis read stalls" do
        allow($redis).to receive(:get).and_call_original
        allow($redis).to receive(:get).with(RedisKey.api_v2_sales_deprecated_pagination_query_timeout)
          .and_raise(RedisClient::Error.new("Waited 1.0 seconds"))
        expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 15).and_call_original

        get :index, params: @params.merge(page: 1)

        expect(response.code).to eq "200"
      end

      it "returns a 400 error if date format is incorrect" do
        @params.merge!(after: "394293")
        get :index, params: @params
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'after'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
      end

      it "returns a 400 error when the after or before date is a non-scalar param" do
        @params.merge!(after: ["2026-01-01"])
        get :index, params: @params
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'after'. Dates must be in the format YYYY-MM-DD."
        }.as_json)

        @params.delete(:after)
        @params.merge!(before: { a: "1" })
        get :index, params: @params
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'before'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
      end

      it "returns a 400 error for non-scalar string filters instead of dropping them" do
        { email: "email", name: "name", license_key: "license_key" }.each do |key, label|
          get :index, params: @params.merge(key => ["ABC"])

          expect(response.code).to eq "400"
          expect(response.parsed_body).to eq({ status: 400, error: "Invalid #{label}." }.as_json)
        end
      end

      it "returns a 400 error for a non-scalar order_id or page_key" do
        get :index, params: @params.merge(order_id: ["1"])
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({ status: 400, error: "Invalid order ID." }.as_json)

        get :index, params: @params.merge(page_key: ["a-b"])
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({ status: 400, error: "Invalid page_key." }.as_json)
      end

      it "returns a 400 error if page number is invalid" do
        @params.merge!(page: "e3")
        get :index, params: @params
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid page number. Page numbers start at 1."
        }.as_json)
      end

      it "returns a 400 error if the page number is too large for the SQL offset" do
        @params.merge!(page: "20261020143608000000-690371289")
        get :index, params: @params
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid page number. Page numbers start at 1."
        }.as_json)
      end

      it "accepts the largest page within the signed 64-bit offset range" do
        # The ceiling is derived from RESULTS_PER_PAGE, so compute it rather than hardcoding an
        # offset that only holds for one page size: MAX_DEPRECATED_PAGE's offset fits the signed
        # 64-bit range, the next page's offset does not.
        @params.merge!(page: Api::V2::SalesController::MAX_DEPRECATED_PAGE.to_s)
        get :index, params: @params

        expect(response.code).to eq "200"
      end

      it "returns a 400 error for the first page past the signed 64-bit offset range" do
        @params.merge!(page: (Api::V2::SalesController::MAX_DEPRECATED_PAGE + 1).to_s)
        get :index, params: @params
        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid page number. Page numbers start at 1."
        }.as_json)
      end

      it "treats a nested page param as the first deprecated page" do
        get :index, params: @params.merge(page: { size: "100" })

        sales_json = [@purchase.as_json(version: 2), @free_trial_purchase.as_json(version: 2)].map(&:as_json)
        expect(response.code).to eq "200"
        expect(response.parsed_body).to include({ success: true, sales: match_array(sales_json) })
      end

      it "filters sales by product if one is specified" do
        matching_product = create(:product, user: @seller)
        matching_purchase = create(:purchase, purchaser: @purchaser, link: matching_product)
        create(:purchase, purchaser: @purchaser, link: @product)

        travel(1.second) do
          get :index, params: @params.merge(product_id: matching_product.external_id)
        end
        expect(response.parsed_body).to eq({
          success: true,
          sales: [matching_purchase.as_json(version: 2)]
        }.as_json)
      end

      it "returns empty result set when filtered by non-existing product ID" do
        get :index, params: @params.merge(product_id: ObfuscateIds.encrypt(0))
        expect(response.parsed_body).to eq({
          success: true,
          sales: []
        }.as_json)
      end

      it "returns empty result set when filtered by non-existing purchase ID" do
        get :index, params: @params.merge(order_id: 0)

        expect(response.parsed_body).to eq({
          success: true,
          sales: []
        }.as_json)
      end

      it "returns a 400 error if order_id ID cannot be decrypted" do
        get :index, params: @params.merge(order_id: "invalid base64")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid order ID."
        }.as_json)
      end

      it "returns the correct dispute information" do
        # We have a filter in the controller so the purchases for today are not added
        @params.merge!(before: 1.day.from_now)

        get :index, params: @params
        # Assert that the response has dispute_won and disputed = false
        sale_json = response.parsed_body["sales"].find { |s| s["id"] == @purchase.external_id }
        expect(sale_json).to include("disputed" => false, "dispute_won" => false)

        # Mark purchase as disputed
        @purchase.update!(chargeback_date: Time.current)
        get :index, params: @params
        sale_json = response.parsed_body["sales"].find { |s| s["id"] == @purchase.external_id }
        expect(sale_json).to include("disputed" => true, "dispute_won" => false)

        # Mark purchase as dispute reversed
        @purchase.update!(chargeback_reversed: true)
        get :index, params: @params
        sale_json = response.parsed_body["sales"].find { |s| s["id"] == @purchase.external_id }
        expect(sale_json).to include("disputed" => true, "dispute_won" => true)
      end
    end

    describe "when logged in with public scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_public")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        get :index, params: @params
        expect(response.code).to eq "403"
      end
    end

    it "grants access with the account scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "account")
      get :index, params: { access_token: token.token }
      expect(response).to be_successful
    end
  end

  describe "GET 'show'" do
    before do
      @product = create(:product, user: @seller)
      @params = { id: @purchase.external_id }
    end

    describe "when logged in with sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_sales")
        @params.merge!(access_token: @token.token)
      end

      it "returns a sale that belongs to the seller" do
        get :show, params: @params
        expect(response.parsed_body).to eq({
          success: true,
          sale: @purchase.as_json(version: 2)
        }.as_json)
      end

      it "includes the checkout_id of the sale's checkout" do
        Feature.activate_user(:sale_checkout_id, @seller)
        order = create(:order, purchaser: @purchaser)
        order.purchases << @purchase

        get :show, params: @params

        expect(response.parsed_body["sale"]["checkout_id"]).to eq(order.external_id)
      end

      it "includes the devices of the license key when the seller set a device limit" do
        Feature.activate_user(:license_device_limit, @seller)
        @purchase.link.update!(is_licensed: true)
        device = create(:license_device, license: create(:license, link: @purchase.link, purchase: @purchase), name: "MacBook Pro")

        get :show, params: @params
        expect(response.parsed_body["sale"].keys.grep(/\Alicense_device/)).to be_empty

        @purchase.link.update!(license_device_limit: 3)
        get :show, params: @params
        expect(response.parsed_body["sale"]).to include(
          "license_device_limit" => 3,
          "license_device_count" => 1,
          "license_devices" => [
            { "id" => device.external_id, "name" => "MacBook Pro", "last_seen_at" => device.last_seen_at.iso8601, "removed" => false },
          ]
        )

        stub_const("#{described_class}::MAX_LICENSE_DEVICES", 1)
        create(:license_device, license: device.license, name: "Studio iMac", last_seen_at: 1.day.ago)
        get :show, params: @params
        expect(response.parsed_body["sale"]).to include("license_device_count" => 2, "license_devices" => [include("name" => "MacBook Pro")])
      end

      it "includes invoice_url in the response" do
        get :show, params: @params

        expect(response.parsed_body["sale"]["invoice_url"]).to eq(
          Rails.application.routes.url_helpers.new_purchase_invoice_url(
            @purchase.external_id,
            email: @purchase.email,
            host: UrlService.domain_with_protocol
          )
        )
      end

      it "includes web CSV parity fields in the response" do
        add_web_csv_api_fields(@purchase)

        get :show, params: @params

        expect(response.parsed_body["sale"]).to include(
          "utm_source" => "newsletter",
          "tip_cents" => 350,
          "tax_cents" => 123,
          "payment_processor" => "stripe_connect",
          "processor_transaction_id" => "ch_123",
          "sent_abandoned_cart_email" => true
        )
      end

      it "includes the buyer's URL parameters when the sale carries them" do
        @purchase.url_parameters = { "gclid" => "abc123" }
        @purchase.save!

        get :show, params: @params

        expect(response.parsed_body["sale"]["url_params"]).to eq("gclid" => "abc123")
      end

      it "omits url_params from a sale that carries none" do
        get :show, params: @params

        expect(response.parsed_body["sale"]).not_to have_key("url_params")
      end

      it "omits the rating and message of a review soft-deleted by a full refund" do
        review = create(:product_review, purchase: @purchase, rating: 5, message: "Worth it")
        @purchase.update!(stripe_refunded: true)
        expect(review.reload).to be_deleted

        get :show, params: @params

        expect(response.parsed_body["sale"]).to include("product_rating" => nil)
        expect(response.parsed_body["sale"]).not_to have_key("review")
      end

      it "omits buyer_presentment for canonical-currency sales" do
        get :show, params: @params

        expect(response.parsed_body["sale"]).not_to have_key("buyer_presentment")
      end

      it "returns the sale's listed currency, which is the currency a refund amount_cents is read in" do
        get :show, params: @params

        expect(response.parsed_body["sale"]["currency"]).to eq "usd"
      end

      it "returns the listed currency for a sale priced in a zero-decimal currency" do
        jpy_product = create(:product, user: @seller, price_currency_type: "jpy", price_cents: 3_000)
        jpy_purchase = create(:purchase, link: jpy_product, seller: @seller, displayed_price_currency_type: "jpy")

        get :show, params: @params.merge(id: jpy_purchase.external_id)

        expect(response.parsed_body["sale"]["currency"]).to eq "jpy"
      end

      # The refund endpoint scales amount_cents by the currency recorded on the
      # PURCHASE, so a seller who relists the product in another currency must not
      # change what an old sale reports — the product's current currency would
      # scale a refund on this sale by 100 instead of 1.
      it "reports the currency recorded on the sale, not the product's current one" do
        jpy_product = create(:product, user: @seller, price_currency_type: "jpy", price_cents: 3_000)
        jpy_purchase = create(:purchase, link: jpy_product, seller: @seller, displayed_price_currency_type: "jpy")
        jpy_product.update_columns(price_currency_type: "usd")

        expect(jpy_purchase.reload.link.price_currency_type).to eq "usd"

        get :show, params: @params.merge(id: jpy_purchase.external_id)

        expect(response.parsed_body["sale"]["currency"]).to eq "jpy"
      end

      it "omits the currency field from version 1 serializations" do
        expect(@purchase.as_json).not_to have_key(:currency)
      end

      it "includes buyer_presentment fields when the purchase has a presentment record" do
        # Values reconcile with the documented fx_rate direction (USD per 1 CAD;
        # canonical USD divided by the rate gives buyer-currency amounts): the
        # purchase's canonical 100_00 USD total / 0.8 = 12_500 CAD, and each CAD
        # component times 0.8 maps back to a whole USD-cent amount.
        presentment = create(:purchase_presentment, purchase: @purchase,
                                                    presentment_currency: Currency::CAD,
                                                    presentment_price_cents: 11_250,
                                                    presentment_tip_cents: 7_50,
                                                    presentment_seller_tax_cents: 5_00,
                                                    presentment_gumroad_tax_cents: 0,
                                                    presentment_shipping_cents: 0,
                                                    presentment_total_cents: 12_500,
                                                    presentment_gumroad_amount_cents: 1_250)
        presentment.charge_presentment.update!(fx_rate: BigDecimal("0.800000000000000"))

        # An effective refund carrying a buyer-currency snapshot counts toward
        # refunded_cents; one without a snapshot (pre-feature refund) contributes 0.
        create(:refund, purchase: @purchase, amount_cents: 5_00).update!(
          json_data: { presentment_currency: Currency::CAD, presentment_amount_cents: 7_00 }
        )
        create(:refund, purchase: @purchase, amount_cents: 1_00)

        get :show, params: @params

        expect(response.parsed_body["sale"]["buyer_presentment"]).to eq(
          "currency" => Currency::CAD,
          "price_cents" => 11_250,
          "tip_cents" => 7_50,
          "seller_tax_cents" => 5_00,
          "gumroad_tax_cents" => 0,
          "shipping_cents" => 0,
          "total_cents" => 12_500,
          "fx_rate" => "0.8",
          "refunded_cents" => 7_00
        )
      end

      it "excludes terminally-failed reversed refunds from buyer_presentment refunded_cents" do
        create(:purchase_presentment, purchase: @purchase)
        refund = create(:refund, purchase: @purchase, amount_cents: 5_00, status: "failed")
        refund.update!(json_data: (refund.json_data || {}).merge(
          "presentment_currency" => Currency::CAD,
          "presentment_amount_cents" => 7_00,
          "balance_reversed_on_failure" => true
        ))

        get :show, params: @params

        expect(response.parsed_body["sale"]["buyer_presentment"]["refunded_cents"]).to eq(0)
      end

      it "includes license_uses in the response for a purchase with a license key" do
        @product.update!(is_licensed: true)
        purchase_with_license = create(:purchase, :with_license, purchaser: @purchaser, link: @product)
        purchase_with_license.license.update!(uses: 5)

        get :show, params: @params.merge(id: purchase_with_license.external_id)
        expect(response.parsed_body["sale"]["license_uses"]).to eq 5
      end

      it "does not return a sale that does not belong to the seller" do
        @params.merge!(id: @purchase_by_seller.external_id)
        get :show, params: @params
        expect(response.parsed_body).to eq({
          success: false,
          message: "The sale was not found."
        }.as_json)
      end
    end

    describe "when logged in with public scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_public")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        get :show, params: @params
        expect(response.code).to eq "403"
      end
    end

    it "grants access with the account scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "account")
      get :show, params: { id: @purchase.external_id, access_token: token.token }
      expect(response).to be_successful
    end
  end

  describe "POST 'export'" do
    before do
      @params = {}
      allow(Exports::PurchaseExportService).to receive(:export).and_return(false)
    end

    describe "when logged in with sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "queues a sales export for the current seller" do
        post :export, params: @params.merge(from: "2026-01-01", to: "2026-05-21", product_id: @product.external_id)

        expect(response.parsed_body).to eq({
          success: true,
          status: "queued",
          recipient_email: @seller.email
        }.as_json)
        expect(Exports::PurchaseExportService).to have_received(:export).with(
          seller: @seller,
          recipient: @seller,
          filters: {
            start_time: "2026-01-01",
            end_time: "2026-05-21",
            product_ids: [@product.external_id]
          },
          force_async: true
        )
      end

      it "queues a sales export without optional filters" do
        post :export, params: @params

        expect(response.parsed_body).to eq({
          success: true,
          status: "queued",
          recipient_email: @seller.email
        }.as_json)
        expect(Exports::PurchaseExportService).to have_received(:export).with(
          seller: @seller,
          recipient: @seller,
          filters: {},
          force_async: true
        )
      end

      it "returns a 400 error if from date format is incorrect" do
        post :export, params: @params.merge(from: "394293")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'from'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
        expect(Exports::PurchaseExportService).not_to have_received(:export)
      end

      it "returns a 400 error when both dates are incorrectly formatted" do
        post :export, params: @params.merge(from: "394293", to: "invalid-date")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'from'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
        expect(Exports::PurchaseExportService).not_to have_received(:export)
      end

      it "returns a 400 error if to date format is incorrect" do
        post :export, params: @params.merge(to: "invalid-date")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'to'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
        expect(Exports::PurchaseExportService).not_to have_received(:export)
      end

      # A nested param arrives as `ActionController::Parameters`, which `Date.strptime` answers with
      # a `TypeError` rather than the `Date::Error` the rescue above catches, so it used to answer a
      # 500 on the caller's own token instead of the same 400 a malformed string gets.
      it "returns a 400 error if from is a nested param" do
        post :export, params: @params.merge(from: { a: "1" })

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'from'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
        expect(Exports::PurchaseExportService).not_to have_received(:export)
      end

      it "returns a 400 error if to is a repeated param" do
        post :export, params: @params.merge(to: ["2026-05-21"])

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'to'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
        expect(Exports::PurchaseExportService).not_to have_received(:export)
      end

      it "returns a 400 error if product ID is invalid" do
        post :export, params: @params.merge(product_id: "invalid base64")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid product ID."
        }.as_json)
        expect(Exports::PurchaseExportService).not_to have_received(:export)
      end
    end

    describe "when logged in with public scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_public")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        post :export, params: @params
        expect(response.code).to eq "403"
      end
    end

    it "grants access with the account scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "account")
      post :export, params: { access_token: token.token, format: :json }
      expect(response).to be_successful
    end
  end

  describe "GET 'summary'" do
    before do
      @params = {}
      @summary = {
        gross_cents: 0,
        net_cents: 0,
        units: 0,
        refunded_cents: 0,
        refunded_units: 0,
        currency: "usd",
        from: "2026-04-22",
        to: "2026-05-21"
      }
      allow(Api::V2::SalesSummary).to receive(:new).and_return(@summary)
    end

    describe "when logged in with sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "returns a sales summary for the requested date range and grouping" do
        get :summary, params: @params.merge(from: "2026-01-01", to: "2026-05-21", group_by: "month")

        expect(response.parsed_body).to eq({ success: true }.merge(@summary).as_json)
        expect(Api::V2::SalesSummary).to have_received(:new).with(
          seller: @seller,
          from: Date.new(2026, 1, 1),
          to: Date.new(2026, 5, 21),
          group_by: "month"
        )
      end

      it "defaults to the last 30 days in the seller's timezone" do
        @seller.update!(timezone: "Tokyo")

        travel_to(Time.utc(2026, 5, 21, 18)) do
          get :summary, params: @params
        end

        expect(Api::V2::SalesSummary).to have_received(:new).with(
          seller: @seller,
          from: Date.new(2026, 4, 23),
          to: Date.new(2026, 5, 22),
          group_by: nil
        )
      end

      it "defaults the end date to today in the seller's timezone when only from is provided" do
        travel_to(Time.utc(2026, 5, 21, 12)) do
          get :summary, params: @params.merge(from: "2026-05-01")
        end

        expect(Api::V2::SalesSummary).to have_received(:new).with(
          seller: @seller,
          from: Date.new(2026, 5, 1),
          to: Date.new(2026, 5, 21),
          group_by: nil
        )
      end

      it "returns a 400 error if from date format is incorrect" do
        get :summary, params: @params.merge(from: "394293")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'from'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
        expect(Api::V2::SalesSummary).not_to have_received(:new)
      end

      it "returns a 400 error if from is a nested param" do
        get :summary, params: @params.merge(from: { a: "1" })

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid date format provided in field 'from'. Dates must be in the format YYYY-MM-DD."
        }.as_json)
        expect(Api::V2::SalesSummary).not_to have_received(:new)
      end

      it "returns a 400 error if from is after to" do
        get :summary, params: @params.merge(from: "2026-05-22", to: "2026-05-21")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "'from' must be on or before 'to'."
        }.as_json)
        expect(Api::V2::SalesSummary).not_to have_received(:new)
      end

      it "accepts a date range wider than 366 days" do
        get :summary, params: @params.merge(from: "2025-01-01", to: "2026-05-21")

        expect(response.code).to eq "200"
        expect(Api::V2::SalesSummary).to have_received(:new).with(
          seller: @seller,
          from: Date.new(2025, 1, 1),
          to: Date.new(2026, 5, 21),
          group_by: nil
        )
      end

      it "returns a 400 error if group_by is invalid" do
        get :summary, params: @params.merge(group_by: "email")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Invalid group_by. Valid values are: product, day, week, month, hour."
        }.as_json)
        expect(Api::V2::SalesSummary).not_to have_received(:new)
      end

      it "returns a sales summary grouped by hour for a date range at the allowed maximum" do
        get :summary, params: @params.merge(from: "2026-05-14", to: "2026-05-21", group_by: "hour")

        expect(response.parsed_body).to eq({ success: true }.merge(@summary).as_json)
        expect(Api::V2::SalesSummary).to have_received(:new).with(
          seller: @seller,
          from: Date.new(2026, 5, 14),
          to: Date.new(2026, 5, 21),
          group_by: "hour"
        )
      end

      it "returns a 400 error if date range is too wide for hourly grouping" do
        get :summary, params: @params.merge(from: "2026-05-13", to: "2026-05-21", group_by: "hour")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Date range cannot exceed 7 days when grouping by hour."
        }.as_json)
        expect(Api::V2::SalesSummary).not_to have_received(:new)
      end

      it "returns a 400 error when grouping by hour with the default 30-day range" do
        get :summary, params: @params.merge(group_by: "hour")

        expect(response.code).to eq "400"
        expect(response.parsed_body).to eq({
          status: 400,
          error: "Date range cannot exceed 7 days when grouping by hour."
        }.as_json)
        expect(Api::V2::SalesSummary).not_to have_received(:new)
      end
    end

    describe "when logged in with public scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_public")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        get :summary, params: @params
        expect(response.code).to eq "403"
      end
    end

    it "grants access with the account scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "account")
      get :summary, params: { access_token: token.token, format: :json }
      expect(response).to be_successful
    end
  end

  describe "PUT 'mark_as_shipped'" do
    before do
      # Shipments only exist for orders that needed delivery (gumroad-private#1665).
      @purchase.link.update!(require_shipping: true)
      @params = { id: @purchase.external_id }
    end

    describe "when logged in with mark sales as shipped scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app,
                                                   resource_owner_id: @seller.id,
                                                   scopes: "mark_sales_as_shipped")
        @params.merge!(access_token: @token.token)
      end

      it "marks shipment as shipped" do
        # There is no shipment yet
        expect(@purchase.shipment).to eq nil

        # Mark shipment as shipped via API
        put :mark_as_shipped, params: @params

        # Reload to get the shipment info
        @purchase.reload

        expect(@purchase.shipment.shipped?).to eq true
        expect(@purchase.shipment.tracking_url).to eq nil

        expect(response.parsed_body["sale"]["shipped"]).to eq true
        expect(response.parsed_body["sale"]["tracking_url"]).to eq nil

        expect(response.parsed_body).to eq({
          success: true,
          sale: @purchase.as_json(version: 2)
        }.as_json)
      end

      it "marks shipment as shipped and includes tracking url" do
        tracking_url = "https://example.com/track"
        @params.merge!(tracking_url:)

        # There is no shipment yet
        expect(@purchase.shipment).to eq nil

        # Mark shipment as shipped via API
        put :mark_as_shipped, params: @params

        # Reload to get the shipment info
        @purchase.reload

        expect(@purchase.shipment.shipped?).to eq true
        expect(@purchase.shipment.tracking_url).to eq tracking_url

        expect(response.parsed_body["sale"]["shipped"]).to eq true
        expect(response.parsed_body["sale"]["tracking_url"]).to eq tracking_url

        expect(response.parsed_body).to eq({
          success: true,
          sale: @purchase.as_json(version: 2)
        }.as_json)
      end

      it "marks the sale shipped without a tracking URL when tracking_url is null" do
        put :mark_as_shipped, params: @params.merge(tracking_url: nil), as: :json

        expect(response.parsed_body["success"]).to be true
        expect(@purchase.reload.shipment.shipped?).to be true
        expect(@purchase.shipment.tracking_url).to be_nil
      end

      it "rejects a list without changing the existing shipment" do
        shipment = @purchase.create_shipment!(tracking_url: "https://example.com/original")

        put :mark_as_shipped, params: @params.merge(tracking_url: ["https://example.com/track"])

        expect(response.parsed_body).to eq({ "success" => false, "message" => "Tracking URL #{Shipment::VALID_TRACKING_LINK_MESSAGE}" })
        expect(shipment.reload.shipped?).to be false
        expect(shipment.tracking_url).to eq "https://example.com/original"
      end

      it "rejects tracking values that are not full URLs" do
        @params.merge!(tracking_url: "1Z999AA10123456784")

        put :mark_as_shipped, params: @params

        expect(response.parsed_body).to eq({
          success: false,
          message: "Tracking URL #{Shipment::VALID_TRACKING_LINK_MESSAGE}"
        }.as_json)
        expect(@purchase.reload.shipment).to eq nil
      end

      it "does not allow you to mark someone else's sale as shipped" do
        @params.merge!(id: @purchase_by_seller.external_id)
        put :mark_as_shipped, params: @params
        expect(response.parsed_body).to eq({
          success: false,
          message: "The sale was not found."
        }.as_json)
      end

      it "refuses to create a shipment when the product never required shipping" do
        @purchase.link.update!(require_shipping: false)

        put :mark_as_shipped, params: @params

        expect(response.parsed_body).to eq({
          success: false,
          message: "Purchase does not require shipping"
        }.as_json)
        expect(@purchase.reload.shipment).to be_nil
      end
    end

    describe "when logged in with view sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app,
                                                   resource_owner_id: @seller.id,
                                                   scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        put :mark_as_shipped, params: @params
        expect(response.code).to eq "403"
      end
    end
  end

  describe "PUT 'refund' with a JSON amount" do
    before do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "edit_sales")
      @params = { id: @purchase.external_id, access_token: token.token }
    end

    it "accepts a JSON number that represents whole cents" do
      expect_any_instance_of(Purchase).to receive(:refund!).with(refunding_user_id: @seller.id, amount: 19.99).and_return(true)

      put :refund, params: @params.merge(amount_cents: 1999.0), as: :json

      expect(response.parsed_body["success"]).to be true
    end

    it "accepts a form-encoded whole amount written as a decimal" do
      expect_any_instance_of(Purchase).to receive(:refund!).with(refunding_user_id: @seller.id, amount: 19.99).and_return(true)

      put :refund, params: @params.merge(amount_cents: "1999.0")

      expect(response.parsed_body["success"]).to be true
    end

    [[], {}, false, nil, "", "100x", 19.5, "19.5", 0.0, "0", -1].each do |amount|
      it "rejects #{amount.inspect} without calling refund!" do
        expect_any_instance_of(Purchase).not_to receive(:refund!)

        put :refund, params: @params.merge(amount_cents: amount), as: :json

        expect(response.parsed_body).to eq({ "success" => false, "message" => "Invalid amount." })
      end
    end
  end

  describe "PUT 'refund'", :vcr do
    before do
      @purchase = create(:purchase_in_progress, purchaser: @purchaser, link: @product, chargeable: create(:chargeable))
      @purchase.process!
      @purchase.update_balance_and_mark_successful!
      @params = { id: @purchase.external_id }
      allow_any_instance_of(User).to receive(:unpaid_balance_cents).and_return(1000_00)
    end

    describe "when logged in with edit_sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app,
                                                   resource_owner_id: @seller.id,
                                                   scopes: "edit_sales")
        @params.merge!(access_token: @token.token)
      end

      context "when request for a full refund" do
        it "refunds a sale fully" do
          expect(@purchase.price_cents).to eq 100_00
          expect(@purchase.refunded?).to be false

          put :refund, params: @params

          @purchase.reload
          expect(@purchase.refunded?).to be true
          expect(@purchase.refunds.last.refunding_user_id).to eq @product.user.id


          expect(response.parsed_body["sale"]["refunded"]).to eq true
          expect(response.parsed_body["sale"]["partially_refunded"]).to eq false
          expect(response.parsed_body["sale"]["amount_refundable_in_currency"]).to eq "0"

          expect(response.parsed_body).to eq({
            success: true,
            sale: @purchase.as_json(version: 2)
          }.as_json)
        end
      end

      context "when request for a partial refund" do
        it "refunds partially if refund amount is a fraction of the sale price" do
          expect(@purchase.price_cents).to eq 100_00
          expect(@purchase.refunded?).to be false

          put :refund, params: @params.merge(amount_cents: 50_50)

          @purchase.reload
          expect(@purchase.refunded?).to be false
          expect(@purchase.stripe_partially_refunded?).to be true


          expect(response.parsed_body["sale"]["refunded"]).to eq false
          expect(response.parsed_body["sale"]["partially_refunded"]).to eq true
          expect(response.parsed_body["sale"]["amount_refundable_in_currency"]).to eq "49.50"

          expect(response.parsed_body).to eq({
            success: true,
            sale: @purchase.as_json(version: 2)
          }.as_json)
        end

        it "refunds fully if refund amount matches the price of the sale" do
          expect(@purchase.price_cents).to eq 100_00
          expect(@purchase.refunded?).to be false

          put :refund, params: @params.merge(amount_cents: 100_00)

          @purchase.reload
          expect(@purchase.refunded?).to be true
          expect(@purchase.stripe_partially_refunded?).to be false


          expect(response.parsed_body["sale"]["refunded"]).to eq true
          expect(response.parsed_body["sale"]["partially_refunded"]).to eq false
          expect(response.parsed_body["sale"]["amount_refundable_in_currency"]).to eq "0"

          expect(response.parsed_body).to eq({
            success: true,
            sale: @purchase.as_json(version: 2)
          }.as_json)
        end

        it "correctly processes multiple partial refunds" do
          expect(@purchase.price_cents).to eq 100_00
          expect(@purchase.refunded?).to be false

          put :refund, params: @params.merge(amount_cents: 40_00)

          @purchase.reload
          expect(@purchase.refunded?).to be false
          expect(@purchase.stripe_partially_refunded?).to be true
          expect(@purchase.amount_refundable_cents).to eq 60_00

          put :refund, params: @params.merge(amount_cents: 40_00)

          @purchase.reload
          expect(@purchase.refunded?).to be false
          expect(@purchase.stripe_partially_refunded?).to be true
          expect(@purchase.amount_refundable_cents).to eq 20_00

          put :refund, params: @params.merge(amount_cents: 40_00)


          expect(response.parsed_body).to eq({
            success: false,
            message: "Refund amount cannot be greater than the purchase price."
          }.as_json)

          @purchase.reload
          expect(@purchase.amount_refundable_cents).to eq 20_00
        end

        it "rejects a non-scalar amount_cents without refunding" do
          put :refund, params: @params.merge(amount_cents: ["50"])

          expect(response.parsed_body["success"]).to eq false
          expect(@purchase.reload.refunded?).to be false
        end

        it "does nothing if refund amount is negative" do
          expect(@purchase.refunded?).to be false

          expect_any_instance_of(Purchase).not_to receive(:refund!)
          put :refund, params: @params.merge(amount_cents: -1)

          @purchase.reload
          expect(@purchase.refunded?).to be false
          expect(@purchase.stripe_partially_refunded?).to be false


          expect(response.parsed_body).to eq({
            success: false,
            message: "Invalid amount."
          }.as_json)
        end

        it "does nothing if refund amount is too high" do
          expect(@purchase.price_cents).to eq 100_00
          expect(@purchase.refunded?).to be false

          put :refund, params: @params.merge(amount_cents: 100_00 + 1_00)

          @purchase.reload
          expect(@purchase.refunded?).to be false
          expect(@purchase.stripe_partially_refunded?).to be false


          expect(response.parsed_body).to eq({
            success: false,
            message: "Refund amount cannot be greater than the purchase price."
          }.as_json)
        end

        context "when product is sold in a single unit currency type" do
          before do
            @product.update!(price_currency_type: "jpy", price_cents: 1000)
            @jpy_purchase = create(:purchase_in_progress,
                                   link: @product,
                                   seller: @product.user,
                                   price_cents: 914,
                                   total_transaction_cents: 100,
                                   fee_cents: 54,
                                   displayed_price_cents: 1000,
                                   displayed_price_currency_type: "jpy",
                                   rate_converted_to_usd: "109.383",
                                   chargeable: create(:chargeable))
            @jpy_purchase.process!
            @jpy_purchase.mark_successful!
          end

          it "does not divide by 100 for JPY (unit_scaling_factor is 1)" do
            expect_any_instance_of(Purchase).to receive(:refund!).with(refunding_user_id: @seller.id, amount: 500.0).and_return(true)

            put :refund, params: @params.merge(id: @jpy_purchase.external_id, amount_cents: 500)

            expect(response.parsed_body["success"]).to eq true
          end

          it "divides by 100 for USD purchases" do
            expect_any_instance_of(Purchase).to receive(:refund!).with(refunding_user_id: @seller.id, amount: 50.50).and_return(true)

            put :refund, params: @params.merge(id: @purchase.external_id, amount_cents: 5050)

            expect(response.parsed_body["success"]).to eq true
          end
        end

        it "does nothing if refund amount is more than the available balance" do
          allow_any_instance_of(User).to receive(:unpaid_balance_cents).and_return(99_99)

          expect(@purchase.price_cents).to eq 100_00
          expect(@purchase.refunded?).to be false

          put :refund, params: @params

          @purchase.reload
          expect(@purchase.refunded?).to be false
          expect(@purchase.stripe_partially_refunded?).to be false


          expect(response.parsed_body).to eq({
            success: false,
            message: "Your balance is insufficient to process this refund."
          }.as_json)
        end
      end

      it "does not refund an already refunded sale" do
        refunded_purchase = create(:refunded_purchase, purchaser: @purchaser, link: @product)

        put :refund, params: @params.merge(id: refunded_purchase.external_id)

        expect(response.parsed_body).to eq({
          success: false,
          message: "Purchase is already refunded."
        }.as_json)
      end

      it "does not refund a chargebacked sale" do
        disputed_purchase = create(:disputed_purchase, purchaser: @purchaser, link: @product)
        disputed_purchase.process!

        put :refund, params: @params.merge(id: disputed_purchase.external_id)

        expect(response.parsed_body).to eq({
          success: false,
          message: Purchase::Refundable::ACTIVE_DISPUTE_REFUND_ERROR_MESSAGE
        }.as_json)
      end

      it "does not refund if the sale is not successful" do
        in_progress_purchase = create(:purchase_in_progress, purchaser: @purchaser, link: @product)

        put :refund, params: @params.merge(id: in_progress_purchase.external_id)

        expect(response.parsed_body).to eq({
          success: false,
          message: Purchase::Refundable::PROCESSOR_REJECTED_REFUND_ERROR_MESSAGE
        }.as_json)
      end

      it "does not refund a free purchase" do
        free_purchase = create(:free_purchase, purchaser: @purchaser, link: @product)

        put :refund, params: @params.merge(id: free_purchase.external_id)

        expect(response.parsed_body).to eq({
          success: false,
          message: Purchase::Refundable::NOTHING_TO_REFUND_ERROR_MESSAGE
        }.as_json)
      end

      it "does not allow to refund someone else's sale" do
        put :refund, params: @params.merge(id: @purchase_by_seller.external_id)
        expect(response.parsed_body).to eq({
          success: false,
          message: "The sale was not found."
        }.as_json)
      end
    end

    describe "when logged in with refund_sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app,
                                                   resource_owner_id: @seller.id,
                                                   scopes: "refund_sales")
        @params.merge!(access_token: @token.token)
      end

      context "when request for a full refund" do
        it "refunds a sale fully" do
          expect(@purchase.price_cents).to eq 100_00
          expect(@purchase.refunded?).to be false

          put :refund, params: @params

          @purchase.reload
          expect(@purchase.refunded?).to be true
          expect(@purchase.refunds.last.refunding_user_id).to eq @product.user.id


          expect(response.parsed_body["sale"]["refunded"]).to eq true
          expect(response.parsed_body["sale"]["partially_refunded"]).to eq false
          expect(response.parsed_body["sale"]["amount_refundable_in_currency"]).to eq "0"

          expect(response.parsed_body).to eq({
            success: true,
            sale: @purchase.as_json(version: 2)
          }.as_json)
        end
      end
    end

    describe "when logged in with view_sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app,
                                                   resource_owner_id: @seller.id,
                                                   scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        put :refund, params: @params
        expect(response.code).to eq "403"
      end
    end
  end

  describe "POST 'resend_receipt'" do
    before do
      @sale = create(:purchase, seller: @seller, link: @product)
      @params = { id: @sale.external_id }
    end

    describe "when logged in with edit_sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "edit_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "resends the receipt" do
        post :resend_receipt, params: @params
        expect(response).to be_successful
        expect(response.parsed_body["success"]).to be true
        expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@sale.id, true).on("critical")
      end

      it "returns a retry window when the seller reaches the daily limit" do
        allow(ReceiptResendThrottle).to receive(:check!).and_raise(ReceiptResendThrottle::Exceeded.new(120))

        post :resend_receipt, params: @params

        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["Retry-After"]).to eq("120")
        expect(response.parsed_body).to include("success" => false, "retry_after" => 120)
        expect(SendPurchaseReceiptJob.jobs.size).to eq(0)
      end

      it "resends the receipt when the cache Redis is unreachable" do
        allow($redis).to receive(:eval).and_raise(RedisClient::CannotConnectError)

        post :resend_receipt, params: @params

        expect(response).to be_successful
        expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@sale.id, true).on("critical")
      end

      it "returns a not found error when sale does not exist" do
        @params[:id] = "non-existent"
        post :resend_receipt, params: @params
        expect(response).to be_successful
        expect(response.parsed_body["success"]).to be false
        expect(response.parsed_body["message"]).to eq("The sale was not found.")
      end

      it "returns a not found error when sale belongs to another user" do
        other_user = create(:user)
        other_product = create(:product, user: other_user)
        other_sale = create(:purchase, seller: other_user, link: other_product)
        @params[:id] = other_sale.external_id
        post :resend_receipt, params: @params
        expect(response).to be_successful
        expect(response.parsed_body["success"]).to be false
        expect(response.parsed_body["message"]).to eq("The sale was not found.")
      end
    end

    describe "when logged in with incorrect scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        post :resend_receipt, params: @params
        expect(response.code).to eq "403"
      end
    end
  end

  describe "PUT 'revoke_access'" do
    before do
      @sale = create(:purchase, seller: @seller, link: @product)
      @params = { id: @sale.external_id }
    end

    describe "when logged in with edit_sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "edit_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "revokes access and returns the updated sale" do
        put :revoke_access, params: @params

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to eq(true)
        expect(response.parsed_body["sale"]["id"]).to eq(@sale.external_id)
        expect(response.parsed_body["sale"]["access_revoked"]).to eq(true)
        expect(@sale.reload.is_access_revoked).to eq(true)
      end

      it "does not refund the sale" do
        put :revoke_access, params: @params

        expect(@sale.reload.refunded?).to eq(false)
      end

      it "returns a not found error when sale does not exist" do
        @params[:id] = "non-existent"
        put :revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("The sale was not found.")
      end

      it "returns a not found error when sale belongs to another user" do
        other_user = create(:user)
        other_product = create(:product, user: other_user)
        other_sale = create(:purchase, seller: other_user, link: other_product)
        @params[:id] = other_sale.external_id
        put :revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("The sale was not found.")
        expect(other_sale.reload.is_access_revoked).to eq(false)
      end

      it "refuses an already-revoked sale" do
        @sale.update!(is_access_revoked: true)
        put :revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Access cannot be revoked for this sale.")
      end

      it "refuses a refunded sale" do
        allow_any_instance_of(Purchase).to receive(:refunded?).and_return(true)
        put :revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Access cannot be revoked for this sale.")
        expect(@sale.reload.is_access_revoked).to eq(false)
      end

      it "refuses a physical sale" do
        physical_product = create(:physical_product, user: @seller)
        physical_sale = create(:physical_purchase, link: physical_product, seller: @seller)
        @params[:id] = physical_sale.external_id
        put :revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Access cannot be revoked for this sale.")
        expect(physical_sale.reload.is_access_revoked).to eq(false)
      end

      it "refuses a subscription sale" do
        membership_product = create(:membership_product, user: @seller)
        subscription = create(:subscription, link: membership_product, seller: @seller)
        subscription_sale = create(:purchase, link: membership_product, seller: @seller, subscription:, is_original_subscription_purchase: true)
        @params[:id] = subscription_sale.external_id
        put :revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Access cannot be revoked for this sale.")
        expect(subscription_sale.reload.is_access_revoked).to eq(false)
      end
    end

    describe "when logged in with incorrect scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        put :revoke_access, params: @params
        expect(response.code).to eq "403"
        expect(@sale.reload.is_access_revoked).to eq(false)
      end
    end

    it "refuses a broad account-scope token without edit_sales" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "account")

      put :revoke_access, params: @params.merge(format: :json, access_token: token.token)

      expect(response).to have_http_status(:forbidden)
      expect(@sale.reload.is_access_revoked).to eq(false)
    end
  end

  describe "PUT 'undo_revoke_access'" do
    before do
      @sale = create(:purchase, seller: @seller, link: @product, is_access_revoked: true)
      @params = { id: @sale.external_id }
    end

    describe "when logged in with edit_sales scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "edit_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "restores access and returns the updated sale" do
        put :undo_revoke_access, params: @params

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to eq(true)
        expect(response.parsed_body["sale"]["access_revoked"]).to eq(false)
        expect(@sale.reload.is_access_revoked).to eq(false)
      end

      it "refuses a sale whose access is not revoked" do
        @sale.update!(is_access_revoked: false)
        put :undo_revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Access is not revoked for this sale.")
      end

      it "returns a not found error when sale belongs to another user" do
        other_user = create(:user)
        other_product = create(:product, user: other_user)
        other_sale = create(:purchase, seller: other_user, link: other_product, is_access_revoked: true)
        @params[:id] = other_sale.external_id
        put :undo_revoke_access, params: @params
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("The sale was not found.")
        expect(other_sale.reload.is_access_revoked).to eq(true)
      end
    end

    describe "when logged in with incorrect scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "view_sales")
        @params.merge!(format: :json, access_token: @token.token)
      end

      it "the response is 403 forbidden for incorrect scope" do
        put :undo_revoke_access, params: @params
        expect(response.code).to eq "403"
        expect(@sale.reload.is_access_revoked).to eq(true)
      end
    end

    it "refuses a broad account-scope token without edit_sales" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "account")

      put :undo_revoke_access, params: @params.merge(format: :json, access_token: token.token)

      expect(response).to have_http_status(:forbidden)
      expect(@sale.reload.is_access_revoked).to eq(true)
    end
  end

  def add_web_csv_api_fields(purchase)
    utm_link = create(:utm_link, seller: purchase.seller, utm_source: "newsletter", utm_medium: "email", utm_campaign: "launch", utm_term: "founders", utm_content: "hero")
    create(:utm_link_driven_sale, utm_link:, purchase:)
    create(:tip, purchase:, value_usd_cents: 350)
    category = create(:variant_category, link: purchase.link, title: "Format")
    variant = create(:variant, variant_category: category, name: "Premium", price_difference_cents: 250)
    purchase.variant_attributes << variant
    create(:product_review, purchase:, rating: 5, message: "Worth it")
    subscription = create(:subscription, user: purchase.seller, link: purchase.link)
    subscription.update!(user_requested_cancellation_at: Time.zone.parse("2026-01-02 03:04:05"), cancelled_at: Date.new(2026, 1, 10))
    preorder = create(:preorder, seller: purchase.seller, preorder_link: create(:preorder_link, link: purchase.link), created_at: Time.zone.parse("2025-12-01 08:00:00"))
    cart = create(:cart, order: create(:order, purchases: [purchase]))
    workflow = create(:abandoned_cart_workflow, seller: purchase.seller)
    create(:sent_abandoned_cart_email, cart:, installment: workflow.installments.sole)

    purchase.update!(
      was_purchase_taxable: true,
      was_tax_excluded_from_price: false,
      tax_cents: 123,
      shipping_cents: 456,
      is_access_revoked: true,
      subscription:,
      preorder:,
      is_original_subscription_purchase: true,
      is_preorder_authorization: false,
      merchant_account: create(:merchant_account_stripe_connect, user: purchase.seller),
      processor_fee_cents: 78,
      processor_fee_cents_currency: "usd",
      stripe_transaction_id: "ch_123"
    )
  end
end
