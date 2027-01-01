# frozen_string_literal: true

require "spec_helper"
require "net/http"
require "shared_examples/authorized_oauth_v1_api_method"

describe Api::V2::OfferCodesController do
  before do
    @user = create(:user)
    @app = create(:oauth_application, owner: create(:user))
  end

  describe "GET 'index'" do
    before do
      @product = create(:product, user: @user, description: "des")
      @action = :index
      @params = { link_id: @product.external_id }
    end

    it_behaves_like "authorized oauth v1 api method"

    describe "when logged in with public scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "view_public")
        @params.merge!(access_token: @token.token)
      end

      it "shows the 0 custom offers" do
        get @action, params: @params
        expect(response.parsed_body["offer_codes"]).to eq([])
      end

      it "returns a single offer code" do
        offer_code = create(:offer_code, products: [@product])
        get @action, params: @params

        result = response.parsed_body.deep_symbolize_keys

        expect(result).to eq(success: true, offer_codes: [offer_code].as_json(api_scopes: ["view_public"]))
      end

      it "counts a page of codes' usage in a fixed number of queries" do
        codes = Array.new(5) do |index|
          code = create(:offer_code, user: @user, products: [@product], code: "bulk#{index}")
          create(:purchase, link: @product, seller: @user, offer_code: code, quantity: 2)
          code
        end
        # A legacy once-per-cart redemption and a completed allocation are counted by their own
        # aggregates, so the batched read has to agree with the per-code one on all three modes.
        per_cart = create(:offer_code, user: @user, products: [@product], code: "percart")
        create(:purchase, link: @product, seller: @user, offer_code: per_cart).create_purchase_offer_code_discount!(
          offer_code: per_cart, offer_code_amount: 100, offer_code_is_percent: false, once_per_cart: true,
          pre_discount_minimum_price_cents: @product.price_cents
        )
        allocation = create(:offer_code, user: @user, products: [@product], code: "allocation")
        create(:purchase, link: @product, seller: @user, offer_code: allocation).create_purchase_offer_code_discount!(
          offer_code: allocation, offer_code_amount: 100, offer_code_is_percent: false, once_per_cart: true,
          once_per_cart_allocation_id: SecureRandom.uuid, pre_discount_minimum_price_cents: @product.price_cents
        )

        query_counts = Hash.new(0)
        callback = lambda do |_name, _start, _finish, _id, payload|
          table = payload[:sql].to_s[/FROM [`](\w+)[`]/, 1]
          query_counts[table] += 1 if table
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get @action, params: @params
        end

        expect(response).to be_successful
        (codes + [per_cart, allocation]).each do |code|
          expect(response.parsed_body["offer_codes"].find { _1["name"] == code.code }["times_used"]).to eq(code.times_used)
        end
        # One grouped aggregate per usage mode for the whole page, not three reads per code.
        expect(query_counts.fetch("purchases", 0)).to eq(3)
      end

      it "pages the product's own and universal codes newest first" do
        other_product = create(:product, user: @user)
        own = Array.new(4) { |index| create(:offer_code, user: @user, products: [@product], code: "own#{index}", created_at: (20 - index).minutes.ago) }
        universal = Array.new(8) { |index| create(:universal_offer_code, user: @user, code: "uni#{index}", created_at: (10 - index).minutes.ago) }
        create(:offer_code, user: @user, products: [other_product], code: "other")
        create(:universal_offer_code, user: @user, code: "excluded", excluded_products: [@product])
        create(:universal_offer_code, user: @user, code: "euro", currency_type: "eur")
        create(:offer_code, user: @user, products: [@product], code: "deleted", deleted_at: Time.current)
        expected = (own + universal).sort_by(&:created_at).reverse.map(&:code)

        get @action, params: @params

        first_page = response.parsed_body
        expect(first_page["offer_codes"].map { _1["name"] }).to eq(expected.first(10))
        expect(first_page["next_page_key"]).to be_present
        expect(first_page["next_page_url"]).to include("page_key=")

        get @action, params: @params.merge(page_key: first_page["next_page_key"])

        second_page = response.parsed_body
        expect(second_page["offer_codes"].map { _1["name"] }).to eq(expected.last(2))
        expect(second_page).not_to have_key("next_page_key")
      end

      it "counts usage only for the codes on the page" do
        Array.new(12) { |index| create(:universal_offer_code, user: @user, code: "many#{index}") }
        expect(OfferCode).to receive(:times_used_by_id).with(satisfy { _1.size == 10 }).and_call_original

        get @action, params: @params

        expect(response.parsed_body["offer_codes"].size).to eq(10)
      end

      it "returns no cursor when the codes fit on one page" do
        create(:offer_code, user: @user, products: [@product], code: "only")

        get @action, params: @params

        expect(response.parsed_body["offer_codes"].map { _1["name"] }).to eq(["only"])
        expect(response.parsed_body).not_to have_key("next_page_key")
      end

      it "rejects an invalid page_key" do
        get @action, params: @params.merge(page_key: "not-a-key")

        expect(response).to have_http_status(:bad_request)
      end
    end

    it "counts a page of the seller's own codes' usage in a fixed number of queries" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "view_sales")
      Array.new(Api::V2::OfferCodesController::RESULTS_PER_PAGE + 2) do |index|
        code = create(:offer_code, user: @user, products: [@product], code: "mine#{index}")
        create(:purchase, link: @product, seller: @user, offer_code: code)
      end

      query_counts = Hash.new(0)
      callback = lambda do |_name, _start, _finish, _id, payload|
        table = payload[:sql].to_s[/FROM [`](\w+)[`]/, 1]
        query_counts[table] += 1 if table
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get :index, params: { access_token: token.token }
      end

      expect(response).to be_successful
      expect(response.parsed_body["offer_codes"].size).to eq(Api::V2::OfferCodesController::RESULTS_PER_PAGE)
      expect(response.parsed_body["offer_codes"]).to all(include("times_used" => 1))
      expect(query_counts.fetch("purchases", 0)).to eq(3)
    end

    it "grants access with the account scope" do
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "account")
      get @action, params: @params.merge(access_token: token.token)
      expect(response).to be_successful
    end
  end

  describe "POST 'create'" do
    before do
      @product = create(:product, user: @user, description: "des", price_cents: 10_000)
      @new_offer_code_params = { name: "hi", amount_off: 31, max_purchase_count: 5 }

      @action = :create
      @params = { link_id: @product.external_id }.merge(@new_offer_code_params)
    end

    it_behaves_like "authorized oauth v1 api method"
    it_behaves_like "authorized oauth v1 api method only for edit_products scope"

    describe "when logged in with edit_products scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products")
        @params.merge!(access_token: @token.token)
      end

      it "creates a universal auto-applied code with a sale label" do
        post @action, params: @params.merge(universal: "true", auto_apply: "true", sale_label: "Black Friday")

        expect(response.parsed_body["success"]).to eq(true)
        code = @user.offer_codes.alive.last
        expect(code).to have_attributes(auto_apply: true, sale_label: "Black Friday", universal: true)
        expect(response.parsed_body["offer_code"]).to include("auto_apply" => true, "sale_label" => "Black Friday")
      end

      it "accepts a JSON boolean for auto_apply" do
        post @action, params: @params.merge(universal: true, auto_apply: true, sale_label: "Black Friday"), as: :json

        expect(response.parsed_body["success"]).to eq(true)
        code = @user.offer_codes.alive.last
        expect(code).to have_attributes(auto_apply: true, sale_label: "Black Friday", universal: true)
        expect(response.parsed_body["offer_code"]).to include("auto_apply" => true, "sale_label" => "Black Friday")
      end

      it "creates a universal percent code from a JSON boolean" do
        post @action, params: @params.merge(offer_type: "percent", universal: true), as: :json

        expect(response.parsed_body["success"]).to eq(true)
        code = @user.offer_codes.alive.last
        expect(code).to have_attributes(universal: true, amount_percentage: 31, auto_apply: false)
        expect(code.products).to be_empty
      end

      it "leaves auto apply off when it is false or omitted" do
        post @action, params: @params.merge(universal: "true", auto_apply: "false")
        post @action, params: @params.merge(name: "omitted", universal: "true")

        expect(@user.offer_codes.alive.pluck(:code, :auto_apply)).to contain_exactly(["hi", false], ["omitted", false])
      end

      it "keeps a code product-specific when universal is a string other than true" do
        post @action, params: @params.merge(universal: "False")
        post @action, params: @params.merge(name: "no", universal: "no")

        codes = @user.offer_codes.alive
        expect(codes.pluck(:code, :universal)).to contain_exactly(["hi", false], ["no", false])
        expect(codes.map(&:products)).to all(contain_exactly(@product))
      end

      it "leaves auto apply off when it is a string other than true" do
        post @action, params: @params.merge(universal: "true", auto_apply: "False")

        expect(@user.offer_codes.alive.pluck(:code, :auto_apply)).to contain_exactly(["hi", false])
      end

      describe "incorrect parameters" do
        it "returns error message" do
          post :create, params: @params.merge(amount_off: nil)
          expect(response.parsed_body["success"]).to eq(false)
          expect(response.parsed_body["message"]).to eq("You are missing required offer code parameters. Please refer to " \
                                               "https://gumroad.com/api#offer-codes for the correct parameters.")
        end
      end

      it "creates a new cents offer code" do
        post @action, params: @params.merge(offer_type: "cents")

        expect(@product.reload.offer_codes.alive.count).to eq 1
        offer_code = @product.offer_codes.alive.first
        expect(offer_code.code).to eq @new_offer_code_params[:name]
        expect(offer_code.amount_cents).to eq @new_offer_code_params[:amount_off]
        expect(offer_code.amount_percentage).to be(nil)
        expect(offer_code.max_purchase_count).to eq @new_offer_code_params[:max_purchase_count]
        expect(offer_code.currency_type).to eq @product.price_currency_type
        expect(offer_code.universal?).to eq false
        expect(offer_code.products).to match_array(@product)
      end

      it "marks offer codes created from the CLI" do
        request.user_agent = "gumroad-cli/1.0"

        post @action, params: @params.merge(offer_type: "cents")

        expect(@product.reload.offer_codes.alive.count).to eq 1
        expect(@product.offer_codes.alive.first.created_via_cli?).to be true
      end

      it "refuses a cents amount the integer column cannot store instead of raising" do
        expect do
          post @action, params: @params.merge(offer_type: "cents", amount_off: 1e20), as: :json
        end.not_to raise_error

        expect(response.parsed_body).to eq({ "success" => false, "message" => "One or more numeric values are out of range." })
        expect(@product.reload.offer_codes.alive.count).to eq(0)
      end

      it "refuses a minimum amount the integer column cannot store instead of raising" do
        expect do
          post @action, params: @params.merge(offer_type: "cents", minimum_amount_cents: 1e20), as: :json
        end.not_to raise_error

        expect(response.parsed_body).to eq({ "success" => false, "message" => "One or more numeric values are out of range." })
        expect(@product.reload.offer_codes.alive.count).to eq(0)
      end

      it "creates a new percent offer code" do
        post @action, params: @params.merge(offer_type: "percent")

        expect(@product.reload.offer_codes.alive.count).to eq(1)
        expect(@product.offer_codes.alive.first.code).to eq @new_offer_code_params[:name]
        expect(@product.offer_codes.alive.first.amount_percentage).to eq @new_offer_code_params[:amount_off]
        expect(@product.offer_codes.alive.first.amount_cents).to be(nil)
        expect(@product.offer_codes.alive.first.max_purchase_count).to eq @new_offer_code_params[:max_purchase_count]
      end

      it "creates a new cents offer code if amount_cents is passed in" do
        post @action, params: @params.merge(offer_type: "cents", amount_cents: 50)

        expect(@product.reload.offer_codes.alive.count).to eq 1
        expect(@product.offer_codes.alive.first.code).to eq @new_offer_code_params[:name]
        expect(@product.offer_codes.alive.first.amount_cents).to eq 50
        expect(@product.offer_codes.alive.first.amount_percentage).to be(nil)
        expect(@product.offer_codes.alive.first.max_purchase_count).to eq @new_offer_code_params[:max_purchase_count]
        expect(@product.offer_codes.alive.first.currency_type).to eq @product.price_currency_type
      end

      it "creates a cents offer code with a minimum_amount_cents threshold" do
        post @action, params: @params.merge(offer_type: "cents", minimum_amount_cents: 5000)

        expect(@product.reload.offer_codes.alive.count).to eq 1
        offer_code = @product.offer_codes.alive.first
        expect(offer_code.amount_cents).to eq @new_offer_code_params[:amount_off]
        expect(offer_code.minimum_amount_cents).to eq 5000
      end

      it "creates a percent offer code with a minimum_amount_cents threshold" do
        post @action, params: @params.merge(offer_type: "percent", minimum_amount_cents: 5000)

        expect(@product.reload.offer_codes.alive.count).to eq 1
        offer_code = @product.offer_codes.alive.first
        expect(offer_code.amount_percentage).to eq @new_offer_code_params[:amount_off]
        expect(offer_code.minimum_amount_cents).to eq 5000
      end

      it "leaves minimum_amount_cents nil when not provided" do
        post @action, params: @params.merge(offer_type: "cents")

        expect(@product.reload.offer_codes.alive.first.minimum_amount_cents).to be(nil)
      end

      it "returns minimum_amount_cents in the response when set" do
        post @action, params: @params.merge(offer_type: "cents", minimum_amount_cents: 5000)

        result = response.parsed_body.deep_symbolize_keys
        expect(result[:offer_code][:minimum_amount_cents]).to eq(5000)
      end

      it "creates a percent offer code by ignoring amount_cents and using amount_off" do
        post @action, params: @params.merge(offer_type: "percent", amount_cents: 50)

        expect(@product.reload.offer_codes.alive.count).to eq(1)
        expect(@product.offer_codes.alive.first.code).to eq @new_offer_code_params[:name]
        expect(@product.offer_codes.alive.first.amount_percentage).to eq 31
        expect(@product.offer_codes.alive.first.amount_cents).to be(nil)
        expect(@product.offer_codes.alive.first.max_purchase_count).to eq @new_offer_code_params[:max_purchase_count]
      end

      it "creates a new universal percent offer code" do
        post @action, params: @params.merge(offer_type: "percent", universal: "true")

        expect(@product.reload.offer_codes.alive.count).to eq 0
        expect(@product.user.offer_codes.universal_with_matching_currency(@product.price_currency_type).alive.count).to eq 1
        offer_code = @product.user.offer_codes.universal_with_matching_currency(@product.price_currency_type).alive.first
        expect(offer_code.code).to eq @new_offer_code_params[:name]
        expect(offer_code.amount_percentage).to eq @new_offer_code_params[:amount_off]
        expect(offer_code.amount_cents).to be(nil)
        expect(offer_code.max_purchase_count).to eq @new_offer_code_params[:max_purchase_count]
        expect(offer_code.universal?).to be(true)
        expect(offer_code.products).to be_empty
      end

      it "returns the right response" do
        post @action, params: @params

        result = response.parsed_body.deep_symbolize_keys
        expect(result).to eq(success: true, offer_code: @product.reload.offer_codes.alive.first.as_json(api_scopes: ["edit_products"]))
      end

      describe "there is already an offer code" do
        before do
          @first_offer_code = create(:offer_code, products: [@product])
        end

        it "persists a new offer code" do
          post @action, params: @params

          expect(@product.reload.offer_codes.alive.count).to eq(2)
          expect(@product.offer_codes.alive.first).to eq(@first_offer_code)
          expect(@product.offer_codes.alive.second.code).to eq(@new_offer_code_params[:name])
          expect(@product.offer_codes.alive.second.amount_cents).to eq(@new_offer_code_params[:amount_off])
          expect(@product.offer_codes.alive.second.max_purchase_count).to eq(@new_offer_code_params[:max_purchase_count])
        end
      end
    end
  end

  describe "GET 'show'" do
    before do
      @product = create(:product, user: @user, description: "des")
      @offer_code = create(:offer_code, code: "50_OFF", user: @user, products: [@product])

      @action = :show
      @params = {
        link_id: @product.external_id,
        id: @offer_code.external_id
      }
    end

    it_behaves_like "authorized oauth v1 api method"

    describe "when logged in with public scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "view_public")
        @params.merge!(access_token: @token.token)
      end

      it "fails gracefully on bad id" do
        get @action, params: @params.merge(id: @params[:id] + "++")
        expect(response.parsed_body).to eq({
          success: false,
          message: "The offer_code was not found."
        }.as_json)
      end

      it "returns the correct response" do
        get @action, params: @params

        result = response.parsed_body.deep_symbolize_keys
        expect(result).to eq(success: true, offer_code: @product.reload.offer_codes.alive.first.as_json(api_scopes: ["view_public"]))
        # For compatibility reasons, `code` is returned as `name`
        expect(result[:offer_code][:name]).to eq("50_OFF")
      end

      it "returns a universal offer code that excludes the product" do
        universal_offer_code = create(:universal_offer_code, user: @user, code: "UNI", excluded_products: [@product])

        get @action, params: @params.merge(id: universal_offer_code.external_id)

        result = response.parsed_body.deep_symbolize_keys
        expect(result[:success]).to eq(true)
        expect(result[:offer_code][:id]).to eq(universal_offer_code.external_id)
      end
    end
  end

  describe "PUT 'update'" do
    before do
      @product = create(:product, user: @user, description: "des", price_cents: 10_000)
      @offer_code = create(:offer_code, user: @user, products: [@product], code: "99_OFF", amount_cents: 9900, max_purchase_count: 69)
      @new_offer_code_params = { max_purchase_count: 96 }

      @action = :update
      @params = {
        link_id: @product.external_id,
        id: @offer_code.external_id
      }.merge @new_offer_code_params
    end

    it_behaves_like "authorized oauth v1 api method"
    it_behaves_like "authorized oauth v1 api method only for edit_products scope"

    describe "when logged in with edit_products scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products")
        @params.merge!(access_token: @token.token)
      end

      it "does not let a product-specific code auto apply" do
        put @action, params: @params.merge(auto_apply: "true")

        expect(response.parsed_body["success"]).to eq(false)
        expect(@offer_code.reload.auto_apply).to eq(false)
      end

      it "enables auto apply on a universal code from a JSON boolean" do
        @offer_code.update!(universal: true, products: [])

        put @action, params: @params.merge(auto_apply: true), as: :json

        expect(response.parsed_body["success"]).to eq(true)
        expect(@offer_code.reload.auto_apply).to eq(true)
      end

      it "does not let a code limited to new customers auto apply" do
        @offer_code.update!(universal: true, products: [], new_customers_only: true)

        put @action, params: @params.merge(auto_apply: true), as: :json

        expect(response.parsed_body).to include("success" => false, "message" => "A discount limited to new customers cannot be applied automatically.")
        expect(@offer_code.reload.auto_apply).to eq(false)
      end

      it "enables auto apply on a universal code from the string true" do
        @offer_code.update!(universal: true, products: [])

        put @action, params: @params.merge(auto_apply: "true")

        expect(response.parsed_body["success"]).to eq(true)
        expect(@offer_code.reload.auto_apply).to eq(true)
      end

      it "leaves auto apply off when it is a string other than true" do
        @offer_code.update!(universal: true, products: [])

        put @action, params: @params.merge(auto_apply: "False")

        expect(response.parsed_body["success"]).to eq(true)
        expect(@offer_code.reload.auto_apply).to eq(false)
      end

      it "fails gracefully on bad id" do
        put @action, params: @params.merge(id: @params[:id] + "++")
        expect(response.parsed_body).to eq({
          success: false,
          message: "The offer_code was not found."
        }.as_json)
      end

      it "updates offer code max_purchase_count" do
        put @action, params: @params
        expect(@product.reload.offer_codes.alive.count).to eq(1)
        expect(@product.offer_codes.alive.first.max_purchase_count).to eq(@new_offer_code_params[:max_purchase_count])
      end

      it "updates offer code minimum_amount_cents" do
        put @action, params: @params.merge(minimum_amount_cents: 5000)

        expect(@product.reload.offer_codes.alive.count).to eq(1)
        expect(@product.offer_codes.alive.first.minimum_amount_cents).to eq(5000)
      end

      it "returns the right response" do
        put @action, params: @params

        result = response.parsed_body.deep_symbolize_keys
        expect(result).to eq(success: true, offer_code: @product.reload.offer_codes.alive.first.as_json(api_scopes: ["edit_products"]))
      end

      it "refuses an update with a value the integer column cannot store instead of raising" do
        expect do
          put @action, params: @params.merge(minimum_amount_cents: 1e20), as: :json
        end.not_to raise_error

        expect(response.parsed_body).to eq({ "success" => false, "message" => "One or more numeric values are out of range." })
        expect(@offer_code.reload.minimum_amount_cents).to eq(nil)
      end

      it "does not update the code or amount_cents" do
        put @action, params: @params

        expect(@product.reload.offer_codes.alive.count).to eq(1)
        expect(@product.offer_codes.alive.first.code).to eq("99_OFF")
        expect(@product.offer_codes.alive.first.amount_cents).to eq(9900)
      end
    end
  end

  describe "DELETE 'destroy'" do
    before do
      @product = create(:product, user: @user, description: "des", price_cents: 10_000)
      @offer_code = create(:offer_code, user: @user, products: [@product], code: "99_OFF", amount_cents: 9900)
      @action = :destroy
      @params = { link_id: @product.external_id, id: @offer_code.external_id }
    end

    it_behaves_like "authorized oauth v1 api method"
    it_behaves_like "authorized oauth v1 api method only for edit_products scope"

    describe "when logged in with edit_products scope" do
      before do
        @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products")
        @params.merge!(access_token: @token.token)
      end

      it "works if offer code id passed in" do
        delete @action, params: @params
        expect(@product.reload.offer_codes.alive.count).to eq 0
      end

      it "deletes the universal offer code" do
        universal_offer = create(:universal_offer_code, user: @product.user, code: "uni1", amount_cents: 9900)
        expect(@product.user.offer_codes.universal_with_matching_currency(@product.price_currency_type).alive.count).to eq 1

        delete @action, params: @params.merge(id: universal_offer.external_id)
        expect(@product.user.offer_codes.universal_with_matching_currency(@product.price_currency_type).alive.count).to eq 0
      end

      it "fails gracefully on bad id" do
        delete @action, params: @params.merge(id: @params[:id] + "++")
        expect(response.parsed_body).to eq({
          success: false,
          message: "The offer_code was not found."
        }.as_json)
      end

      it "returns the right response" do
        delete @action, params: @params
        expect(response.parsed_body).to eq({
          success: true,
          message: "The offer_code was deleted successfully."
        }.as_json)
      end
    end
  end

  describe "sale schedule" do
    let(:product) { create(:product, user: @user, price_cents: 10_000) }
    let(:token) { create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products") }
    let(:code) { create(:percentage_offer_code, user: @user, universal: true, products: []) }
    let(:parameters) { { access_token: token.token, link_id: product.external_id } }
    let(:starts_at) { "2026-11-27T00:00:00-05:00" }
    let(:ends_at) { "2026-12-01T00:00:00-05:00" }
    let(:invalid_timestamp_message) { "expires_at must be an RFC 3339 timestamp with a time zone, or null." }

    def update_code(attributes)
      put :update, params: parameters.merge(id: code.external_id).merge(attributes), as: :json
    end

    it "creates a scheduled automatic sale and returns UTC timestamps" do
      post :create, params: parameters.merge(name: "SALE30", amount_off: 30, offer_type: "percent", universal: true, auto_apply: true,
                                             sale_label: "Black Friday", valid_at: starts_at, expires_at: ends_at), as: :json

      expect(response.parsed_body["offer_code"]).to include("valid_at" => "2026-11-27T05:00:00Z", "expires_at" => "2026-12-01T05:00:00Z", "auto_apply" => true, "sale_label" => "Black Friday")
      expect(@user.offer_codes.alive.sole).to have_attributes(valid_at: Time.utc(2026, 11, 27, 5), expires_at: Time.utc(2026, 12, 1, 5))
    end

    it "rejects an invalid timestamp on create without saving the code" do
      expect do
        post :create, params: parameters.merge(name: "SALE30", amount_off: 30, offer_type: "percent", universal: true, valid_at: starts_at, expires_at: "not-a-date"), as: :json
      end.not_to change(OfferCode, :count)

      expect(response.parsed_body).to include("success" => false, "message" => invalid_timestamp_message)
    end

    it "updates the schedule" do
      update_code(valid_at: starts_at, expires_at: ends_at)

      expect(response.parsed_body).to include("success" => true)
      expect(code.reload).to have_attributes(valid_at: Time.utc(2026, 11, 27, 5), expires_at: Time.utc(2026, 12, 1, 5))
    end

    # Time.zone.rfc3339 rolls the first three over to a different time instead of raising.
    ["2027-02-30T00:00:00Z", "2026-11-27T24:00:00Z", "2026-11-27T00:00:60-05:00", "2026-11-27T00:00:00", 1].each do |invalid|
      it "rejects #{invalid.inspect} without changing the code" do
        before_attributes = code.attributes
        update_code(valid_at: starts_at, expires_at: invalid, auto_apply: true)

        expect(response.parsed_body).to include("success" => false, "message" => invalid_timestamp_message)
        expect(code.reload.attributes).to eq(before_attributes)
      end
    end

    it "rejects an end before the start" do
      update_code(valid_at: ends_at, expires_at: starts_at)

      expect(response.parsed_body).to include("success" => false, "message" => "The discount code's start date must be earlier than its end date.")
    end

    it "rejects an end without a start" do
      update_code(expires_at: ends_at)

      expect(response.parsed_body).to include("success" => false, "message" => "The discount code's start date must be earlier than its end date.")
    end

    it "keeps omitted dates unchanged" do
      code.update!(valid_at: Time.iso8601(starts_at), expires_at: Time.iso8601(ends_at))
      update_code(auto_apply: true)

      expect(response.parsed_body).to include("success" => true)
      expect(code.reload).to have_attributes(valid_at: Time.utc(2026, 11, 27, 5), expires_at: Time.utc(2026, 12, 1, 5))
    end

    it "clears dates sent as null or an empty string" do
      code.update!(valid_at: Time.iso8601(starts_at), expires_at: Time.iso8601(ends_at))
      update_code(valid_at: nil, expires_at: "")

      expect(response.parsed_body).to include("success" => true)
      expect(code.reload).to have_attributes(valid_at: nil, expires_at: nil)
    end
  end

  describe "store-level offer codes" do
    let(:product) { create(:product, user: @user, price_currency_type: "usd", price_cents: 2000) }
    let(:token) { create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "edit_products") }
    let(:parameters) { { access_token: token.token } }
    let(:code) { create(:offer_code, user: @user, universal: true, products: [], amount_cents: 100, amount_percentage: nil, currency_type: "eur", auto_apply: true, excluded_products: [product]) }

    it "lists an automatic sale that a product-scoped list cannot see" do
      code
      get :index, params: parameters.merge(link_id: product.external_id)
      expect(response.parsed_body["offer_codes"]).to eq([])

      get :index, params: parameters

      expect(response.parsed_body["offer_codes"]).to include(a_hash_including("id" => code.external_id, "auto_apply" => true, "currency_type" => "eur"))
    end

    it "finds an expired automatic sale before older pages of manual codes" do
      code.update!(valid_at: 2.months.ago, expires_at: 1.month.ago, created_at: 3.months.ago)
      Array.new(30) { |index| create(:percentage_offer_code, user: @user, universal: true, products: [], code: "MANUAL#{index}") }

      get :index, params: parameters.merge(auto_apply: "true")

      expect(response.parsed_body["offer_codes"].map { _1["id"] }).to eq([code.external_id])
      expect(response.parsed_body).not_to have_key("next_page_key")

      get :index, params: parameters.merge(auto_apply: "false")
      expect(response.parsed_body["offer_codes"]).to all(include("auto_apply" => false))
      expect(response.parsed_body["offer_codes"].length).to eq(10)
    end

    it "rejects an invalid automatic-application filter" do
      get :index, params: parameters.merge(auto_apply: "yes")
      expect(response).to have_http_status(:bad_request)
    end

    it "reads and disables a sale without an eligible product" do
      get :show, params: parameters.merge(id: code.external_id)
      expect(response.parsed_body["offer_code"]).to include("id" => code.external_id)

      put :update, params: parameters.merge(id: code.external_id, auto_apply: false)

      expect(response.parsed_body["success"]).to eq(true)
      expect(code.reload.auto_apply).to be(false)
    end

    it "paginates codes with the same creation time without duplicates" do
      codes = travel_to(Time.utc(2026, 10, 15)) do
        Array.new(11) { |index| create(:percentage_offer_code, user: @user, universal: true, products: [], code: "PAGE#{index}") }
      end
      get :index, params: parameters
      first = response.parsed_body
      expect(first["offer_codes"].map { _1["id"] }).to eq(codes.last(10).reverse.map(&:external_id))
      expect(first["next_page_url"]).to start_with("/v2/offer_codes?")

      get :index, params: parameters.merge(page_key: first["next_page_key"])

      expect(response.parsed_body["offer_codes"].map { _1["id"] }).to eq([codes.first.external_id])
      expect(response.parsed_body).not_to have_key("next_page_key")
    end

    it "excludes deleted codes and another seller's codes" do
      code
      create(:percentage_offer_code, user: @user, universal: true, products: [], deleted_at: Time.current)
      create(:percentage_offer_code, universal: true, products: [])
      get :index, params: parameters
      expect(response.parsed_body["offer_codes"].map { _1["id"] }).to eq([code.external_id])
    end

    %i[show update].each do |action|
      it "refuses #{action} for another seller's code" do
        other_code = create(:percentage_offer_code, universal: true, products: [])
        if action == :show
          get :show, params: parameters.merge(id: other_code.external_id)
        else
          put :update, params: parameters.merge(id: other_code.external_id, auto_apply: true)
        end
        expect(response.parsed_body).to include("success" => false, "message" => "The offer_code was not found.")
        expect(other_code.reload.auto_apply).to be(false)
      end
    end

    it "requires a sales or product-edit scope for store-wide reads" do
      token.update!(scopes: "view_public")
      get :index, params: parameters
      expect(response).to have_http_status(:forbidden)
    end

    ["invalid", ["x"], { "cursor" => "x" }].each do |cursor|
      it "rejects an invalid pagination cursor #{cursor.inspect}" do
        get :index, params: parameters.merge(page_key: cursor)
        expect(response).to have_http_status(:bad_request)
      end
    end
  end
end
