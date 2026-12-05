# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"

describe Checkout::DiscountsController do
  render_views

  let(:seller) { create(:named_seller) }

  def transform_offer_code_props(offer_code_props)
    offer_code_props.transform_values do |v|
      v.is_a?(ActiveSupport::TimeWithZone) ? v.iso8601 : v
    end
  end

  include_context "with user signed in as admin for seller"

  describe "GET index" do
    it_behaves_like "authorize called for action", :get, :index do
      let(:policy_klass) { Checkout::OfferCodePolicy }
      let(:record) { OfferCode }
    end

    it "returns HTTP success and renders correct inertia props" do
      get :index
      expect(response).to be_successful
      expect(controller.send(:page_title)).to eq("Discounts")

      expect(response.body).to include("data-page=")

      page_data_match = response.body.match(/data-page="([^"]*)"/)
      expect(page_data_match).to be_present, "Expected Inertia.js data-page attribute"

      page_data = JSON.parse(CGI.unescapeHTML(page_data_match[1]))
      expect(page_data["component"]).to eq("Checkout/Discounts/Index")

      props = page_data["props"]
      expect(props).to include("pagination", "offer_codes", "products")

      expect(props["products"]).to be_an(Array)
      expect(props["products"]).to all(have_key("id"))
      expect(props["products"]).to all(have_key("name"))
      expect(props["products"]).to all(have_key("archived"))
    end

    it "shows the flash sale entry point only to sellers with the flag" do
      # Pin the assignment: for_seller! freezes `marketing_holdout` from a hash of the
      # seller's auto-increment id, so ~20% of the ids CI happens to allocate for
      # `named_seller` land in the holdout, where flash_sale_enabled is false whatever the
      # flag says — that is the green-locally/red-in-CI split this example used to have.
      create(:marketing_holdout_assignment, user: seller, marketing_holdout: false)

      get :index
      props = JSON.parse(CGI.unescapeHTML(response.body.match(/data-page="([^"]*)"/)[1]))["props"]
      expect(props["flash_sale_enabled"]).to eq(false)

      Feature.activate_user(:flash_sale, seller)
      get :index
      props = JSON.parse(CGI.unescapeHTML(response.body.match(/data-page="([^"]*)"/)[1]))["props"]
      expect(props["flash_sale_enabled"]).to eq(true)
    end

    it "does not show the flash sale entry point to a holdout seller even with the flag on" do
      create(:marketing_holdout_assignment, user: seller, marketing_holdout: true)
      Feature.activate_user(:flash_sale, seller)

      get :index
      props = JSON.parse(CGI.unescapeHTML(response.body.match(/data-page="([^"]*)"/)[1]))["props"]
      expect(props["flash_sale_enabled"]).to eq(false)
    end
  end

  describe "GET paged" do
    let!(:offer_codes) do
      build_list :offer_code, 3, user: seller do |offer_code, i|
        offer_code.update!(name: "Discount #{i}", code: "code#{i}", valid_at: i.days.ago, updated_at: i.days.ago)
      end
    end

    before do
      stub_const("Checkout::DiscountsController::PER_PAGE", 1)
    end

    it_behaves_like "authorize called for action", :get, :paged do
      let(:policy_klass) { Checkout::OfferCodePolicy }
      let(:record) { OfferCode }
    end

    it "loads every offer code's options and their categories in one query each" do
      stub_const("Checkout::DiscountsController::PER_PAGE", 3)
      product = create(:product, user: seller)
      offer_codes.each do |offer_code|
        option = create(:variant, variant_category: create(:variant_category, link: product))
        offer_code.update!(universal: false, products: [product], variants: [option])
      end

      category_queries = nil
      option_queries = count_queries(matching: /offer_codes_variants/) do
        category_queries = count_queries(matching: /FROM `variant_categories`/) { get :paged, params: { page: 1 } }
      end

      expect([option_queries, category_queries]).to eq([1, 1])
      expect(response.parsed_body["offer_codes"].size).to eq(3)
    end

    it "loads every offer code's ownership options and their categories in one query each" do
      stub_const("Checkout::DiscountsController::PER_PAGE", 3)
      product = create(:product, user: seller)
      offer_codes.each do |offer_code|
        option = create(:variant, variant_category: create(:variant_category, link: product))
        offer_code.update!(existing_customers_only: true, ownership_variants: [option])
      end

      category_queries = nil
      option_queries = count_queries(matching: /offer_codes_ownership_variants/) do
        category_queries = count_queries(matching: /FROM `variant_categories`/) { get :paged, params: { page: 1 } }
      end

      expect([option_queries, category_queries]).to eq([1, 1])
      expect(response.parsed_body["offer_codes"].map { _1["ownership_option_ids_by_product"] }).to all(match(ObfuscateIds.encrypt(product.id) => [an_instance_of(String)]))
    end

    it "returns HTTP success and renders correct JSON response" do
      get :paged, params: { page: 1 }
      expect(response).to be_successful

      expect(response.parsed_body["pagination"]["pages"]).to eq(3)
      expect(response.parsed_body["pagination"]["page"]).to eq(1)
      expect(response.parsed_body["offer_codes"].map(&:deep_symbolize_keys)).to eq(
        [
          transform_offer_code_props(
            Checkout::DiscountsPresenter.new(pundit_user: controller.pundit_user)
              .offer_code_props(offer_codes.first)
          )
        ]
      )
    end

    context "when page exceeds available pages due to a race condition" do
      it "returns the last available page instead of raising Pagy::OverflowError" do
        call_count = 0
        allow_any_instance_of(Checkout::DiscountsController).to receive(:pagy).and_wrap_original do |method, *args, **kwargs|
          call_count += 1
          kwargs[:page] = 999 if call_count == 1
          method.call(*args, **kwargs)
        end

        get :paged, params: { page: 1 }
        expect(response).to be_successful
        expect(response.parsed_body["pagination"]["page"]).to eq(3)
      end
    end

    context "when `sort` is passed" do
      before do
        create(:purchase, link: create(:product, user: seller), offer_code: offer_codes.third)
      end

      it "returns the correct results" do
        get :paged, params: { page: 1, sort: { key: "revenue", direction: "desc" } }
        expect(response.parsed_body["offer_codes"].map(&:deep_symbolize_keys)).to eq(
          [
            transform_offer_code_props(
              Checkout::DiscountsPresenter.new(pundit_user: controller.pundit_user)
                .offer_code_props(offer_codes.third)
            )
          ]
        )
      end
    end

    context "when `query` is passed" do
      it "returns the correct results" do
        get :paged, params: { page: 1, query: "discount 2" }
        expect(response.parsed_body["offer_codes"].map(&:deep_symbolize_keys)).to eq(
          [
            transform_offer_code_props(
              Checkout::DiscountsPresenter.new(pundit_user: controller.pundit_user)
                .offer_code_props(offer_codes.third)
            )
          ]
        )

        get :paged, params: { page: 1, query: "code2" }
        expect(response.parsed_body["offer_codes"].map(&:deep_symbolize_keys)).to eq(
          [
            transform_offer_code_props(
              Checkout::DiscountsPresenter.new(pundit_user: controller.pundit_user)
                .offer_code_props(offer_codes.third)
            )
          ]
        )
      end
    end
  end

  describe "GET statistics" do
    let(:offer_code) { create(:offer_code, user: seller) }
    let(:products) { create_list(:product, 2, user: seller) }
    let!(:purchase1) { create(:purchase, link: products.first, offer_code:) }
    let!(:purchase2) { create(:purchase, link: products.second, offer_code:) }

    it_behaves_like "authorize called for action", :get, :statistics do
      let(:policy_klass) { Checkout::OfferCodePolicy }
      let(:request_params) { { id: offer_code.external_id } }
      let(:record) { offer_code }
    end

    it "raises RecordNotFound for another seller's offer code" do
      other_code = create(:offer_code)

      expect do
        get :statistics, params: { id: other_code.external_id }, as: :json
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "returns the offer code's statistics" do
      get :statistics, params: { id: offer_code.external_id }, as: :json

      expect(response.parsed_body).to eq(
        {
          "uses" => {
            "total" => 2,
            "products" => {
              products.first.external_id => 1,
              products.second.external_id => 1,
            }
          },
          "revenue_cents" => 200
        }
      )
    end

    it "does not reinterpret purchases made before order-level pricing was enabled" do
      offer_code.update!(amount_percentage: nil, amount_cents: 100, once_per_cart: true)
      purchase1.update!(quantity: 5)

      get :statistics, params: { id: offer_code.external_id }, as: :json

      expect(response.parsed_body.dig("uses", "total")).to eq(6)
    end

    it "counts a split cart allocation once under its first successful product" do
      allocation_id = SecureRandom.uuid
      [purchase1, purchase2].each do |purchase|
        purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 50,
          offer_code_is_percent: false,
          once_per_cart: true,
          once_per_cart_allocation_id: allocation_id,
          pre_discount_minimum_price_cents: 100
        )
      end

      get :statistics, params: { id: offer_code.external_id }, as: :json

      expect(response.parsed_body.dig("uses")).to eq(
        "total" => 1,
        "products" => { products.first.external_id => 1 }
      )
    end

    it "counts a commission once while including both payments in revenue" do
      purchase1.destroy!
      purchase2.destroy!
      offer_code.update!(amount_percentage: nil, amount_cents: 100, once_per_cart: true)
      deposit = create(:purchase, link: products.first, offer_code:, price_cents: 4500,
                                  is_commission_deposit_purchase: true)
      completion = create(:purchase, link: products.first, offer_code:, price_cents: 4500,
                                     is_commission_completion_purchase: true)
      [deposit, completion].each do |purchase|
        purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 100,
          offer_code_is_percent: false,
          once_per_cart: true,
          pre_discount_minimum_price_cents: 5000
        )
      end

      get :statistics, params: { id: offer_code.external_id }, as: :json

      expect(response.parsed_body).to eq(
        {
          "uses" => { "total" => 1, "products" => { products.first.external_id => 1 } },
          "revenue_cents" => 9000
        }
      )
    end
  end

  describe "POST create" do
    let!(:existing_offer_code) { create(:offer_code, user: seller, products: [], updated_at: 1.day.ago) }

    it_behaves_like "authorize called for action", :post, :create do
      let(:policy_klass) { Checkout::OfferCodePolicy }
      let(:record) { OfferCode }
    end

    it "saves the auto apply toggle and sale label" do
      post :create, params: {
        name: "BF", code: "bf30", amount_percentage: 30, universal: true, selected_product_ids: [],
        auto_apply: true, sale_label: "  Black Friday ",
      }, as: :json

      expect(response.parsed_body["success"]).to eq(true)
      offer_code = seller.offer_codes.find_by(code: "bf30")
      expect(offer_code.auto_apply).to eq(true)
      expect(offer_code.sale_label).to eq("Black Friday")
      expect(response.parsed_body["offer_codes"].first).to include("auto_apply" => true, "sale_label" => "Black Friday")
    end

    it "refuses a second auto-applied code with a clear message" do
      seller.offer_codes.create!(code: "first", amount_percentage: 10, universal: true, products: [], auto_apply: true)

      post :create, params: { name: "BF", code: "bf30", amount_percentage: 30, universal: true, selected_product_ids: [], auto_apply: true }, as: :json

      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["error_message"]).to include("already applied automatically")
    end

    it "saves an auto-applied code with no dates once the previous one has ended" do
      seller.offer_codes.create!(code: "ended", amount_percentage: 10, universal: true, products: [], auto_apply: true,
                                 valid_at: 2.weeks.ago, expires_at: 1.week.ago)

      post :create, params: { name: "BF", code: "bf30", amount_percentage: 30, universal: true, selected_product_ids: [], auto_apply: true }, as: :json

      expect(response.parsed_body["success"]).to eq(true)
      expect(seller.offer_codes.find_by(code: "bf30").auto_apply).to eq(true)
    end

    it "returns HTTP success and creates an offer code" do
      valid_at = ActiveSupport::TimeZone[seller.timezone].parse("January 1 #{Time.current.year - 1}")
      expires_at = ActiveSupport::TimeZone[seller.timezone].parse("January 1 #{Time.current.year + 1}")

      expect do
        post :create, params: {
          name: "Black Friday",
          code: "bfy2k",
          max_purchase_count: 2,
          amount_percentage: 10,
          currency_type: nil,
          universal: true,
          selected_product_ids: [],
          valid_at: valid_at.iso8601,
          expires_at: expires_at.iso8601,
          minimum_quantity: 2,
          duration_in_billing_cycles: 1,
          minimum_amount_cents: 1000,
        }, as: :json
      end.to change { seller.offer_codes.count }.by(1)

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      presenter = Checkout::DiscountsPresenter.new(pundit_user: controller.pundit_user)
      offer_code = seller.offer_codes.last
      expect(response.parsed_body["pagination"]["page"]).to eq(1)
      expect(response.parsed_body["offer_codes"].map(&:deep_symbolize_keys))
        .to eq([offer_code, existing_offer_code].map { transform_offer_code_props(presenter.offer_code_props(_1)) })

      expect(offer_code.name).to eq("Black Friday")
      expect(offer_code.code).to eq("bfy2k")
      expect(offer_code.max_purchase_count).to eq(2)
      expect(offer_code.amount_percentage).to eq(10)
      expect(offer_code.amount_cents).to eq(nil)
      expect(offer_code.currency_type).to eq(nil)
      expect(offer_code.universal).to eq(true)
      expect(offer_code.products).to eq([])
      expect(offer_code.valid_at).to eq(valid_at)
      expect(offer_code.expires_at).to eq(expires_at)
      expect(offer_code.minimum_quantity).to eq(2)
      expect(offer_code.duration_in_billing_cycles).to eq(1)
      expect(offer_code.minimum_amount_cents).to eq(1000)
    end

    it "creates an order-level fixed discount" do
      post :create, params: {
        name: "Cart discount",
        code: "cart",
        amount_cents: 100,
        currency_type: "usd",
        universal: true,
        once_per_cart: true,
      }, as: :json

      expect(response).to be_successful
      expect(seller.offer_codes.last.once_per_cart?).to be(true)
    end

    it "does not enable order-level pricing for a percentage discount" do
      post :create, params: {
        name: "Percent discount",
        code: "percent",
        amount_percentage: 10,
        universal: true,
        once_per_cart: true,
      }, as: :json

      expect(response).to be_successful
      expect(seller.offer_codes.last.once_per_cart?).to be(false)
    end

    context "when the offer code is universal with excluded products" do
      before do
        @product1 = create(:product, user: seller)
        @product2 = create(:product, user: seller)
      end

      it "returns HTTP success and creates an offer code with the excluded products" do
        expect do
          post :create, params: {
            name: "Black Friday",
            code: "bfy2k",
            amount_percentage: 100,
            currency_type: nil,
            universal: true,
            selected_product_ids: [],
            excluded_product_ids: [@product2.external_id],
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to eq(true)

        offer_code = seller.offer_codes.last
        expect(offer_code.universal).to eq(true)
        expect(offer_code.products).to eq([])
        expect(offer_code.excluded_products).to eq([@product2])
      end

      it "ignores excluded products when the offer code is not universal" do
        expect do
          post :create, params: {
            name: "Black Friday",
            code: "bfy2k",
            amount_percentage: 100,
            currency_type: nil,
            universal: false,
            selected_product_ids: [@product1.external_id],
            excluded_product_ids: [@product2.external_id],
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        offer_code = seller.offer_codes.last
        expect(offer_code.universal).to eq(false)
        expect(offer_code.products).to eq([@product1])
        expect(offer_code.excluded_products).to eq([])
      end
    end

    context "when the offer code is limited to specific options" do
      it "saves a version and a sku, and drops an option from a product the code does not cover" do
        product = create(:product, user: seller)
        other = create(:product, user: seller)
        tier = create(:variant, variant_category: create(:variant_category, link: product))
        sku = create(:sku, link: product)
        foreign = create(:variant, variant_category: create(:variant_category, link: other))
        expect(tier.link_id).to be_nil

        expect do
          post :create, params: {
            name: "Tier only",
            code: "tieronly",
            amount_percentage: 100,
            currency_type: nil,
            universal: false,
            selected_product_ids: [product.external_id],
            selected_option_ids: [tier.external_id, sku.external_id, foreign.external_id],
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        expect(response.parsed_body["success"]).to eq(true), response.body
        expect(seller.offer_codes.find_by!(code: "tieronly").variants).to contain_exactly(tier, sku)
      end

      it "preserves the scope if an option is deleted before saving" do
        product = create(:product, user: seller)
        tier = create(:variant, variant_category: create(:variant_category, link: product))
        removed = create(:variant, variant_category: tier.variant_category, name: "Early bird")
        removed.mark_deleted!

        post :create, params: {
          name: "Live only",
          code: "liveonly",
          amount_percentage: 100,
          currency_type: nil,
          universal: false,
          selected_product_ids: [product.external_id],
          selected_option_ids: [tier.external_id, removed.external_id],
        }, as: :json

        expect(response.parsed_body["success"]).to eq(true), response.body
        expect(seller.offer_codes.find_by!(code: "liveonly").variants).to contain_exactly(tier, removed)
      end
    end

    context "when the offer code has several products" do
      before do
        @product1 = create(:product, user: seller)
        @product2 = create(:product, user: seller)
      end

      it "returns HTTP success and creates an offer code" do
        expect do
          post :create, params: {
            name: "Black Friday",
            code: "bfy2k",
            max_purchase_count: 2,
            amount_percentage: 1,
            currency_type: nil,
            universal: false,
            selected_product_ids: [@product1.external_id, @product2.external_id],
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to eq(true)

        offer_code = seller.offer_codes.last
        expect(offer_code.name).to eq("Black Friday")
        expect(offer_code.code).to eq("bfy2k")
        expect(offer_code.max_purchase_count).to eq(2)
        expect(offer_code.amount_percentage).to eq(1)
        expect(offer_code.amount_cents).to eq(nil)
        expect(offer_code.currency_type).to eq(nil)
        expect(offer_code.universal).to eq(false)
        expect(offer_code.minimum_amount_cents).to eq(nil)
        expect(offer_code.products).to eq([@product1, @product2])
      end

      context "when the offer code has an invalid price" do
        it "returns HTTP success and an error message" do
          expect do
            post :create, params: {
              name: "Black Friday",
              code: "bfy2k",
              max_purchase_count: 2,
              amount_percentage: 10,
              currency_type: "usd",
              universal: false,
              selected_product_ids: [@product1.external_id, @product2.external_id],
            }, as: :json
          end.to change { seller.offer_codes.count  }.by(0)

          expect(response.parsed_body["success"]).to eq(false)
          expect(response.parsed_body["error_message"]).to eq("The price after discount for all of your products must be either $0 or at least $0.99.")
        end
      end
    end

    context "when an integer parameter exceeds the 4-byte limit" do
      it "returns an error instead of raising" do
        expect do
          post :create, params: {
            name: "Black Friday",
            code: "bfy2k",
            max_purchase_count: 2,
            amount_cents: 20_000_000_000,
            currency_type: "usd",
            universal: true,
            selected_product_ids: [],
          }, as: :json
        end.not_to change { seller.offer_codes.count }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["error_message"]).to eq("The value entered is too large. Please enter a smaller number.")
      end
    end

    context "when the offer code's code is taken" do
      before do
        create(:offer_code, code: "code", user: seller)
      end

      it "returns HTTP success and an error message" do
        expect do
          post :create, params: {
            name: "Black Friday",
            code: "code",
            max_purchase_count: 2,
            amount_percentage: 1,
            currency_type: "usd",
            universal: true,
          }, as: :json
        end.to change { seller.offer_codes.count }.by(0)

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["error_message"]).to eq("Discount code must be unique.")
      end
    end

    context "when limited to existing customers" do
      let(:owned_product) { create(:product, user: seller) }
      let(:subject_product) { create(:product, user: seller, price_cents: 2_00) }

      it "creates an offer code with ownership products and tiers" do
        expect do
          post :create, params: {
            name: "Renewal discount",
            code: "renew",
            amount_percentage: 0,
            currency_type: nil,
            universal: false,
            selected_product_ids: [subject_product.external_id],
            existing_customers_only: true,
            ownership_product_ids: [owned_product.external_id],
            ownership_duration_tiers: [
              { months: 0, amount_percentage: 0 },
              { months: 12, amount_percentage: 50 },
            ],
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        expect(response.parsed_body["success"]).to eq(true)
        offer_code = seller.offer_codes.last
        expect(offer_code.existing_customers_only?).to eq(true)
        expect(offer_code.ownership_products).to eq([owned_product])
        expect(offer_code.normalized_ownership_duration_tiers).to eq([
                                                                       { "months" => 0, "amount_percentage" => 0 },
                                                                       { "months" => 12, "amount_percentage" => 50 },
                                                                     ])
      end

      it "limits the ownership requirement to one option" do
        owned_product = create(:product, user: seller)
        owned_option = create(:variant, variant_category: create(:variant_category, link: owned_product))

        expect do
          post :create, params: {
            name: "Option renewal",
            code: "optionrenew",
            amount_percentage: 50,
            currency_type: nil,
            universal: false,
            selected_product_ids: [subject_product.external_id],
            existing_customers_only: true,
            ownership_product_ids: [],
            ownership_option_ids: [owned_option.external_id],
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        expect(response.parsed_body["success"]).to eq(true), response.body
        offer_code = seller.offer_codes.find_by!(code: "optionrenew")
        expect(offer_code.ownership_products).to be_empty
        expect(offer_code.ownership_variants).to contain_exactly(owned_option)
      end

      it "drops an option that belongs to another seller" do
        owned_product = create(:product, user: seller)
        owned_option = create(:variant, variant_category: create(:variant_category, link: owned_product))
        foreign_option = create(:variant, variant_category: create(:variant_category, link: create(:product)))

        post :create, params: {
          name: "Option renewal",
          code: "optionrenew",
          amount_percentage: 50,
          currency_type: nil,
          universal: false,
          selected_product_ids: [subject_product.external_id],
          existing_customers_only: true,
          ownership_product_ids: [],
          ownership_option_ids: [owned_option.external_id, foreign_option.external_id],
        }, as: :json

        expect(response.parsed_body["success"]).to eq(true), response.body
        expect(seller.offer_codes.find_by!(code: "optionrenew").ownership_variants).to contain_exactly(owned_option)
      end

      it "creates a tiered offer code without an existing-customers flag" do
        expect do
          post :create, params: {
            name: "Tenure tiered",
            code: "tenure",
            amount_percentage: 0,
            currency_type: nil,
            universal: false,
            selected_product_ids: [subject_product.external_id],
            existing_customers_only: false,
            ownership_product_ids: [],
            ownership_duration_tiers: [
              { months: 0, amount_percentage: 0 },
              { months: 12, amount_percentage: 50 },
            ],
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        expect(response.parsed_body["success"]).to eq(true)
        offer_code = seller.offer_codes.last
        expect(offer_code.existing_customers_only?).to eq(false)
        expect(offer_code.ownership_products).to be_empty
        expect(offer_code.normalized_ownership_duration_tiers).to eq([
                                                                       { "months" => 0, "amount_percentage" => 0 },
                                                                       { "months" => 12, "amount_percentage" => 50 },
                                                                     ])
      end
    end
    context "when limited to new customers" do
      let(:subject_product) { create(:product, user: seller, price_cents: 2_00) }

      it "creates a new-customers-only offer code" do
        expect do
          post :create, params: {
            name: "Welcome offer",
            code: "welcome",
            amount_percentage: 25,
            currency_type: nil,
            universal: false,
            selected_product_ids: [subject_product.external_id],
            new_customers_only: true,
          }, as: :json
        end.to change { seller.offer_codes.count }.by(1)

        expect(response.parsed_body["success"]).to eq(true)
        offer_code = seller.offer_codes.last
        expect(offer_code.new_customers_only?).to eq(true)
        expect(offer_code.existing_customers_only?).to eq(false)
      end

      it "returns the validation error when the code is limited to both new and existing customers" do
        expect do
          post :create, params: {
            name: "Contradictory",
            code: "contradictory",
            amount_percentage: 25,
            currency_type: nil,
            universal: false,
            selected_product_ids: [subject_product.external_id],
            existing_customers_only: true,
            new_customers_only: true,
            ownership_product_ids: [subject_product.external_id],
          }, as: :json
        end.not_to change { seller.offer_codes.count }

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["error_message"]).to eq("A discount code can't be limited to new customers and existing customers at the same time.")
      end
    end
  end

  describe "PUT update" do
    let!(:existing_offer_code) { create(:offer_code, user: seller, products: [], updated_at: 1.day.ago) }
    let(:offer_code) { create(:offer_code, name: "Discount 1", code: "code1", user: seller, max_purchase_count: 12, amount_percentage: 10, valid_at: ActiveSupport::TimeZone[seller.timezone].parse("January 1 #{Time.current.year - 1}"), minimum_quantity: 1, duration_in_billing_cycles: 1) }

    it_behaves_like "authorize called for action", :put, :update do
      let(:policy_klass) { Checkout::OfferCodePolicy }
      let(:record) { offer_code }
      let(:request_params) { { id: offer_code.external_id } }
    end

    it "turns auto apply and the label on and off" do
      universal = create(:offer_code, user: seller, products: [], universal: true, code: "uni", amount_percentage: 10, currency_type: nil)

      put :update, params: { id: universal.external_id, universal: true, selected_product_ids: [], auto_apply: true, sale_label: "Easter" }, as: :json
      expect(response.parsed_body["success"]).to eq(true)
      expect(universal.reload).to have_attributes(auto_apply: true, sale_label: "Easter")

      put :update, params: { id: universal.external_id, universal: true, selected_product_ids: [], auto_apply: false, sale_label: nil }, as: :json
      expect(universal.reload).to have_attributes(auto_apply: false, sale_label: nil)
    end

    it "returns HTTP success and updates the offer code" do
      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 2",
        max_purchase_count: 2,
        amount_cents: 100,
        currency_type: "usd",
        universal: true,
        selected_product_ids: [],
        valid_at: nil,
        minimum_quantity: nil,
        duration_in_billing_cycles: nil,
        minimum_amount_cents: nil,
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      presenter = Checkout::DiscountsPresenter.new(pundit_user: controller.pundit_user)
      offer_code.reload
      expect(response.parsed_body["pagination"]["page"]).to eq(1)
      expect(response.parsed_body["offer_codes"].map(&:deep_symbolize_keys)).to eq([offer_code, existing_offer_code].map { presenter.offer_code_props(_1) })

      expect(offer_code.name).to eq("Discount 2")
      expect(offer_code.code).to eq("code1")
      expect(offer_code.max_purchase_count).to eq(2)
      expect(offer_code.amount_percentage).to eq(nil)
      expect(offer_code.amount_cents).to eq(100)
      expect(offer_code.currency_type).to eq("usd")
      expect(offer_code.universal).to eq(true)
      expect(offer_code.products).to eq([])
      expect(offer_code.valid_at).to eq(nil)
      expect(offer_code.expires_at).to eq(nil)
      expect(offer_code.minimum_quantity).to eq(nil)
      expect(offer_code.duration_in_billing_cycles).to eq(nil)
      expect(offer_code.minimum_amount_cents).to eq(nil)
    end

    it "updates the excluded products of a universal offer code" do
      excluded_product = create(:product, user: seller)
      offer_code.update!(universal: true, products: [])

      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 1",
        amount_cents: 100,
        currency_type: "usd",
        universal: true,
        selected_product_ids: [],
        excluded_product_ids: [excluded_product.external_id],
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      offer_code.reload
      expect(offer_code.universal).to eq(true)
      expect(offer_code.excluded_products).to eq([excluded_product])

      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 1",
        amount_cents: 100,
        currency_type: "usd",
        universal: true,
        selected_product_ids: [],
        excluded_product_ids: [],
      }, as: :json

      offer_code.reload
      expect(offer_code.excluded_products).to eq([])
    end

    it "preserves the excluded products when a partial update omits them" do
      excluded_product = create(:product, user: seller)
      offer_code.update!(universal: true, products: [], excluded_products: [excluded_product])

      put :update, params: {
        id: offer_code.external_id,
        name: "Renamed discount",
        amount_cents: 100,
        currency_type: "usd",
        selected_product_ids: [],
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      offer_code.reload
      expect(offer_code.name).to eq("Renamed discount")
      expect(offer_code.universal).to eq(true)
      expect(offer_code.excluded_products).to eq([excluded_product])
    end

    it "preserves the selected products when a partial update omits them" do
      subject_product = create(:product, user: seller)
      offer_code.update!(universal: false, products: [subject_product])

      put :update, params: {
        id: offer_code.external_id,
        name: "Renamed discount",
        amount_cents: 100,
        currency_type: "usd",
        universal: false,
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      offer_code.reload
      expect(offer_code.name).to eq("Renamed discount")
      expect(offer_code.universal).to eq(false)
      expect(offer_code.products).to eq([subject_product])
    end

    it "drops option restrictions for products removed by a partial update" do
      subject_product = create(:product, user: seller)
      option = create(:variant, variant_category: create(:variant_category, link: subject_product))
      offer_code.update!(universal: false, products: [subject_product], variants: [option])
      replacement = create(:product, user: seller)

      put :update, params: { id: offer_code.external_id, selected_product_ids: [replacement.external_id] }, as: :json

      expect(response.parsed_body["success"]).to eq(true)
      expect(offer_code.reload.products).to eq([replacement])
      expect(offer_code.variants).to be_empty
    end

    it "preserves a deleted option when editing the discount name" do
      subject_product = create(:product, user: seller)
      option = create(:variant, variant_category: create(:variant_category, link: subject_product))
      offer_code.update!(universal: false, products: [subject_product], variants: [option])
      option.mark_deleted!

      put :update, params: { id: offer_code.external_id, name: "Renamed", selected_option_ids: [option.external_id] }, as: :json

      expect(response.parsed_body["success"]).to eq(true)
      expect(offer_code.reload.variants).to eq([option])
    end

    it "preserves a percentage offer code's amount on a partial update that omits both amount keys" do
      percent_code = create(:percentage_offer_code, user: seller, code: "CODE1")

      put :update, params: {
        id: percent_code.external_id,
        name: "Renamed discount",
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      percent_code.reload
      expect(percent_code.name).to eq("Renamed discount")
      expect(percent_code.amount_percentage).to eq(50)
      expect(percent_code.amount_cents).to eq(nil)
    end

    it "returns an error and keeps the product list when removing a product whose default discount is the offer code" do
      subject_product = create(:product, user: seller, price_cents: 2000)
      offer_code.update!(universal: false, products: [subject_product])
      subject_product.update!(default_offer_code_id: offer_code.id)

      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 1",
        amount_cents: 100,
        currency_type: "usd",
        universal: false,
        selected_product_ids: [],
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["error_message"]).to eq("This discount code is the default discount for “#{subject_product.name}”. Please remove it from that product before removing it from the discount.")

      expect(offer_code.reload.products).to eq([subject_product])
      expect(subject_product.reload.default_offer_code_id).to eq(offer_code.id)
    end

    it "preserves the ownership products when a partial update omits them" do
      owned_product = create(:product, user: seller)
      subject_product = create(:product, user: seller, price_cents: 2_00)
      offer_code.update!(
        products: [subject_product],
        ownership_products: [owned_product],
        existing_customers_only: true,
        amount_cents: nil,
        amount_percentage: 25,
        duration_in_billing_cycles: nil,
      )

      put :update, params: {
        id: offer_code.external_id,
        name: "Renamed discount",
        amount_percentage: 25,
        existing_customers_only: true,
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      offer_code.reload
      expect(offer_code.name).to eq("Renamed discount")
      expect(offer_code.existing_customers_only?).to eq(true)
      expect(offer_code.ownership_products).to eq([owned_product])
    end

    it "preserves the ownership options when a partial update omits them" do
      owned_product = create(:product, user: seller)
      owned_option = create(:variant, variant_category: create(:variant_category, link: owned_product))
      subject_product = create(:product, user: seller, price_cents: 2_00)
      offer_code.update!(
        products: [subject_product],
        ownership_products: [],
        ownership_variants: [owned_option],
        existing_customers_only: true,
        amount_cents: nil,
        amount_percentage: 25,
        duration_in_billing_cycles: nil,
      )

      put :update, params: {
        id: offer_code.external_id,
        name: "Renamed discount",
        amount_percentage: 25,
        existing_customers_only: true,
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true), response.body

      expect(offer_code.reload.ownership_variants).to contain_exactly(owned_option)
    end

    it "replaces the ownership options when the form submits an empty list" do
      owned_product = create(:product, user: seller)
      owned_option = create(:variant, variant_category: create(:variant_category, link: owned_product))
      subject_product = create(:product, user: seller, price_cents: 2_00)
      offer_code.update!(
        products: [subject_product],
        ownership_products: [owned_product],
        ownership_variants: [owned_option],
        existing_customers_only: true,
        amount_cents: nil,
        amount_percentage: 25,
        duration_in_billing_cycles: nil,
      )

      put :update, params: {
        id: offer_code.external_id,
        name: "Renamed discount",
        amount_percentage: 25,
        existing_customers_only: true,
        ownership_product_ids: [owned_product.external_id],
        ownership_option_ids: [],
      }, as: :json

      expect(response.parsed_body["success"]).to eq(true), response.body

      offer_code.reload
      expect(offer_code.ownership_products).to eq([owned_product])
      expect(offer_code.ownership_variants).to be_empty
    end

    it "keeps exclusions for deleted products when their ids are resubmitted" do
      excluded_product = create(:product, user: seller)
      offer_code.update!(universal: true, products: [], excluded_products: [excluded_product])
      excluded_product.mark_deleted!

      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 1",
        amount_cents: 100,
        currency_type: "usd",
        universal: true,
        selected_product_ids: [],
        excluded_product_ids: [excluded_product.external_id],
      }, as: :json

      expect(response).to be_successful
      expect(offer_code.reload.excluded_products).to eq([excluded_product])
    end

    it "clears the excluded products when the offer code is no longer universal" do
      excluded_product = create(:product, user: seller)
      subject_product = create(:product, user: seller)
      offer_code.update!(universal: true, products: [], excluded_products: [excluded_product])

      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 1",
        amount_cents: 100,
        currency_type: "usd",
        universal: false,
        selected_product_ids: [subject_product.external_id],
        excluded_product_ids: [excluded_product.external_id],
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      offer_code.reload
      expect(offer_code.universal).to eq(false)
      expect(offer_code.products).to eq([subject_product])
      expect(offer_code.excluded_products).to eq([])
    end

    it "clears ownership duration tiers when tiering is disabled" do
      owned_product = create(:product, user: seller)
      subject_product = create(:product, user: seller, price_cents: 2_00)
      offer_code.update!(
        products: [subject_product],
        ownership_products: [owned_product],
        existing_customers_only: true,
        amount_cents: nil,
        amount_percentage: 0,
        duration_in_billing_cycles: nil,
        ownership_duration_tiers: [
          { "months" => 0, "amount_percentage" => 0 },
          { "months" => 12, "amount_percentage" => 50 },
        ]
      )

      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 2",
        max_purchase_count: 2,
        amount_percentage: 25,
        currency_type: nil,
        universal: false,
        selected_product_ids: [subject_product.external_id],
        existing_customers_only: false,
        ownership_product_ids: [],
        ownership_duration_tiers: nil,
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      offer_code.reload
      expect(offer_code.existing_customers_only?).to eq(false)
      expect(offer_code.ownership_products).to eq([])
      expect(offer_code.ownership_duration_tiers).to eq(nil)
      expect(offer_code.amount_percentage).to eq(25)
    end

    it "switches an existing-customer code to new customers only" do
      owned_product = create(:product, user: seller)
      subject_product = create(:product, user: seller, price_cents: 2_00)
      offer_code.update!(products: [subject_product], ownership_products: [owned_product], existing_customers_only: true, duration_in_billing_cycles: nil)

      put :update, params: {
        id: offer_code.external_id,
        name: "Discount 1",
        amount_percentage: 10,
        currency_type: nil,
        universal: false,
        selected_product_ids: [subject_product.external_id],
        existing_customers_only: false,
        new_customers_only: true,
        ownership_product_ids: [],
      }, as: :json

      expect(response.parsed_body["success"]).to eq(true)
      offer_code.reload
      expect(offer_code.new_customers_only?).to eq(true)
      expect(offer_code.existing_customers_only?).to eq(false)
      expect(offer_code.ownership_products).to eq([])
    end

    context "when the offer code has several products" do
      before do
        @product1 = create(:product, user: seller, price_cents: 1000)
        @product2 = create(:product, user: seller, price_cents: 500)
        @product3 = create(:product, user: seller, price_cents: 2000)
        @offer_code = create(:offer_code, name: "Discount 1", code: "code1", products: [@product1, @product2], user: seller, max_purchase_count: 12, minimum_amount_cents: 1000)
      end

      it "returns HTTP success and updates the offer code" do
        valid_at = ActiveSupport::TimeZone[seller.timezone].parse("January 1 #{Time.current.year - 1}")

        put :update, params: {
          id: @offer_code.external_id,
          name: "Discount 2",
          max_purchase_count: 10,
          amount_percentage: 1,
          universal: false,
          selected_product_ids: [@product1.external_id, @product3.external_id],
          valid_at: valid_at.iso8601,
          minimum_quantity: 5,
          minimum_amount_cents: 500,
        }, as: :json

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to eq(true)

        offer_code = seller.offer_codes.last
        expect(offer_code.name).to eq("Discount 2")
        expect(offer_code.code).to eq("code1")
        expect(offer_code.max_purchase_count).to eq(10)
        expect(offer_code.amount_percentage).to eq(1)
        expect(offer_code.amount_cents).to eq(nil)
        expect(offer_code.currency_type).to eq(nil)
        expect(offer_code.universal).to eq(false)
        expect(offer_code.products).to eq([@product1, @product3])
        expect(offer_code.valid_at).to eq(valid_at)
        expect(offer_code.minimum_quantity).to eq(5)
        expect(offer_code.minimum_amount_cents).to eq(500)
      end

      context "when the offer code has an invalid price" do
        it "returns HTTP success and an error message" do
          put :update, params: {
            id: @offer_code.external_id,
            name: "Discount 2",
            max_purchase_count: 10,
            amount_cents: 450,
            universal: false,
            selected_product_ids: [@product1.external_id, @product2.external_id],
          }, as: :json

          expect(response.parsed_body["success"]).to eq(false)
          expect(response.parsed_body["error_message"]).to eq("The price after discount for all of your products must be either $0 or at least $0.99.")

          offer_code = seller.offer_codes.last
          expect(offer_code.name).to eq("Discount 1")
          expect(offer_code.code).to eq("code1")
          expect(offer_code.max_purchase_count).to eq(12)
          expect(offer_code.amount_percentage).to eq(nil)
          expect(offer_code.amount_cents).to eq(100)
          expect(offer_code.currency_type).to eq("usd")
          expect(offer_code.universal).to eq(false)
          expect(offer_code.products).to eq([@product1, @product2])
        end
      end
    end

    context "when the offer code doesn't exist" do
      it "returns a 404 error" do
        expect { put :update, params: { id: "" } }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  describe "DELETE destroy" do
    let (:offer_code) { create(:offer_code, user: seller) }

    it_behaves_like "authorize called for action", :delete, :destroy do
      let(:policy_klass) { Checkout::OfferCodePolicy }
      let(:record) { offer_code }
      let(:request_params) { { id: offer_code.external_id } }
    end

    it "returns HTTP success and marks the offer code as deleted" do
      delete :destroy, params: { id: offer_code.external_id }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      expect(offer_code.reload.deleted_at).to_not be_nil
    end

    context "when the offer code is invalid" do
      before do
        offer_code.code = "$"
        offer_code.save(validate: false)
      end

      it "returns HTTP unprocessable entity and prevents deletion" do
        delete :destroy, params: { id: offer_code.external_id }, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["success"]).to eq(false)

        expect(offer_code.reload.deleted_at).to be_nil
      end
    end

    context "when the offer code is set as a default on a product" do
      let(:product) { create(:product, user: seller) }

      before do
        offer_code.products << product
        product.update!(default_offer_code_id: offer_code.id)
      end

      it "returns HTTP unprocessable entity and prevents deletion" do
        delete :destroy, params: { id: offer_code.external_id }, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["error_message"]).to eq("This discount code is currently set as the default discount for one or more active or archived products. Please remove it from all products before deleting.")

        expect(offer_code.reload.deleted_at).to be_nil
      end
    end

    context "when the offer code has lapsed and is set as a default on a product" do
      let(:offer_code) { create(:offer_code, user: seller, valid_at: 2.days.ago, expires_at: 1.day.ago) }
      let(:product) { create(:product, user: seller) }

      before do
        offer_code.products << product
        product.update_column(:default_offer_code_id, offer_code.id)
      end

      it "deletes it and detaches it from that product" do
        delete :destroy, params: { id: offer_code.external_id }, as: :json

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to eq(true)

        expect(offer_code.reload.deleted_at).to_not be_nil
        expect(product.reload.default_offer_code_id).to be_nil
      end
    end

    context "when the offer code doesn't exist" do
      it "returns a 404 error" do
        expect { delete :destroy, params: { id: "" } }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end
end
