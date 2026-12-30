# frozen_string_literal: false

require "spec_helper"
require "shared_examples/authorize_called"
require "shared_examples/order_association_with_cart_post_checkout"

include CurrencyHelper

describe PurchasesController, :vcr do
  include ManageSubscriptionHelpers

  render_views

  let(:price) { 600 }
  let(:product) { create(:product, price_cents: price) }
  let(:zero_plus_link) { create(:product, price_range: "0+") }
  let(:two_plus_link) { create(:product, price_range: "2+") }
  let(:params) do
    { permalink: product.unique_permalink,
      email: "sahil@gumroad.com",
      perceived_price_cents: price,
      cc_zipcode_required: "false",
      cc_zipcode: "12345",
      quantity: 1 }.merge(StripePaymentMethodHelper.success.to_stripejs_params)
  end

  let(:stripejs_params) do
    { permalink: product.unique_permalink,
      email: "sahil@gumroad.com",
      perceived_price_cents: price,
      quantity: 1 }.merge(StripePaymentMethodHelper.success.to_stripejs_params)
  end

  let(:stripejs_params_declined) do
    { permalink: product.unique_permalink,
      email: "sahil@gumroad.com",
      perceived_price_cents: price,
      quantity: 1 }.merge(StripePaymentMethodHelper.decline.to_stripejs_params)
  end

  let(:stripejs_card_error_params) do
    { card_data_handling_mode: "stripejs.0",
      stripe_error: {
        type: "card_error",
        code: "cvc_check_failed",
        message: "G'day mate. Your CVC aint right."
      },
      permalink: product.unique_permalink,
      email: "sahil@gumroad.com",
      perceived_price_cents: price,
      quantity: 1 }
  end

  let(:stripejs_other_error_params) do
    { card_data_handling_mode: "stripejs.0",
      stripe_error: {
        type: "api_error",
        message: "That's a knife?"
      },
      permalink: product.unique_permalink,
      email: "sahil@gumroad.com",
      perceived_price_cents: price,
      quantity: 1 }
  end

  let(:invalid_zipcode_params) do
    { permalink: product.unique_permalink,
      email: "sahil@gumroad.com",
      perceived_price_cents: price,
      cc_zipcode_required: "true",
      cc_zipcode: "12345",
      quantity: 1 }.merge(StripePaymentMethodHelper.success_zip_check_fails.with_zip_code.to_stripejs_params)
  end

  let(:invalid_zipcode_params_no_zip_code) do
    { permalink: product.unique_permalink,
      email: "sahil@gumroad.com",
      perceived_price_cents: price,
      cc_zipcode_required: "true",
      quantity: 1 }.merge(StripePaymentMethodHelper.success_zip_check_fails.to_stripejs_params)
  end

  let(:zero_plus_params) do
    { permalink: zero_plus_product.unique_permalink,
      email: "mike2@gumroad.com",
      perceived_price_cents: 0,
      price_range: "0",
      cc_zipcode_required: "false",
      cc_zipcode: "12345",
      quantity: 1 }
  end

  let(:two_plus_params) do
    { permalink: two_plus_product.unique_permalink,
      email: "mike3@gumroad.com",
      perceived_price_cents: 200,
      price_range: "200",
      cc_zipcode_required: "false",
      cc_zipcode: "12345",
      quantity: 1 }.merge(StripePaymentMethodHelper.success.to_stripejs_params)
  end

  let(:sca_params) do
    { permalink: product.unique_permalink,
      email: Faker::Internet.email,
      perceived_price_cents: price,
      quantity: 1 }.merge(StripePaymentMethodHelper.success_with_sca.to_stripejs_params)
  end

  # Created a second link that is different from the first one and lets us simulate 2 different purchases.
  let(:other_link) { create(:product, price_cents: price) }
  let(:other_params) do
    { permalink: other_product.unique_permalink,
      email: "mike@gumroad.com",
      perceived_price_cents: price,
      cc_zipcode_required: "false",
      cc_zipcode: "12345",
      quantity: 1 }.merge(StripePaymentMethodHelper.success.to_stripejs_params)
  end
  let(:seller) { create(:named_seller) }

  before do
    cookies[:_gumroad_guid] = SecureRandom.uuid
  end

  context "within seller area" do
    include_context "with user signed in as admin for seller"

    describe "PUT update" do
      let(:product) { create(:product, user: seller) }
      let(:purchase) { create(:purchase, link: product, seller:, email: "k@gumroad.com") }
      let(:obfuscated_id) { ObfuscateIds.encrypt(purchase.id) }

      it_behaves_like "authorize called for action", :put, :update do
        let(:record) { purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:request_params) { { id: obfuscated_id, email: " test@gumroad.com" } }
      end

      it "allows to update email address" do
        put :update, params: { id: obfuscated_id, email: " test@gumroad.com" }
        expect(response.parsed_body["success"]).to be(true)
        expect(purchase.reload.email).to eq "test@gumroad.com"
      end

      it "updates email addresses of bundle product purchases" do
        bundle_purchase = create(:purchase, link: create(:product, :bundle, user: seller))
        bundle_purchase.create_artifacts_and_send_receipt!
        put :update, params: { id: bundle_purchase.external_id, email: "newemail@gumroad.com" }
        expect(response.parsed_body["success"]).to be(true)
        expect(bundle_purchase.reload.email).to eq("newemail@gumroad.com")
        expect(bundle_purchase.product_purchases.map(&:email)).to all(eq("newemail@gumroad.com"))
      end

      it "allows to update giftee_email address" do
        product = create(:product, user: seller)
        gifter_email = "gifter@foo.com"
        giftee_email = "giftee@foo.com"
        gift = create(:gift, gifter_email:, giftee_email:, link: product)
        gifter_purchase = create(:purchase, link: product,
                                            seller:,
                                            price_cents: product.price_cents,
                                            email: gifter_email,
                                            purchase_state: "successful",
                                            is_gift_sender_purchase: true,
                                            stripe_transaction_id: "ch_zitkxbhds3zqlt",
                                            can_contact: true)

        gift.gifter_purchase = gifter_purchase

        gift.giftee_purchase = create(:purchase, link: product,
                                                 seller:,
                                                 email: giftee_email,
                                                 price_cents: 0,
                                                 is_gift_receiver_purchase: true,
                                                 purchase_state: "gift_receiver_purchase_successful",
                                                 can_contact: true)
        gift.mark_successful
        gift.save!
        put :update, params: { id: ObfuscateIds.encrypt(gifter_purchase.id), giftee_email: "new_giftee@example.com" }

        expect(response.parsed_body["success"]).to be(true)
        expect(gift.reload.giftee_email).to eq "new_giftee@example.com"
        expect(gift.giftee_purchase.email).to eq("new_giftee@example.com")
      end

      it "allows to update giftee_email when the gift has no giftee purchase" do
        product = create(:product, user: seller)
        gift = create(:gift, gifter_email: "gifter@example.com", giftee_email: "giftee@example.com", link: product)
        gifter_purchase = create(:purchase, link: product,
                                            seller:,
                                            email: "gifter@example.com",
                                            purchase_state: "successful",
                                            is_gift_sender_purchase: true,
                                            stripe_transaction_id: "ch_zitkxbhds3zqlt",
                                            can_contact: true)
        gift.gifter_purchase = gifter_purchase
        gift.save!

        put :update, params: { id: ObfuscateIds.encrypt(gifter_purchase.id), giftee_email: "new_giftee@example.com" }

        expect(response.parsed_body["success"]).to be(true)
        expect(gift.reload.giftee_email).to eq "new_giftee@example.com"
      end

      it "allows to update shipping information for the seller" do
        put :update, params: { id: obfuscated_id, street_address: "1640 3rd Street", city: "San Francisco", state: "CA", zip_code: "94107", country: "United States" }
        expect(response.parsed_body["success"]).to be(true)
        purchase.reload
        expect(purchase.street_address).to eq "1640 3rd Street"
        expect(purchase.city).to eq "San Francisco"
        expect(purchase.state).to eq "CA"
        expect(purchase.zip_code).to eq "94107"
        expect(purchase.country).to eq "United States"
      end

      it "does not change shipping information for blank params" do
        purchase.update!(street_address: "1640 3rd Street", city: "San Francisco", state: "CA", zip_code: "94107", country: "United States")
        put :update, params: { id: obfuscated_id, full_name: "John Doe", street_address: "", city: "", state: "", zip_code: "", country: "" }
        expect(response.parsed_body["success"]).to be(true)
        purchase.reload
        expect(purchase.full_name).to eq "John Doe"
        expect(purchase.street_address).to eq "1640 3rd Street"
        expect(purchase.city).to eq "San Francisco"
        expect(purchase.state).to eq "CA"
        expect(purchase.zip_code).to eq "94107"
        expect(purchase.country).to eq "United States"
      end

      it "does not allow to update if signed in user is not a seller" do
        sign_in create(:user)
        put :update, params: { id: obfuscated_id, street_address: "1640 3rd Street", city: "San Francisco", state: "CA", zip_code: "94107", country: "United States" }
        expect(response.parsed_body["success"]).to be(false)
      end
    end

    describe "multiseat license" do
      before do
        @product = create(:membership_product, is_multiseat_license: true, user: seller)
      end

      it "derives product's `is_multiseat_license` for new purchases" do
        purchase = create(:purchase, link: @product)
        expect(purchase.is_multiseat_license).to eq(true)

        @product.update(is_multiseat_license: false)
        new_purchase = create(:purchase, link: @product.reload)
        expect(purchase.reload.is_multiseat_license).to eq(true)
        expect(new_purchase.is_multiseat_license).to eq(false)
      end

      it "updates quantity for purchase with multiseat license enabled" do
        purchase = create(:purchase, link: @product)
        expect(purchase.quantity).to eq(1)

        put :update, params: { id: purchase.external_id, quantity: 2 }
        expect(response.parsed_body["success"]).to be(true)
        expect(purchase.reload.quantity).to eq(2)
      end

      it "ignores a quantity or email that arrives in a non-scalar shape" do
        purchase = create(:purchase, link: @product)
        purchase.update!(email: "buyer@example.com")

        put :update, params: { id: purchase.external_id, quantity: { a: "2" }, email: ["other@example.com"] }
        expect(response.parsed_body["success"]).to be(true)
        expect(purchase.reload.quantity).to eq(1)
        expect(purchase.email).to eq("buyer@example.com")
      end

      it "does not update quantity for purchase with multiseat license disabled" do
        @product.update(is_multiseat_license: false)
        purchase = create(:purchase, link: @product)
        expect(purchase.is_multiseat_license).to eq(false)
        expect(purchase.quantity).to eq(1)

        put :update, params: { id: purchase.external_id, quantity: 2 }
        expect(purchase.reload.quantity).to eq(1)
      end
    end

    describe "refund" do
      let(:seller) { create(:user, unpaid_balance_cents: 200) }

      it_behaves_like "authorize called for action", :put, :refund do
        let(:record) { Purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:request_params) { { id: @obfuscated_id, format: :json } }
      end

      before do
        @l = create(:product, user: seller)
        @p = create(:purchase_in_progress, link: @l, seller: @l.user, price_cents: 100, total_transaction_cents: 100, fee_cents: 30,
                                           chargeable: create(:chargeable))
        @p.process!
        @p.mark_successful!
        @obfuscated_id = ObfuscateIds.encrypt(@p.id)

        @old_paypal_purchase = create(:purchase_in_progress, link: @l, seller: @l.user, price_cents: 100, total_transaction_cents: 100, fee_cents: 30, created_at: 7.months.ago, card_type: "paypal")
        @old_paypal_purchase.process!
        @old_paypal_purchase.mark_successful!
      end

      it "404s for already refunded purchases" do
        @p.update!(stripe_refunded: true)
        put :refund, params: { id: @obfuscated_id, format: :json }
        expect(response.parsed_body).to eq "success" => false, "error" => "Not found"
        expect(response).to have_http_status(:not_found)
      end

      it "returns 404 for PayPal purchases that are more than 6 months old" do
        put :refund, params: { id: @old_paypal_purchase.external_id, format: :json }
        expect(response.parsed_body).to eq "success" => false, "error" => "Not found"
        expect(response).to have_http_status(:not_found)
      end

      it "404s for non existent purchases" do
        put :refund, params: { id: 121_212_121, format: :json }
        expect(response.parsed_body).to eq "success" => false, "error" => "Not found"
        expect(response).to have_http_status(:not_found)
      end

      it "404s for free 0+ purchases" do
        l = create(:product, price_range: "0+", price_cents: 0, user: seller)
        p = create(:purchase, link: l, seller: l.user, price_cents: 0, total_transaction_cents: 0,
                              stripe_fingerprint: nil, stripe_transaction_id: nil)
        put :refund, params: { id: ObfuscateIds.encrypt(p.id), format: :json }
        expect(response.parsed_body).to eq "success" => false, "error" => "Not found"
        expect(response).to have_http_status(:not_found)
      end

      it "404s for purchases not belong to this user" do
        other_user = create(:user, unpaid_balance_cents: 200)
        oldproduct = @p.link
        @p.link = create(:product, user: other_user)
        @p.seller = @p.link.user
        @p.save!
        put :refund, params: { id: @obfuscated_id, format: :json }
        expect(response.parsed_body).to eq "success" => false, "error" => "Not found"
        expect(response).to have_http_status(:not_found)
        @p.link = oldproduct
        @p.save
      end

      it "sends refund email" do
        expect do
          put :refund, params: { id: @obfuscated_id, format: :json }
        end.to have_enqueued_mail(CustomerMailer, :refund)
      end

      it "returns status message on success" do
        put :refund, params: { id: @obfuscated_id, format: :json }
        expect(response.parsed_body["success"]).to be(true)
        expect(response.parsed_body["message"]).to_not be(nil)
      end

      it "returns error message on failure" do
        allow_any_instance_of(Purchase).to receive(:refund_and_save!).and_return(false)
        put :refund, params: { id: @obfuscated_id, format: :json }
        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["message"]).to_not be(nil)
      end

      it "displays insufficient funds error if creator's paypal account does not funds to refund the purchase" do
        allow_any_instance_of(User).to receive(:native_paypal_payment_enabled?).and_return(true)

        purchase = create(:purchase, link: @l, charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                                     merchant_account: create(:merchant_account_paypal, charge_processor_merchant_id: "EF7UQSZMFR3UU"),
                                     paypal_order_id: "36842509RK4544740", stripe_transaction_id: "8LE286804S000725B")

        put :refund, params: { id: purchase.external_id, format: :json }

        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["message"]).to eq("Your PayPal account does not have sufficient funds to make this refund.")
      end

      it "displays an error when refund amount contains commas" do
        put :refund, params: { id: @obfuscated_id, amount: "1,00", format: :json }

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Commas not supported in refund amount.")
      end

      it "issues a full refund when total amount is passed as param" do
        put :refund, params: { id: @obfuscated_id, amount: "1.00", format: :json }

        expect(response.parsed_body["success"]).to eq(true)
        expect(response.parsed_body["id"]).to eq(@p.external_id)
        expect(response.parsed_body["partially_refunded"]).to eq(false)
      end

      it "issues a partial refund when partial amount is passed as param" do
        put :refund, params: { id: @obfuscated_id, amount: "0.50", format: :json }

        expect(response.parsed_body["success"]).to eq(true)
        expect(response.parsed_body["id"]).to eq(@p.external_id)
        expect(response.parsed_body["partially_refunded"]).to eq(true)
      end

      context "when product is sold in a single unit currency type" do
        before do
          @l.update!(price_currency_type: "jpy", price_cents: 1000)
          @p1 = create(:purchase_in_progress,
                       link: @l,
                       seller: @l.user,
                       price_cents: 914,
                       total_transaction_cents: 100,
                       fee_cents: 54,
                       displayed_price_cents: 1000,
                       displayed_price_currency_type: "jpy",
                       rate_converted_to_usd: "109.383",
                       chargeable: create(:chargeable))
          @p1.process!
          @p1.mark_successful!

          @obfuscated_id = ObfuscateIds.encrypt(@p1.id)
          allow_any_instance_of(User).to receive(:unpaid_balance_cents).and_return(100_00)
        end

        it "issues a partial refund when partial amount is passed as param" do
          put :refund, params: { id: @obfuscated_id, amount: "500", format: :json }

          expect(response.parsed_body["success"]).to eq(true)
          expect(response.parsed_body["id"]).to eq(@p1.external_id)
          expect(response.parsed_body["partially_refunded"]).to eq(true)
        end

        it "issues a full refund when amount param is missing" do
          put :refund, params: { id: @obfuscated_id, format: :json }

          expect(response.parsed_body["success"]).to eq(true)
          expect(response.parsed_body["id"]).to eq(@p1.external_id)
          expect(response.parsed_body["partially_refunded"]).to eq(false)
        end

        it "issues a full refund when total amount is passed as param" do
          put :refund, params: { id: @obfuscated_id, amount: "1000", format: :json }

          expect(response.parsed_body["success"]).to eq(true)
          expect(response.parsed_body["id"]).to eq(@p1.external_id)
          expect(response.parsed_body["partially_refunded"]).to eq(false)
        end
      end

      context "when there's a record invalid exception" do
        before do
          allow_any_instance_of(Purchase).to receive(:refund!).and_raise(ActiveRecord::RecordInvalid)
        end

        it "notifies error tracker and responds with error message" do
          expect(ErrorNotifier).to receive(:notify).with(instance_of(ActiveRecord::RecordInvalid))

          put :refund, params: { id: @obfuscated_id, amount: "1000", format: :json }

          expect(response.parsed_body).to eq "success" => false, "message" => "Sorry, something went wrong."
          expect(response).to have_http_status(:unprocessable_content)
        end
      end
    end

    describe "#search" do
      it_behaves_like "authorize called for action", :get, :search do
        let(:record) { Purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:policy_method) { :index? }
      end

      it "returns some proper json" do
        product = create(:product, user: seller)
        create(:purchase, email: "bob@exampleabc.com", link: product, seller: product.user, created_at: 6.days.ago)
        create(:purchase, email: "jane@exampleefg.com", link: product, seller: product.user)
        create(:purchase, link: product, seller: product.user, full_name: "edgar abc gumstein")
        index_model_records(Purchase)

        get :search, params: { query: "bob" }
        expect(response.parsed_body.length).to eq 1
        expect(response.parsed_body[0]["email"]).to eq "bob@exampleabc.com"
      end

      it "does not serialize buyer_presentment or issue presentment queries" do
        # Audience search serializes up to 100 purchases with as_json(version: 2) but
        # without the Sales API preloads, so the Sales-API-only buyer_presentment field
        # must stay out of this path — both the key and its per-purchase presentment
        # queries. (Refund SUM queries pre-date the field and are asserted elsewhere.)
        product = create(:product, user: seller)
        purchase = create(:purchase, email: "bob@exampleabc.com", link: product, seller: product.user)
        create(:purchase_presentment, purchase:)
        index_model_records(Purchase)

        presentment_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          sql = payload[:sql].to_s
          presentment_queries << sql if sql.include?("purchase_presentments") || sql.include?("charge_presentments")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :search, params: { query: "bob" }
        end

        expect(response.parsed_body.length).to eq 1
        expect(response.parsed_body[0]).not_to have_key("buyer_presentment")
        expect(presentment_queries).to be_empty
      end

      it "returns results sorted by score" do
        product = create(:product, user: seller)
        purchases = [
          create(:purchase, email: "a@a.com", link: product, full_name: "John John"),
          create(:purchase, email: "a@a.com", link: product, full_name: "John John John"),
          create(:purchase, email: "a@a.com", link: product, full_name: "John")
        ]
        index_model_records(Purchase)

        get :search, params: { query: "john" }
        expect(response.parsed_body[0]["id"]).to eq purchases[1].external_id
        expect(response.parsed_body[1]["id"]).to eq purchases[0].external_id
        expect(response.parsed_body[2]["id"]).to eq purchases[2].external_id
      end

      it "supports pagination" do
        product = create(:product, user: seller)
        purchases = [
          create(:purchase, email: "bob@exampleabc.com", link: product, seller:, created_at: 6.days.ago),
          create(:purchase, email: "bob@exampleabc.com", link: product, seller:, created_at: 5.days.ago)
        ]
        stub_const("#{described_class}::SEARCH_RESULTS_PER_PAGE", 1)
        index_model_records(Purchase)

        get :search, params: { query: "bob" }
        expect(response.parsed_body.length).to eq 1
        expect(response.parsed_body[0]["id"]).to eq purchases[1].external_id
        get :search, params: { query: "bob", page: 2 }
        expect(response.parsed_body.length).to eq 1
        expect(response.parsed_body[0]["id"]).to eq purchases[0].external_id
      end

      it "clamps a non-numeric page to the first Elasticsearch offset" do
        expect(PurchaseSearchService).to receive(:search).with(hash_including(from: 0)).and_call_original

        get :search, params: { page: "zzz" }

        expect(response).to have_http_status(:ok)
      end

      it "serves the first page when the page param is not a scalar" do
        get :search, params: { query: "bob", page: { a: "1" } }
        expect(response).to have_http_status(:ok)

        get :search, params: { query: "bob", page: ["2"] }
        expect(response).to have_http_status(:ok)
      end

      it "clamps a page past the last Elasticsearch window" do
        expect(PurchaseSearchService).to receive(:search).with(hash_including(from: 9_900)).and_call_original

        get :search, params: { page: 10_000 }

        expect(response).to have_http_status(:ok)
      end

      it "does not return the recurring purchase" do
        product = create(:membership_product, user: seller, subscription_duration: :monthly)
        user = create(:user, email: "subuser@example.com", credit_card: create(:credit_card))
        subscription = create(:subscription, link: product, user:, created_at: 3.days.ago)
        create(:purchase, email: user.email, is_original_subscription_purchase: true, link: product, subscription:, purchaser: user)
        create(:purchase, email: user.email, is_original_subscription_purchase: false, link: product, subscription:, purchaser: user)
        index_model_records(Purchase)

        get :search, params: { query: "sub" }
        expect(response.parsed_body.length).to eq 1
        expect(response.parsed_body[0]["email"]).to eq "subuser@example.com"
        expect(response.parsed_body[0]["subscription_id"]).to eq subscription.external_id
      end

      it "does not return both gift purchases" do
        product = create(:product, user: seller)
        create(:purchase, link: product, seller:, purchase_state: "successful")
        gifter_email = "gifter@foo.com"
        giftee_email = "giftee@domain.org"
        gift = create(:gift, gifter_email:, giftee_email:, link: product)
        gifter_purchase = create(:purchase, link: product,
                                            seller:,
                                            price_cents: product.price_cents,
                                            email: gifter_email,
                                            purchase_state: "successful",
                                            is_gift_sender_purchase: true,
                                            stripe_transaction_id: "ch_zitkxbhds3zqlt",
                                            can_contact: true)

        gift.gifter_purchase = gifter_purchase

        gift.giftee_purchase = create(:purchase, link: product,
                                                 seller:,
                                                 email: giftee_email,
                                                 price_cents: 0,
                                                 is_gift_receiver_purchase: true,
                                                 purchase_state: "gift_receiver_purchase_successful",
                                                 can_contact: true)
        gift.mark_successful
        gift.save!
        index_model_records(Purchase)

        get :search, params: { query: giftee_email }

        expect(response.parsed_body.length).to eq 1
        expect(response.parsed_body[0]["email"]).to eq giftee_email
      end

      it "includes variant details" do
        product = create(:product, user: seller)
        category = create(:variant_category, link: product, title: "Color")
        variant = create(:variant, variant_category: category, name: "Blue")
        create(:purchase, email: "bob@exampleabc.com", link: product, seller: product.user, created_at: 6.days.ago, variant_attributes: [variant])
        create(:purchase, email: "jane@exampleefg.com", link: product, seller: product.user)
        index_model_records(Purchase)

        get :search, params: { query: "bob" }

        expect(response.parsed_body[0]["variants"]).to eq ({
          category.external_id => {
            "title" => category.title,
            "selected_variant" => {
              "id" => variant.external_id,
              "name" => variant.name
            }
          }
        })
      end

      context "for subscriptions that have been upgraded" do
        before do
          setup_subscription
        end

        it "includes the upgraded purchase" do
          seller = @product.user
          @original_purchase.update!(full_name: "Sally Gumroad")

          travel_to(@originally_subscribed_at + 1.month) do
            params = {
              price_id: @yearly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: @original_tier_yearly_price.price_cents,
              perceived_upgrade_price_cents: @original_tier_yearly_upgrade_cost_after_one_month,
            }

            result =
              Subscription::UpdaterService.new(subscription: @subscription,
                                               gumroad_guid: "abc123",
                                               params:,
                                               logged_in_user: @user,
                                               remote_ip: "1.1.1.1").perform

            expect(result[:success]).to eq true

            index_model_records(Purchase)

            sign_in seller

            get :search, params: { query: "sally" }


            expect(response.parsed_body.length).to eq 1
            expect(response.parsed_body[0]["purchase_email"]).to eq @original_purchase.email
          end
        end
      end
    end

    describe "change_can_contact" do
      before do
        @product = create(:product, user: seller)
        @purchase = create(:purchase, link: @product)
      end

      it_behaves_like "authorize called for action", :post, :change_can_contact do
        let(:record) { @purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:request_params) { { id: ObfuscateIds.encrypt(@purchase.id) } }
      end

      it "changes can_contact and returns HTTP success" do
        expect do
          post :change_can_contact, params: { id: @purchase.external_id, can_contact: false }
        end.to change { @purchase.reload.can_contact }.from(true).to(false)
        expect(response).to be_successful

        expect do
          post :change_can_contact, params: { id: @purchase.external_id, can_contact: true }
        end.to change { @purchase.reload.can_contact }.from(false).to(true)
        expect(response).to be_successful

        expect do
          post :change_can_contact, params: { id: @purchase.external_id, can_contact: true }
        end.to_not change { @purchase.reload.can_contact }
        expect(response).to be_successful
      end
    end

    describe "POST cancel_preorder_by_seller" do
      let(:purchase) { create(:preorder_authorization_purchase, price_cents: 300) }
      let(:seller) { purchase.seller }

      it_behaves_like "authorize called for action", :post, :cancel_preorder_by_seller do
        let(:record) { purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:request_params) { { id: ObfuscateIds.encrypt(purchase.id) } }
      end

      it "returns 404 json for invalid purchase" do
        expect do
          post :cancel_preorder_by_seller, params: { id: ObfuscateIds.encrypt(999_999) }
        end.to raise_error(ActionController::RoutingError, "Not Found")
      end

      context "with successful preorder" do
        let(:preorder_link) { create(:preorder_link, link: purchase.link) }

        before do
          preorder = create(:preorder, preorder_link:, seller:, state: "authorization_successful")
          purchase.update!(preorder:)
        end

        it "cancels the preorder" do
          post :cancel_preorder_by_seller, params: { id: ObfuscateIds.encrypt(purchase.id) }

          expect(response.parsed_body["success"]).to be(true)
          expect(purchase.preorder.reload.state).to eq("cancelled")
        end
      end
    end

    describe "GET export" do
      let(:params) { {} }

      before do
        @product = create(:product, user: seller, custom_fields: [create(:custom_field, name: "Height"), create(:custom_field, name: "Age")])
        @purchase_1 = create(:purchase, link: @product, purchase_custom_fields: [build(:purchase_custom_field, name: "Age", value: "25")])
        @purchase_2 = create(:purchase, link: @product, purchase_custom_fields: [build(:purchase_custom_field, name: "Citizenship", value: "Japan")])
        @purchase_3 = create(:purchase, link: build(:product, user: seller))
        create(:purchase)
        index_model_records(Purchase)
      end

      def csv_safe(value)
        return value if value.nil?
        str = value.to_s
        return value if str.empty?
        first = str[0]
        if first == "+" || first == "-"
          return value if str[1..]&.match?(/\A\d+\.?\d*\z/)
        end
        %w[= @ | % \r \t + -].include?(first) ? "'#{value}" : value
      end

      def find_csv_row(csv, purchase)
        id = csv_safe(purchase.external_id)
        csv[1..-2].find { |row| row.first == id }
      end

      def expect_correct_csv(csv_string)
        csv = CSV.parse(csv_string)
        expect(csv.size).to eq(5)
        expect(csv[0]).to eq(Exports::PurchaseExportService::PURCHASE_FIELDS + ["Age", "Height", "Citizenship"])
        row1 = find_csv_row(csv, @purchase_1)
        row2 = find_csv_row(csv, @purchase_2)
        row3 = find_csv_row(csv, @purchase_3)
        expect([row1.first] + row1.last(3)).to eq([csv_safe(@purchase_1.external_id), "25", nil, nil])
        expect([row2.first] + row2.last(3)).to eq([csv_safe(@purchase_2.external_id), nil, nil, "Japan"])
        expect([row3.first] + row3.last(3)).to eq([csv_safe(@purchase_3.external_id), nil, nil, nil])
        expect([csv.last.first] + csv.last.last(3)).to eq(["Totals", nil, nil, nil])
      end

      it_behaves_like "authorize called for action", :get, :export do
        let(:record) { Purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:policy_method) { :index? }
      end

      context "when number of sales is larger than threshold" do
        before do
          stub_const("Exports::PurchaseExportService::SYNCHRONOUS_EXPORT_THRESHOLD", 1)
        end

        it "queues sidekiq job and redirects to customers path with flash message" do
          get :export

          export = SalesExport.last!
          expect(export.recipient).to eq(user_with_role_for_seller)

          expect(Exports::Sales::CreateAndEnqueueChunksWorker).to have_enqueued_sidekiq_job(export.id)
          expect(flash[:notice]).to eq("You will receive an email in your inbox with the data you've requested shortly.")
          expect(response).to redirect_to(customers_path)
          expect(response).to have_http_status(:see_other)
        end

        context "when running sidekiq jobs" do
          it "results with the expected compiled CSV being emailed", :sidekiq_inline do
            stub_const("Exports::Sales::CreateAndEnqueueChunksWorker::MAX_PURCHASES_PER_CHUNK", 2)
            get :export

            email = ActionMailer::Base.deliveries.last
            expect(email.to).to eq([user_with_role_for_seller.email])

            expect_correct_csv(email.body.parts.last.body.to_s)
          end
        end

        context "when admin is signed in and impersonates seller" do
          before do
            @admin_user = create(:admin_user)
            sign_in @admin_user
            controller.impersonate_user(seller)
          end

          it "queues sidekiq job for the admin" do
            get :export

            export = SalesExport.last!
            expect(export.recipient).to eq(@admin_user)

            expect(Exports::Sales::CreateAndEnqueueChunksWorker).to have_enqueued_sidekiq_job(export.id)
            expect(flash[:notice]).to eq("You will receive an email in your inbox with the data you've requested shortly.")
            expect(response).to redirect_to(customers_path)
            expect(response).to have_http_status(:see_other)
          end
        end
      end

      context "when sales data is smaller than threshold" do
        it "sends data as CSV" do
          get :export
          expect(response.header["Content-Type"]).to include "text/csv"
          expect_correct_csv(response.body.to_s)
        end

        it "queues the emailed export when force_async is set" do
          get :export, params: { force_async: true }

          export = SalesExport.last!
          expect(export.recipient).to eq(user_with_role_for_seller)
          expect(Exports::Sales::CreateAndEnqueueChunksWorker).to have_enqueued_sidekiq_job(export.id)
          expect(response).to redirect_to(customers_path)
          expect(response).to have_http_status(:see_other)
        end

        # The analytics dashboard waits on this answer before it promises the seller an email,
        # so a redirect to a whole HTML page would be both wasteful and ambiguous.
        it "answers with JSON when the caller asks for it" do
          request.headers["Accept"] = "application/json"
          get :export, params: { force_async: true }

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to eq({ "success" => true })
          expect(Exports::Sales::CreateAndEnqueueChunksWorker).to have_enqueued_sidekiq_job(SalesExport.last!.id)
        end

        it "sends data as CSV with purchases in the correct order", :elasticsearch_wait_for_refresh do
          # We don't expect ES to return documents in any specific order,
          # because we expect the purchases.find_each in #purchases_data to order them.
          # The following lines manufactures a situation where ES will return purchase_2 after purchase_3:
          @purchase_2.__elasticsearch__.delete_document
          @purchase_2.__elasticsearch__.index_document
          get :export
          expect(response.header["Content-Type"]).to include "text/csv"
          expect_correct_csv(response.body.to_s)
        end
      end

      it "can filter by products and variants" do
        category = create(:variant_category, link: create(:product, user: seller))
        variant = create(:variant, variant_category: category)
        variant_purchase = create(:purchase, link: category.link, variant_attributes: [variant])
        index_model_records(Purchase)

        # response.body.lines.size - 2 => all lines without CSV header and totals
        get :export, params: {}
        expect(response.body.lines.size - 2).to eq(seller.sales.count)

        get :export, params: { product_ids: [], variant_ids: [] }
        expect(response.body.lines.size - 2).to eq(seller.sales.count)

        get :export, params: { product_ids: [@purchase_3.link.external_id], variant_ids: [] }
        expect(response.body.lines.size - 2).to eq(1)
        expect(response.body).to include(@purchase_3.external_id)

        get :export, params: { product_ids: [], variant_ids: [variant.external_id] }
        expect(response.body.lines.size - 2).to eq(1)
        expect(response.body).to include(variant_purchase.external_id)

        get :export, params: { product_ids: [seller.products.first.external_id], variant_ids: [variant.external_id] }
        expect(response.body.lines.size - 2).to eq(3)
        expect(response.body).to include(@purchase_1.external_id)
        expect(response.body).to include(@purchase_2.external_id)
        expect(response.body).not_to include(@purchase_3.external_id)
        expect(response.body).to include(variant_purchase.external_id)
      end

      it "filters by start_time and end_time" do
        in_range_purchase = create(:purchase, link: @product, seller: seller, created_at: Time.utc(2023, 6, 15, 12, 0, 0))
        before_purchase = create(:purchase, link: @product, seller: seller, created_at: Time.utc(2023, 6, 1, 12, 0, 0))
        after_purchase = create(:purchase, link: @product, seller: seller, created_at: Time.utc(2023, 6, 30, 12, 0, 0))
        index_model_records(Purchase)

        get :export, params: { start_time: "2023-06-10", end_time: "2023-06-20" }

        expect(response.body).to include(in_range_purchase.external_id)
        expect(response.body).not_to include(before_purchase.external_id)
        expect(response.body).not_to include(after_purchase.external_id)
        expect(response.body.lines.size - 2).to eq(1)
      end

      # A malformed date used to reach `Date.parse` in the export service unparsed and answer a 500
      # page on the seller's own session. A 400 is the answer, and the CSV must not go out: a
      # dropped filter would return every sale the seller has to someone who asked for a week.
      context "when a date filter is not a date" do
        before do
          create(:purchase, link: @product, seller: seller, created_at: Time.utc(2023, 6, 15, 12, 0, 0))
          index_model_records(Purchase)
        end

        it "answers 400 for a malformed start_time" do
          get :export, params: { start_time: "garbage" }

          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body).to eq("success" => false, "error" => "Invalid start_time.")
          expect(response.body).not_to include("Purchase ID")
        end

        it "answers 400 for a date that does not exist" do
          get :export, params: { end_time: "2026-02-30" }

          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body).to eq("success" => false, "error" => "Invalid end_time.")
        end

        it "answers 400 for a nested start_time param instead of raising TypeError" do
          get :export, params: { start_time: { a: "1" } }

          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body).to eq("success" => false, "error" => "Invalid start_time.")
        end

        it "answers 400 for an array end_time param" do
          get :export, params: { end_time: ["2023-06-10"] }

          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body).to eq("success" => false, "error" => "Invalid end_time.")
        end

        it "still accepts a valid range" do
          get :export, params: { start_time: "2023-06-10", end_time: "2023-06-20" }

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("Purchase ID")
        end
      end

      it "filters out non-charged sales, and sales from other sellers" do
        create(:purchase)
        create(:failed_purchase, link: @product)
        create(:purchase, link: @product, purchase_state: "not_charged")
        index_model_records(Purchase)

        get :export
        expect(response.body.lines.size - 2).to eq(seller.sales.successful.count)
      end

      it "includes not_charged free trial purchases" do
        free_trial_membership_purchase = create(:free_trial_membership_purchase, link: create(:membership_product, :with_free_trial_enabled, user: seller))
        index_model_records(Purchase)

        get :export
        expect(response.body.lines.size - 2).to eq(seller.sales.successful.count + 1)
        expect(response.body).to include(free_trial_membership_purchase.external_id)
      end

      it "interprets the submitted start_time / end_time as UTC regardless of seller's time zone" do
        seller.update!(timezone: "Tokyo")

        expect(PurchaseSearchService).to receive(:new).with(
          hash_including(
            created_on_or_after: Time.utc(2020, 8, 1).beginning_of_day,
            created_before: Time.utc(2020, 9, 1),
        )).and_call_original

        params[:start_time] = "2020-08-01"
        params[:end_time] = "2020-08-31"
        get :export, params:
      end

      # The analytics dashboard buckets its chart by the seller's clock, so the CSV it promises
      # has to use the same boundaries. Tokyo is UTC+9: its August 1 runs from 2020-07-31 15:00
      # UTC to 2020-08-01 15:00 UTC.
      it "uses the seller's own day boundaries when in_seller_time_zone is set" do
        seller.update!(timezone: "Tokyo")

        inside_sellers_first_day = create(:purchase, link: @product, seller:, created_at: Time.utc(2020, 7, 31, 16, 0, 0))
        already_the_sellers_next_month = create(:purchase, link: @product, seller:, created_at: Time.utc(2020, 8, 31, 20, 0, 0))
        index_model_records(Purchase)

        get :export, params: { start_time: "2020-08-01", end_time: "2020-08-31", in_seller_time_zone: true }

        expect(response.body).to include(inside_sellers_first_day.external_id)
        expect(response.body).not_to include(already_the_sellers_next_month.external_id)
      end

      # `created_before` is a strict `lt` serialized to whole seconds, so an end-of-day boundary
      # drops the last second of the range. Analytics counts it, so the seller-clock export has to.
      it "includes the last second of the range when in_seller_time_zone is set" do
        seller.update!(timezone: "Tokyo")

        last_second = create(:purchase, link: @product, seller:, created_at: Time.utc(2020, 8, 31, 14, 59, 59))
        index_model_records(Purchase)

        get :export, params: { start_time: "2020-08-01", end_time: "2020-08-31", in_seller_time_zone: true }

        expect(response.body).to include(last_second.external_id)
      end

      it "sends the file when Ruby frees memory before the download starts" do
        get :export
        GC.start

        expect_correct_csv(response.body)
      end

      it "includes purchases at UTC midnight boundary regardless of seller's timezone" do
        seller.update!(timezone: "Pacific Time (US & Canada)")

        at_start_boundary = create(:purchase, link: @product, seller:, created_at: Time.utc(2023, 6, 10, 3, 0, 0))
        at_end_boundary = create(:purchase, link: @product, seller:, created_at: Time.utc(2023, 6, 20, 22, 0, 0))
        before_range = create(:purchase, link: @product, seller:, created_at: Time.utc(2023, 6, 9, 23, 59, 59))
        after_range = create(:purchase, link: @product, seller:, created_at: Time.utc(2023, 6, 21, 0, 0, 1))
        index_model_records(Purchase)

        get :export, params: { start_time: "2023-06-10", end_time: "2023-06-20" }

        expect(response.body).to include(at_start_boundary.external_id)
        expect(response.body).to include(at_end_boundary.external_id)
        expect(response.body).not_to include(before_range.external_id)
        expect(response.body).not_to include(after_range.external_id)
      end
    end

    describe "GET export with mobile authentication" do
      let(:oauth_app) { create(:oauth_application, owner: seller) }
      let(:access_token) do
        create("doorkeeper/access_token", application: oauth_app, resource_owner_id: seller.id, scopes: "creator_api")
      end
      let(:tempfile) do
        Tempfile.new(["sales", ".csv"]).tap do |file|
          file.write("id\n")
          file.rewind
        end
      end

      before do
        sign_out(user_with_role_for_seller)
        allow(Exports::PurchaseExportService).to receive(:export).and_return(tempfile)
      end

      after do
        tempfile.close!
      end

      it "uses the mobile token to export sales" do
        get :export, params: {
          access_token: access_token.token,
          mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN
        }

        expect(response).to be_successful
        expect(Exports::PurchaseExportService).to have_received(:export).with(hash_including(seller:, recipient: seller))
      end

      context "when the token does not have the creator_api scope" do
        let(:access_token) do
          create("doorkeeper/access_token", application: oauth_app, resource_owner_id: seller.id, scopes: "mobile_api")
        end

        it "does not sign in the token owner" do
          expect(controller).not_to receive(:sign_in)

          get :export, params: {
            access_token: access_token.token,
            mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN
          }

          expect(response).to have_http_status(:forbidden)
          expect(Exports::PurchaseExportService).not_to have_received(:export)
        end
      end

      context "when the browser has a stale seller switch cookie" do
        let(:other_seller) { create(:user) }

        before do
          create(:team_membership, user: seller, seller: other_seller, role: TeamMembership::ROLE_ADMIN)
          cookies.encrypted[:current_seller_id] = other_seller.id
        end

        it "exports the mobile token owner's sales" do
          get :export, params: {
            access_token: access_token.token,
            mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN
          }

          expect(response).to be_successful
          expect(Exports::PurchaseExportService).to have_received(:export).with(hash_including(seller:, recipient: seller))
        end
      end

      it "exports the brand's sales to the team member who holds a brand token" do
        member = create(:user)
        membership = create(:team_membership, user: member, seller:, role: TeamMembership::ROLE_ADMIN)
        brand_token = MobileAccountToken.issue!(application: oauth_app, scopes: "creator_api", expires_in: nil, resource_owner: seller, team_membership: membership)

        get :export, params: {
          access_token: brand_token.token,
          mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN
        }

        expect(response).to be_successful
        expect(controller.current_user).to eq(member)
        expect(Exports::PurchaseExportService).to have_received(:export).with(hash_including(seller:, recipient: member))
      end
    end

    describe "PUT revoke_access" do
      let(:product) { create(:product, user: seller) }
      let(:purchase) { create(:purchase, link: product, seller:) }

      it_behaves_like "authorize called for action", :put, :revoke_access do
        let(:record) { purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:request_params) { { id: purchase.external_id } }
        let(:request_format) { :json }
      end

      it "updates purchase and returns HTTP success" do
        put :revoke_access, params: { id: purchase.external_id }, as: :json

        expect(purchase.reload.is_access_revoked).to eq(true)
        expect(response).to be_successful
      end

      it "does not revoke access for another seller's purchase" do
        other_seller = create(:user)
        other_purchase = create(:purchase, link: create(:product, user: other_seller), seller: other_seller)

        put :revoke_access, params: { id: other_purchase.external_id }, as: :json

        expect(other_purchase.reload.is_access_revoked).to eq(false)
        expect(response).to have_http_status(:not_found)
      end
    end

    describe "PUT undo_revoke_access" do
      let(:product) { create(:product, user: seller) }
      let(:purchase) { create(:purchase, link: product, seller:, is_access_revoked: true) }

      it_behaves_like "authorize called for action", :put, :undo_revoke_access do
        let(:record) { purchase }
        let(:policy_klass) { Audience::PurchasePolicy }
        let(:request_params) { { id: purchase.external_id } }
        let(:request_format) { :json }
      end

      it "updates purchase and returns HTTP success" do
        put :undo_revoke_access, params: { id: purchase.external_id }, as: :json
        expect(purchase.reload.is_access_revoked).to eq(false)
        expect(response).to be_successful
      end

      it "does not restore access for another seller's purchase" do
        other_seller = create(:user)
        other_purchase = create(:purchase, link: create(:product, user: other_seller), seller: other_seller, is_access_revoked: true)

        put :undo_revoke_access, params: { id: other_purchase.external_id }, as: :json

        expect(other_purchase.reload.is_access_revoked).to eq(true)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  context "within consumer area" do
    describe "POST resend_receipt" do
      before do
        @product = create(:product)
        @purchase = create(:purchase, link: @product)
        sign_in @product.user
      end

      it "resends the receipt and returns true" do
        post :resend_receipt, params: { id: ObfuscateIds.encrypt(@purchase.id) }
        expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@purchase.id, true).on("critical")
        expect(response).to be_successful
      end

      it "does not let an anonymous request with only a purchase ID resend" do
        sign_out @product.user

        expect do
          post :resend_receipt, params: { id: @purchase.external_id }
        end.to raise_error(ActionController::RoutingError)

        expect(SendPurchaseReceiptJob.jobs.size).to eq(0)
      end

      it "lets a guest on the download page resend with its token" do
        redirect = create(:url_redirect, purchase: @purchase, link: @product)
        sign_out @product.user

        post :resend_receipt, params: { id: @purchase.external_id, download_token: redirect.token }

        expect(response).to have_http_status(:no_content)
        expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@purchase.id, true).on("critical")
      end

      it "does not accept another purchase's download token" do
        redirect = create(:url_redirect, purchase: create(:purchase))
        sign_out @product.user

        expect do
          post :resend_receipt, params: { id: @purchase.external_id, download_token: redirect.token }
        end.to raise_error(ActionController::RoutingError)

        expect(SendPurchaseReceiptJob.jobs.size).to eq(0)
      end

      it "does not let a signed-in seller resend another seller's receipt" do
        other_product = create(:product)
        other_purchase = create(:purchase, link: other_product)

        expect do
          post :resend_receipt, params: { id: other_purchase.external_id }
        end.to raise_error(ActionController::RoutingError)

        expect(SendPurchaseReceiptJob.jobs.size).to eq(0)
      end

      it "lets the signed-in buyer resend their own receipt" do
        buyer = create(:user)
        @purchase.update!(purchaser: buyer)
        sign_in buyer

        post :resend_receipt, params: { id: @purchase.external_id }

        expect(response).to have_http_status(:no_content)
      end

      it "caps authorized requests for a purchase across the day" do
        PurchaseReceiptResendThrottle::LIMIT.times do
          post :resend_receipt, params: { id: @purchase.external_id }
          expect(response).to have_http_status(:no_content)
        end
        sent = SendPurchaseReceiptJob.jobs.size

        post :resend_receipt, params: { id: @purchase.external_id }

        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["Retry-After"].to_i).to be_positive
        expect(SendPurchaseReceiptJob.jobs.size).to eq(sent)
      end

      it "keeps seller support available after a buyer reaches the limit" do
        sign_out @product.user
        redirect = create(:url_redirect, purchase: @purchase)
        PurchaseReceiptResendThrottle::LIMIT.times do
          post :resend_receipt, params: { id: @purchase.external_id, download_token: redirect.token }
          expect(response).to have_http_status(:no_content)
        end
        post :resend_receipt, params: { id: @purchase.external_id, download_token: redirect.token }
        expect(response).to have_http_status(:too_many_requests)
        expect(response.parsed_body["retry_after"]).to be_positive

        sign_in @product.user
        post :resend_receipt, params: { id: @purchase.external_id }
        expect(response).to have_http_status(:no_content)
      end

      it "keeps the original failure response if releasing the slot also fails" do
        allow(ErrorNotifier).to receive(:notify)
        allow(SendPurchaseReceiptJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError.new("unreachable"))
        allow($redis).to receive(:srem).and_raise(RedisClient::CannotConnectError.new("unreachable"))

        post :resend_receipt, params: { id: @purchase.external_id }

        expect(response).to have_http_status(:service_unavailable)
      end

      it "releases the slot after each failed enqueue" do
        allow(SendPurchaseReceiptJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError.new("unreachable"))
        allow(ErrorNotifier).to receive(:notify)
        PurchaseReceiptResendThrottle::LIMIT.times do
          post :resend_receipt, params: { id: @purchase.external_id }
          expect(response).to have_http_status(:service_unavailable)
        end

        allow(SendPurchaseReceiptJob).to receive(:perform_async).and_call_original
        post :resend_receipt, params: { id: @purchase.external_id }
        expect(response).to have_http_status(:no_content)
      end

      it "reports and answers 503 when the enqueue cannot reach Redis" do
        error = RedisClient::CannotConnectError.new("unreachable")
        allow(SendPurchaseReceiptJob).to receive(:perform_async).and_raise(error)
        expect(ErrorNotifier).to receive(:notify).with(error, purchase_id: @purchase.id)

        post :resend_receipt, params: { id: ObfuscateIds.encrypt(@purchase.id) }

        expect(response).to have_http_status(:service_unavailable)
      end

      it "still raises an unrelated error" do
        allow(SendPurchaseReceiptJob).to receive(:perform_async).and_raise(NoMethodError)

        expect do
          post :resend_receipt, params: { id: ObfuscateIds.encrypt(@purchase.id) }
        end.to raise_error(NoMethodError)
      end

      context "when the order has no successful purchases" do
        let(:purchase) { create(:failed_purchase, email: "test@example.com") }

        before do
          order = create(:order, purchases: [purchase])
          create(:charge, order:, purchases: [purchase], seller: purchase.seller)
        end

        it "404s instead of enqueueing a receipt job" do
          expect do
            post :resend_receipt, params: { id: purchase.external_id }
          end.to raise_error(ActionController::RoutingError)

          expect(SendPurchaseReceiptJob.jobs.size).to eq(0)
        end
      end

      it "applies the seller budget to resends from the web Customers page" do
        sign_in @purchase.seller
        allow(ReceiptResendThrottle).to receive(:check!).and_raise(ReceiptResendThrottle::Exceeded.new(120))

        post :resend_receipt, params: { id: ObfuscateIds.encrypt(@purchase.id) }

        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["Retry-After"]).to eq("120")
        expect(SendPurchaseReceiptJob.jobs.size).to eq(0)
      end

      it "keeps the owner's limit after switching to a different seller" do
        other_seller = create(:user)
        create(:team_membership, user: @purchase.seller, seller: other_seller, role: TeamMembership::ROLE_ADMIN)
        sign_in @purchase.seller
        cookies.encrypted[:current_seller_id] = other_seller.id
        ReceiptResendThrottle::LIMIT.times { ReceiptResendThrottle.check!(@purchase.seller_id) }

        redirect = create(:url_redirect, purchase: @purchase)
        post :resend_receipt, params: { id: @purchase.external_id, download_token: redirect.token }

        expect(response).to have_http_status(:too_many_requests)
        expect(SendPurchaseReceiptJob.jobs).to be_empty
      end

      [true, false].each do |active|
        it "counts a team admin's resend when the seller is #{active ? 'active' : 'inactive'}" do
          member = create(:user)
          create(:team_membership, user: member, seller: @purchase.seller, role: TeamMembership::ROLE_ADMIN)
          sign_in member
          cookies.encrypted[:current_seller_id] = @purchase.seller_id if active
          ReceiptResendThrottle::LIMIT.times { ReceiptResendThrottle.check!(@purchase.seller_id) }

          params = { id: @purchase.external_id }
          params[:download_token] = create(:url_redirect, purchase: @purchase).token unless active
          post(:resend_receipt, params:)

          expect(response).to have_http_status(:too_many_requests)
          expect(response.headers["Retry-After"].to_i).to be_positive
          expect(SendPurchaseReceiptJob.jobs).to be_empty
        end
      end

      describe "gift purchase" do
        before do
          @product = create(:product_with_pdf_file)
          gifter_email = "gifter@foo.com"
          giftee_email = "giftee@foo.com"
          gift = create(:gift, gifter_email:, giftee_email:, link: @product)

          @gifter_purchase = create(:purchase,
                                    link: @product,
                                    seller: @product.user,
                                    price_cents: @product.price_cents,
                                    email: gifter_email,
                                    purchase_state: "successful")
          gift.gifter_purchase = @gifter_purchase
          @gifter_purchase.is_gift_sender_purchase = true
          @gifter_purchase.save!

          @giftee_purchase = gift.giftee_purchase = create(:purchase, link: @product,
                                                                      seller: @product.user,
                                                                      email: giftee_email,
                                                                      price_cents: 0,
                                                                      total_transaction_cents: 0,
                                                                      stripe_transaction_id: nil,
                                                                      stripe_fingerprint: nil,
                                                                      is_gift_receiver_purchase: true,
                                                                      purchase_state: "gift_receiver_purchase_successful")
          @giftee_purchase.create_url_redirect!

          gift.mark_successful
          gift.save!
          sign_in @product.user
        end

        it "resends the receipt to both gifter and giftee for gift purchases" do
          post :resend_receipt, params: { id: ObfuscateIds.encrypt(@gifter_purchase.id) }
          expect(response).to be_successful

          expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@gifter_purchase.id, true).on("critical")
          expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@giftee_purchase.id, true).on("critical")
        end

        it "counts a sender receipt when the recipient enqueue fails" do
          allow(ErrorNotifier).to receive(:notify)
          allow(SendPurchaseReceiptJob).to receive(:perform_async).and_call_original
          allow(SendPurchaseReceiptJob).to receive(:perform_async).with(@giftee_purchase.id, true).and_raise(RedisClient::CannotConnectError.new("unreachable"))
          PurchaseReceiptResendThrottle::LIMIT.times do
            post :resend_receipt, params: { id: @gifter_purchase.external_id }
            expect(response).to have_http_status(:service_unavailable)
          end

          post :resend_receipt, params: { id: @gifter_purchase.external_id }
          expect(response).to have_http_status(:too_many_requests)
          expect(SendPurchaseReceiptJob.jobs.size).to eq(PurchaseReceiptResendThrottle::LIMIT)
        end

        context "when the product has stampable PDFs" do
          before do
            allow_any_instance_of(Link).to receive(:has_stampable_pdfs?).and_return(true)
          end

          it "enqueues receipt jobs on the critical queue" do
            post :resend_receipt, params: { id: ObfuscateIds.encrypt(@gifter_purchase.id) }
            expect(response).to be_successful

            expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@gifter_purchase.id, true).on("critical")
            expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(@giftee_purchase.id, true).on("critical")
          end
        end
      end
    end

    describe "POST confirm" do
      let(:chargeable) { build(:chargeable, card: StripePaymentMethodHelper.success_sca_not_required) }
      let(:purchase) { create(:purchase_in_progress, chargeable:, was_product_recommended: true, recommended_by: "discover") }
      let(:secure_confirm_id) { purchase.secure_external_id(scope: "confirm", expires_at: 1.hour.from_now) }
      before do
        allow_any_instance_of(Link).to receive(:recommendable?).and_return(true)
        purchase.process!
      end

      it "returns 404 for plain external_id" do
        expect do
          post :confirm, params: { id: purchase.external_id }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 for expired token" do
        expired_token = purchase.secure_external_id(scope: "confirm", expires_at: 1.minute.ago)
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
            id: secure_confirm_id
          }

          expect(ChargeProcessor).not_to receive(:confirm_payment_intent!)

          expect(response.parsed_body["success"]).to eq(false)
          expect(response.parsed_body["error_message"]).to eq("There is a temporary problem, please try again (your card was not charged).")
        end
      end

      context "when SCA fails" do
        it "marks purchase as failed and renders an error" do
          post :confirm, params: {
            id: secure_confirm_id,
            stripe_error: {
              code: "invalid_request_error",
              message: "We are unable to authenticate your payment method."
            }
          }

          expect(purchase.reload.purchase_state).to eq("failed")

          expect(response.parsed_body["success"]).to eq(false)
          expect(response.parsed_body["error_message"]).to eq("We are unable to authenticate your payment method.")
        end
      end

      context "when confirmation fails" do
        before do
          allow(ChargeProcessor).to receive(:confirm_payment_intent!).and_raise(ChargeProcessorUnavailableError)
        end

        it "marks purchase as failed and renders an error" do
          post :confirm, params: { id: secure_confirm_id }

          expect(purchase.reload.purchase_state).to eq("failed")

          expect(response.parsed_body["success"]).to eq(false)
          expect(response.parsed_body["error_message"]).to eq("There is a temporary problem, please try again (your card was not charged).")
        end

        it "does not delete the bundle cookie" do
          cookies["gumroad-bundle"] = "bundle cookie"

          post :confirm, params: { id: secure_confirm_id }
          cookies.update(response.cookies)

          expect(cookies["gumroad-bundle"]).to be_present
        end
      end

      context "when confirmation succeeds" do
        before do
          allow_any_instance_of(Stripe::PaymentIntent).to receive(:confirm)
        end

        it "confirms the purchase" do
          expect(purchase.reload.successful?).to eq(false)
          expect(Purchase::ConfirmService).to receive(:new).with(hash_including(purchase:)).and_call_original

          post :confirm, params: { id: secure_confirm_id }
          expect(response.parsed_body["success"]).to eq(true)

          expect(response.parsed_body).to eq(purchase.reload.purchase_response.as_json)

          expect(purchase.reload.successful?).to eq(true)
        end

        context "when pre-order purchase" do
          let(:product) { create(:product_with_files, is_in_preorder_state: true) }
          let(:preorder_product) { create(:preorder_link, link: product, release_at: 25.hours.from_now) }
          let(:purchase) { create(:purchase_in_progress, link: product, chargeable:, is_preorder_authorization: true) }

          before do
            preorder = preorder_product.build_preorder(purchase)
            preorder.save!
            # process! already created a SetupIntent; ConfirmService re-resolves it before
            # marking authorization successful. Stub so this controller example does not hit Stripe.
            allow(ChargeProcessor).to receive(:get_setup_intent)
              .and_return(instance_double(StripeSetupIntent, succeeded?: true))
          end

          it "marks pre-order authorized" do
            expect(Purchase::ConfirmService).to receive(:new).with(hash_including(purchase:)).and_call_original

            post :confirm, params: { id: secure_confirm_id }
            expect(response.parsed_body["success"]).to eq(true)

            expect(response.parsed_body).to eq(purchase.reload.purchase_response.as_json)

            expect(purchase.reload.purchase_state).to eq("preorder_authorization_successful")
            expect(purchase.preorder.state).to eq("authorization_successful")
          end
        end

        it "creates a purchase event" do
          expect do
            post :confirm, params: { id: secure_confirm_id }

            event = Event.last
            expect(event.purchase_id).to eq(purchase.id)
            expect(event.link_id).to eq(purchase.link_id)
            expect(event.event_name).to eq("purchase")
            expect(event.purchase_state).to eq("successful")
            expect(event.price_cents).to eq(purchase.price_cents)
            expect(event.was_product_recommended?).to eq(true)
          end.to change { Event.count }.by(1)
        end

        it "records one purchase event when the browser confirms twice" do
          expect do
            2.times { post :confirm, params: { id: secure_confirm_id } }
          end.to change { Event.purchase.where(purchase_id: purchase.id).count }.by(1)
          expect(response.parsed_body["success"]).to eq(true)
        end

        it "creates recommended purchase info" do
          expect do
            post :confirm, params: { id: secure_confirm_id }
            purchase.reload
            expect(purchase.recommended_purchase_info.recommendation_type).to eq("discover")
            expect(purchase.recommended_purchase_info.discover_fee_per_thousand).to eq(100)
            expect(purchase.discover_fee_per_thousand).to eq(100)
          end.to change { RecommendedPurchaseInfo.count }.by(1)
        end
      end
    end

    describe "PUT update_subscription" do
      before do
        setup_subscription
        cookies.encrypted[@subscription.cookie_key] = @subscription.external_id
      end

      let(:params) do
        {
          id: @subscription.external_id,
          price_id: @yearly_product_price.external_id,
          variants: [@new_tier.external_id],
          perceived_price_cents: @new_tier_yearly_price.price_cents,
          perceived_upgrade_price_cents: @new_tier_yearly_upgrade_cost_after_one_month,
          contact_info: {
            email: @email,
            full_name: "Jane Gumroad",
            street_address: "100 Main St",
            city: "San Francisco",
            state: "CA",
            country: "US",
            zip_code: "00000",
          },
        }
      end
      let(:recaptcha_response) { "something" }
      let(:params_new_card) do
        params.merge(StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true).merge("g-recaptcha-response" => recaptcha_response))
      end
      let(:params_existing_card) do
        params.merge(use_existing_card: true)
      end

      # Replays only the setup requests; the updater itself is stubbed.
      it "tells the updater that the buyer holds the manage cookie",
         vcr: { cassette_name: "PurchasesController/within_consumer_area/PUT_update_subscription/updates_the_variant_price_and_contact_information_associated_with_the_subscription" } do
        updater = instance_double(Subscription::UpdaterService, perform: { success: true })
        expect(Subscription::UpdaterService).to receive(:new)
          .with(hash_including(subscription: @subscription, manage_cookie_verified: true))
          .and_return(updater)

        put :update_subscription, params: params_existing_card

        expect(response.parsed_body["success"]).to eq true
      end

      it "restarts a lapsed membership at a lowered price when an earlier plan change left another original unarchived",
         vcr: { cassette_name: "PurchasesController/within_consumer_area/PUT_update_subscription/reCAPTCHA_behavior/does_not_attempt_to_verify_the_Google_reCAPTCHA_verification_if_using_an_existing_card" } do
        travel_to(@originally_subscribed_at + 4.months) do
          @subscription.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true)
          @subscription.update_current_plan!(new_variants: [@original_tier], new_price: @quarterly_product_price)
          @original_purchase.update_flag!(:is_archived_original_subscription_purchase, false, true)
          @original_tier_quarterly_price.update!(price_cents: 2_99)

          put :update_subscription, params: params_existing_card.merge(
            price_id: @quarterly_product_price.external_id,
            variants: [@original_tier.external_id],
            perceived_price_cents: 2_99,
            perceived_upgrade_price_cents: 2_99,
          )

          expect(response.parsed_body["success"]).to eq true
          expect(response.parsed_body["success_message"]).to eq "Membership restarted"
          expect(@subscription.reload.last_successful_charge.displayed_price_cents).to eq 2_99
          expect(@subscription.purchases.is_original_subscription_purchase.not_is_archived_original_subscription_purchase.sole.displayed_price_cents).to eq 2_99
        end
      end

      it "updates the variant, price, and contact information associated with the subscription" do
        travel_to(@originally_subscribed_at + 1.month) do
          put :update_subscription, params: params_new_card

          expect(response.parsed_body["success"]).to eq true
          expect(response.parsed_body["success_message"]).to eq "Your membership has been updated."

          updated_purchase = @subscription.reload.original_purchase

          expect(updated_purchase.variant_attributes).to eq [@new_tier]
          expect(updated_purchase.displayed_price_cents).to eq 20_00
          expect(updated_purchase.email).to eq @email
          expect(updated_purchase.full_name).to eq "Jane Gumroad"
          expect(updated_purchase.street_address).to eq "100 Main St"
          expect(updated_purchase.city).to eq "San Francisco"
          expect(updated_purchase.state).to eq "CA"
          expect(updated_purchase.country).to eq "United States"
          expect(updated_purchase.zip_code).to eq "00000"
        end
      end

      context "when params include custom field values" do
        it "does not change existing purchase custom fields" do
          color_field = @product.custom_fields.create!(
            name: "Favorite Color",
            required: false,
            field_type: "text",
            seller_id: @product.user.id
          )
          newsletter_field = @product.custom_fields.create!(
            name: "Subscribe to Newsletter",
            required: false,
            field_type: "checkbox",
            seller_id: @product.user.id
          )

          @subscription.original_purchase.purchase_custom_fields.create!(
            custom_field: color_field,
            name: color_field.name,
            field_type: color_field.field_type,
            value: "Blue"
          )
          @subscription.original_purchase.purchase_custom_fields.create!(
            custom_field: newsletter_field,
            name: newsletter_field.name,
            field_type: newsletter_field.field_type,
            value: "true"
          )

          travel_to(@originally_subscribed_at + 1.month) do
            put :update_subscription,
                params: params_existing_card.merge(
                  custom_fields: {
                    color_field.id.to_s => { value: "Red" },
                    newsletter_field.id.to_s => { value: "false" }
                  }
                )
          end

          updated_purchase = @subscription.reload.original_purchase

          expect(updated_purchase.purchase_custom_fields.find_by(custom_field: color_field).value).to eq("Blue")
          expect(updated_purchase.purchase_custom_fields.find_by(custom_field: newsletter_field).value).to eq(true)
        end
      end

      context "when encrypted cookie is not present" do
        before do
          cookies.encrypted[@subscription.cookie_key] = nil
        end

        it "raises ActionController::RoutingError" do
          expect do
            put :update_subscription, params: params_existing_card
          end.to raise_error(ActionController::RoutingError)
        end
      end

      describe "reCAPTCHA behavior" do
        it "does not attempt to verify the Google reCAPTCHA verification if using an existing card" do
          expect_any_instance_of(PurchasesController).not_to receive(:valid_recaptcha_response_and_hostname?)

          expect do
            travel_to(@originally_subscribed_at + 1.month) do
              put :update_subscription, params: params_existing_card
            end
          end.to change(Purchase.successful, :count)
        end

        it "verifies the Google reCAPTCHA verification if using a new card" do
          expect_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)

          expect do
            travel_to(@originally_subscribed_at + 1.month) do
              put :update_subscription, params: params_new_card
            end
          end.to change(Purchase.successful, :count)
        end

        it "accepts a pass from the card setup instead of a second CAPTCHA, but not one issued for checkout" do
          allow_any_instance_of(Subscription::UpdaterService).to receive(:perform).and_return({ success: true })
          allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
          results = %w[subscription checkout].map do |purpose|
            pass = CheckoutRecaptchaPass.issue(purpose:)
            pass.spend_card_attempt("pm_setup")
            put :update_subscription, params: params_existing_card.except(:use_existing_card).merge(stripe_payment_method_id: "pm_setup", checkout_recaptcha_pass: pass.token)
            response.parsed_body["success"]
          end

          expect(results).to eq([true, false])
        end

        it "does not accept a pass for a change that keeps the saved card on a page opened with a manage session",
           vcr: { cassette_name: "PurchasesController/within_consumer_area/PUT_update_subscription/reCAPTCHA_behavior/does_not_attempt_to_verify_the_Google_reCAPTCHA_verification_if_using_an_existing_card" } do
          allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
          expect(Subscription::UpdaterService).not_to receive(:new)
          pass = CheckoutRecaptchaPass.issue(purpose: CheckoutRecaptchaPass::SUBSCRIPTION)
          pass.spend_card_attempt("pm_setup")

          [{ stripe_payment_method_id: "pm_setup" }, { stripe_error: { type: "card_error", code: "card_declined", message: "Declined" } }].each do |card|
            put :update_subscription, params: params_existing_card.merge(card).merge(manage_session: "signed", checkout_recaptcha_pass: pass.token)

            expect(response.parsed_body).to include("success" => false, "recaptcha_required" => true)
          end
        end

        it "verifies the Google reCAPTCHA before saving a new card even when nothing is due",
           vcr: { cassette_name: "PurchasesController/within_consumer_area/PUT_update_subscription/reCAPTCHA_behavior/does_not_attempt_to_verify_the_Google_reCAPTCHA_verification_if_using_an_existing_card" } do
          expect_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
          expect(Subscription::UpdaterService).not_to receive(:new)

          put :update_subscription, params: params.merge(stripe_payment_method_id: "pm_new", perceived_upgrade_price_cents: 0)

          expect(response.parsed_body["success"]).to eq false
        end

        it "verifies the Google reCAPTCHA when the request says it is not using the existing card",
           vcr: { cassette_name: "PurchasesController/within_consumer_area/PUT_update_subscription/reCAPTCHA_behavior/does_not_attempt_to_verify_the_Google_reCAPTCHA_verification_if_using_an_existing_card" } do
          allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
          expect(Subscription::UpdaterService).not_to receive(:new)

          ["false", { "a" => "1" }, ["1"]].each do |use_existing_card|
            put :update_subscription, params: params.merge(stripe_payment_method_id: "pm_new", use_existing_card:)

            expect(response.parsed_body["success"]).to eq false
          end
        end

        it "saves a new card with nothing due once the Google reCAPTCHA passes",
           vcr: { cassette_name: "PurchasesController/within_consumer_area/PUT_update_subscription/reCAPTCHA_behavior/does_not_attempt_to_verify_the_Google_reCAPTCHA_verification_if_using_an_existing_card" } do
          expect_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)
          expect(Subscription::UpdaterService).to receive(:new)
            .with(hash_including(params: hash_including("stripe_payment_method_id" => "pm_new")))
            .and_return(instance_double(Subscription::UpdaterService, perform: { success: true }))

          put :update_subscription, params: params.merge(stripe_payment_method_id: "pm_new", perceived_upgrade_price_cents: 0)

          expect(response.parsed_body["success"]).to eq true
        end

        describe "logging the outcome for a new card",
                 vcr: { cassette_name: "PurchasesController/within_consumer_area/PUT_update_subscription/reCAPTCHA_behavior/does_not_attempt_to_verify_the_Google_reCAPTCHA_verification_if_using_an_existing_card" } do
          let(:logged) { [] }
          let(:new_card_params) { params.merge(stripe_payment_method_id: "pm_new", perceived_upgrade_price_cents: 0) }

          before do
            allow(Rails.logger).to receive(:info) { |message| logged << message if message.to_s.start_with?("[new_card_recaptcha]") }
          end

          def stub_updater(success:, &block)
            updater = instance_double(Subscription::UpdaterService)
            allow(updater).to receive(:perform) do
              block&.call
              { success: }
            end
            allow(Subscription::UpdaterService).to receive(:new).and_return(updater)
          end

          def save_new_card
            Subscription.where(id: @subscription.id).update_all(credit_card_id: @subscription.credit_card_id.to_i + 1)
          end

          def expected_line(outcome)
            "[new_card_recaptcha] action=update_subscription id=#{@subscription.external_id} #{outcome}"
          end

          it "logs an accepted CAPTCHA and a saved card" do
            allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)
            stub_updater(success: true) { save_new_card }

            put :update_subscription, params: new_card_params

            expect(logged).to eq [expected_line("recaptcha=accepted card_saved=true success=true")]
          end

          it "logs that the card was not saved when the update fails" do
            allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)
            stub_updater(success: false)

            put :update_subscription, params: new_card_params

            expect(logged).to eq [expected_line("recaptcha=accepted card_saved=false success=false")]
          end

          it "logs a saved card when the update keeps it but does not succeed" do
            allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)
            stub_updater(success: false) { save_new_card }

            put :update_subscription, params: new_card_params

            expect(logged).to eq [expected_line("recaptcha=accepted card_saved=true success=false")]
          end

          it "logs a refused CAPTCHA" do
            allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

            put :update_subscription, params: new_card_params

            expect(logged).to eq [expected_line("recaptcha=refused card_saved=false success=false")]
          end

          it "logs a card covered by the pass from the card setup, and a pass that is already used" do
            stub_updater(success: true) { save_new_card }
            pass = CheckoutRecaptchaPass.issue(purpose: CheckoutRecaptchaPass::SUBSCRIPTION)
            pass.spend_card_attempt("pm_new")

            2.times { put :update_subscription, params: new_card_params.merge(checkout_recaptcha_pass: pass.token) }

            expect(logged).to eq [
              expected_line("recaptcha=pass card_saved=true success=true"),
              expected_line("recaptcha=pass_refused card_saved=false success=false"),
            ]
          end

          it "logs nothing when the buyer keeps the existing card" do
            stub_updater(success: true)

            put :update_subscription, params: params_existing_card

            expect(logged).to be_empty
          end
        end

        it "does not allow the purchase to proceed if reCAPTCHA verification fails" do
          expect_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)

          expect do
            travel_to(@originally_subscribed_at + 1.month) do
              put :update_subscription, params: params_new_card
            end
          end.not_to change(Purchase.successful, :count)

          expect(response).to be_successful
          expect(response.parsed_body["success"]).to eq false
          expect(response.parsed_body["error_message"]).to eq ValidateRecaptcha::CAPTCHA_FAILURE_MESSAGE
        end
      end
    end

    describe "POST charge_preorder" do
      let(:preorder) { create(:preorder, state: "authorization_successful") }
      let(:card_params) { { id: preorder.external_id, stripe_payment_method_id: "pm_new" } }

      before do
        allow_any_instance_of(Preorder).to receive(:charge!).and_return(nil)
      end

      it "does not save a submitted card when the buyer keeps the existing one, since that skips reCAPTCHA" do
        expect_any_instance_of(PurchasesController).not_to receive(:valid_recaptcha_response_and_hostname?)
        expect(CreditCard).not_to receive(:create)

        post :charge_preorder, params: card_params.merge(use_existing_card: true)
      end

      it "verifies reCAPTCHA before saving a new card" do
        expect_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
        expect(CreditCard).not_to receive(:create)

        post :charge_preorder, params: card_params

        expect(response.parsed_body["success"]).to eq false
      end

      it "does not accept a pass issued for a membership" do
        allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
        expect(CreditCard).not_to receive(:create)
        pass = CheckoutRecaptchaPass.issue(purpose: CheckoutRecaptchaPass::SUBSCRIPTION)
        pass.spend_card_attempt("pm_new")

        post :charge_preorder, params: card_params.merge(checkout_recaptcha_pass: pass.token)

        expect(response.parsed_body["success"]).to eq false
      end

      it "logs the CAPTCHA result and whether the new card was saved" do
        logged = []
        allow(Rails.logger).to receive(:info) { |message| logged << message if message.to_s.start_with?("[new_card_recaptcha]") }
        allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(true)
        allow(CardParamsHelper).to receive(:build_chargeable).and_return(double)
        allow(CreditCard).to receive(:create).and_return(CreditCard.new)
        allow_any_instance_of(Preorder).to receive(:credit_card=)

        post :charge_preorder, params: card_params

        expect(logged).to eq ["[new_card_recaptcha] action=charge_preorder id=#{preorder.external_id} recaptcha=accepted card_saved=true success=false"]
      end
    end

    describe "subscribe" do
      it "404s on bad subscribe" do
        expect { get :subscribe, params: { id: "notreal" } }.to raise_error(ActionController::RoutingError)
        expect { post :subscribe, params: { id: "notreal" } }.to raise_error(ActionController::RoutingError)
      end

      it "does not change can_contact on GET and renders a confirmation page" do
        purchase = create(:purchase, can_contact: false)
        get :subscribe, params: { id: purchase.external_id }
        expect(response).to be_successful
        expect(purchase.reload.can_contact).to eq false
      end

      it "only sets can_contact to true" do
        purchase = create(:purchase, can_contact: false)
        post :subscribe, params: { id: purchase.external_id }
        expect(response).to be_successful
        expect(purchase.reload.can_contact).to eq true

        purchase2 = create(:purchase, can_contact: true)
        post :subscribe, params: { id: purchase2.external_id }
        expect(response).to be_successful
        expect(purchase2.reload.can_contact).to eq true
      end

      it "sets can_contact to true for all purchases" do
        purchase = create(:purchase, can_contact: true)
        purchase2 = create(:purchase, seller_id: purchase.seller.id, link: create(:product, user: purchase.seller), email: purchase.email, can_contact: true)
        post :subscribe, params: { id: purchase.external_id }
        expect(response).to be_successful
        expect(purchase.reload.can_contact).to eq true
        expect(purchase2.reload.can_contact).to eq true
      end

      it "puts a re-subscribed member back into the seller's audience" do
        seller = create(:user)
        product = create(:membership_product, user: seller)
        purchase = create(:membership_purchase, link: product, seller:)
        purchase.unsubscribe_buyer
        expect(AudienceMember.find_by(email: purchase.email, seller_id: seller.id)).to be_nil

        post :subscribe, params: { id: purchase.external_id }

        expect(response).to be_successful
        member = AudienceMember.find_by(email: purchase.email, seller_id: seller.id)
        expect(member.details["purchases"].map { _1["id"] }).to eq([purchase.id])
      end

      it "clears can_contact_reason so a later restore cannot read a stale buyer unsubscribe" do
        purchase = create(:purchase, can_contact: true)
        purchase.unsubscribe_buyer
        expect(purchase.reload.can_contact_reason).to eq(Purchase::CAN_CONTACT_REASON_BUYER_UNSUBSCRIBE)

        post :subscribe, params: { id: purchase.external_id }

        expect(response).to be_successful
        expect(purchase.reload.can_contact).to eq true
        expect(purchase.can_contact_reason).to be_nil
      end

      it "keeps re-subscribing the remaining purchases when one fails validation" do
        purchase = create(:purchase, can_contact: false)
        invalid = create(:purchase, seller_id: purchase.seller.id, link: create(:product, user: purchase.seller), email: purchase.email, can_contact: false)
        allow_any_instance_of(Purchase).to receive(:update!).and_wrap_original do |method, *args|
          raise ActiveRecord::RecordInvalid, method.receiver if method.receiver.id == invalid.id
          method.call(*args)
        end

        post :subscribe, params: { id: purchase.external_id }

        expect(response).to be_successful
        expect(purchase.reload.can_contact).to eq true
        expect(invalid.reload.can_contact).to eq true
      end
    end

    describe "unsubscribe" do
      it "404s on bad unsubscribe" do
        expect { get :unsubscribe, params: { id: "notreal" } }.to raise_error(ActionController::RoutingError)
      end

      it "404s when secure_external_id is invalid and confirmation_text is present" do
        expect do
          get :unsubscribe, params: { id: "invalid_token", confirmation_text: "bot@example.com" }
        end.to raise_error(ActionController::RoutingError)
      end

      context "with secure_external_id" do
        it "sets can_contact to false for all purchases from same seller and email" do
          purchase = create(:purchase, can_contact: true)
          purchase2 = create(:purchase, seller_id: purchase.seller.id, link: create(:product, user: purchase.seller), email: purchase.email, can_contact: true)
          secure_id = purchase.secure_external_id(scope: "unsubscribe")
          get :unsubscribe, params: { id: secure_id }
          expect(response).to be_successful
          expect(purchase.reload.can_contact).to eq false
          expect(purchase2.reload.can_contact).to eq false
        end

        context "with confirmation_text from secure_redirect_controller" do
          it "handles correct confirmation_text" do
            purchase = create(:purchase, can_contact: true, email: "test@example.com")
            secure_id = purchase.secure_external_id(scope: "unsubscribe")
            get :unsubscribe, params: { id: secure_id, confirmation_text: "test@example.com" }
            expect(response).to be_successful
            expect(purchase.reload.can_contact).to eq false
          end

          it "handles incorrect confirmation_text by checking charge ID" do
            charge = create(:charge)
            purchase = create(:purchase, can_contact: true, email: "test@example.com", charge:)
            secure_id = purchase.secure_external_id(scope: "unsubscribe")

            # This simulates the case where the secure_id corresponds to a charge ID rather than purchase ID
            allow(Purchase).to receive(:find_by_secure_external_id).and_return(purchase)

            # Create another purchase with same charge ID but different email
            other_purchase = create(:purchase, can_contact: true, email: "other@example.com")
            allow(Purchase).to receive(:find_by).with(id: charge.id).and_return(other_purchase)

            get :unsubscribe, params: { id: secure_id, confirmation_text: "other@example.com" }
            expect(response).to be_successful
            expect(other_purchase.reload.can_contact).to eq false
          end

          it "redirects to root path when confirmation_text doesn't match any associated email" do
            purchase = create(:purchase, can_contact: true, email: "test@example.com", charge: create(:charge))
            secure_id = purchase.secure_external_id(scope: "unsubscribe")

            get :unsubscribe, params: { id: secure_id, confirmation_text: "wrong@example.com" }
            expect(response).to redirect_to(root_path)
          end

          it "redirects to root path when confirmation_text doesn't match and purchase has no charge" do
            purchase = create(:purchase, can_contact: true, email: "test@example.com", charge: nil)
            secure_id = purchase.secure_external_id(scope: "unsubscribe")

            get :unsubscribe, params: { id: secure_id, confirmation_text: "wrong@example.com" }
            expect(response).to redirect_to(root_path)
          end
        end
      end

      context "with legacy external_id" do
        context "when purchase exists" do
          it "redirects to secure redirect page for confirmation" do
            purchase = create(:purchase, can_contact: true, email: "test@example.com")
            get :unsubscribe, params: { id: purchase.external_id }

            expect(response).to be_redirect
            expect(response.location).to start_with(secure_url_redirect_url)
            expect(response.location).to include("encrypted_payload")
            expect(response.location).to include("message=Please+enter+your+email+address+to+unsubscribe")
            expect(response.location).to include("field_name=Email+address")
            expect(response.location).to include("error_message=Email+address+does+not+match")
          end

          it "includes correct destination URL in redirect params" do
            purchase = create(:purchase, can_contact: true, email: "test@example.com")
            allow(SecureEncryptService).to receive(:encrypt).and_call_original

            get :unsubscribe, params: { id: purchase.external_id }

            expect(SecureEncryptService).to have_received(:encrypt).once
            # Verify that the encrypted payload contains the expected data
            encrypted_payload = URI.decode_www_form(URI.parse(response.location).query).to_h["encrypted_payload"]
            decrypted_payload = JSON.parse(SecureEncryptService.decrypt(encrypted_payload))
            expect(decrypted_payload["destination"]).to match(%r{/purchases/.*unsubscribe})
            expect(decrypted_payload["confirmation_texts"]).to include(purchase.email)
            expect(decrypted_payload["send_confirmation_text"]).to be(true)
          end

          it "includes encrypted purchase email for confirmation" do
            purchase = create(:purchase, can_contact: true, email: "test@example.com")
            allow(SecureEncryptService).to receive(:encrypt).and_call_original

            get :unsubscribe, params: { id: purchase.external_id }

            expect(SecureEncryptService).to have_received(:encrypt).once
            # Verify that the encrypted payload contains the expected data
            encrypted_payload = URI.decode_www_form(URI.parse(response.location).query).to_h["encrypted_payload"]
            decrypted_payload = JSON.parse(SecureEncryptService.decrypt(encrypted_payload))
            expect(decrypted_payload["confirmation_texts"]).to include(purchase.email)
          end
        end

        context "when charge exists with multiple successful purchases" do
          it "collects all emails from charge's successful purchases" do
            seller = create(:user)
            product = create(:product, user: seller)
            charge = create(:charge, seller: seller)
            create(:purchase, link: product, seller: seller, email: "buyer1@example.com", charge: charge, purchase_state: "successful")
            create(:purchase, link: product, seller: seller, email: "buyer2@example.com", charge: charge, purchase_state: "successful")

            allow(SecureEncryptService).to receive(:encrypt).and_call_original

            get :unsubscribe, params: { id: charge.external_id }

            expect(SecureEncryptService).to have_received(:encrypt).once
            # Verify that the encrypted payload contains all emails
            encrypted_payload = URI.decode_www_form(URI.parse(response.location).query).to_h["encrypted_payload"]
            decrypted_payload = JSON.parse(SecureEncryptService.decrypt(encrypted_payload))
            expect(decrypted_payload["confirmation_texts"]).to include("buyer1@example.com")
            expect(decrypted_payload["confirmation_texts"]).to include("buyer2@example.com")
          end

          it "handles case where charge external_id is used but purchase also exists" do
            seller = create(:user)
            product = create(:product, user: seller)
            charge = create(:charge, seller: seller)
            purchase = create(:purchase, link: product, seller: seller, email: "buyer@example.com", charge: charge, purchase_state: "successful")

            # Create a purchase with the same external_id as the charge (the bug scenario)
            allow(Purchase).to receive(:find_by_external_id).with(charge.external_id).and_return(purchase)
            allow(Charge).to receive(:find_by_external_id).with(charge.external_id).and_return(charge)

            allow(SecureEncryptService).to receive(:encrypt).and_call_original

            get :unsubscribe, params: { id: charge.external_id }

            expect(SecureEncryptService).to have_received(:encrypt).once
            # Verify that the encrypted payload contains the email
            encrypted_payload = URI.decode_www_form(URI.parse(response.location).query).to_h["encrypted_payload"]
            decrypted_payload = JSON.parse(SecureEncryptService.decrypt(encrypted_payload))
            expect(decrypted_payload["confirmation_texts"]).to include("buyer@example.com")
          end

          it "redirects to secure redirect when no purchase found but charge exists" do
            seller = create(:user)
            product = create(:product, user: seller)
            charge = create(:charge, seller: seller)
            create(:purchase, link: product, seller: seller, email: "buyer@example.com", charge: charge, purchase_state: "successful")

            allow(Purchase).to receive(:find_by_external_id).with(charge.external_id).and_return(nil)
            allow(Charge).to receive(:find_by_external_id).with(charge.external_id).and_return(charge)

            get :unsubscribe, params: { id: charge.external_id }

            expect(response).to be_redirect
            expect(response.location).to start_with(secure_url_redirect_url)
          end
        end

        context "when neither purchase nor charge exists" do
          it "returns 404 error" do
            expect do
              get :unsubscribe, params: { id: "invalid_id" }
            end.to raise_error(ActionController::RoutingError)
          end
        end
      end
    end

    describe "GET confirm_receipt_email" do
      let(:purchase) { create(:purchase) }

      it "renders the confirm_receipt_email template" do
        get :confirm_receipt_email, params: { id: purchase.external_id }
        expect(response).to be_successful
        expect(assigns(:purchase)).to eq(purchase)
        expect(controller.send(:page_title)).to eq("Confirm Email")
        expect(assigns(:hide_layouts)).to be(true)
        expect(response.body).to include("the email address used to purchase this product")
      end

      context "when the purchase is a gift receiver purchase" do
        let(:purchase) { create(:purchase, is_gift_receiver_purchase: true) }

        it "asks for the email the gift was sent to" do
          get :confirm_receipt_email, params: { id: purchase.external_id }
          expect(response.body).to include("the email address this gift was sent to")
          expect(response.body).not_to include("the email address used to purchase this product")
        end
      end
    end



    describe "GET receipt" do
      let(:purchase) { create(:purchase, email: "test@example.com") }

      context "when email is not verified" do
        it "redirects to confirm_receipt_email page" do
          get :receipt, params: { id: purchase.external_id }
          expect(response).to redirect_to(confirm_receipt_email_purchase_path(purchase.external_id))
        end

        it "shows receipt when correct email is provided" do
          get :receipt, params: { id: purchase.external_id, email: "test@example.com" }
          expect(response).to be_successful
          expect(response.body).to match("Generate invoice")
        end

        it "inlines the email stylesheet but never requests one on an internal address", :skip_ssrf_stub do
          internal_stylesheet = stub_request(:get, "http://10.0.0.5:81/probe.css").to_return(status: 200, body: ".footer { border-color: #c0ffee; }")
          allow(ViteRuby.instance.manifest).to receive(:resolve_entries).and_wrap_original do |original, *names, **options|
            original.call(*names, **options).tap { _1[:stylesheets] += ["http://10.0.0.5:81/probe.css"] if names == ["email"] }
          end

          get :receipt, params: { id: purchase.external_id, email: "test@example.com" }

          expect(response).to be_successful
          footer_style = Nokogiri::HTML(response.body).at_css(".email > .footer")["style"]
          expect(footer_style).to include("max-width: 600px")
          expect(footer_style).not_to include("#c0ffee")
          expect(internal_stylesheet).not_to have_been_requested
        end

        it "redirects back to confirm_receipt_email when incorrect email is provided" do
          get :receipt, params: { id: purchase.external_id, email: "wrong@example.com" }
          expect(response).to redirect_to(confirm_receipt_email_purchase_path(purchase.external_id))
          expect(flash[:alert]).to eq("Wrong email. Please try again.")
        end

        it "is case insensitive when comparing emails" do
          get :receipt, params: { id: purchase.external_id, email: "TEST@example.com" }
          expect(response).to be_successful
        end

        it "trims whitespace from email input" do
          get :receipt, params: { id: purchase.external_id, email: " test@example.com " }
          expect(response).to be_successful
        end
      end

      context "when a test purchase is an empty bundle" do
        let(:product) { create(:product, :bundle, name: "Receipt sample bundle") }
        let(:purchase) { create(:test_purchase, link: product, email: "buyer@example.com") }

        before do
          product.bundle_products.each(&:mark_deleted!)
          order = create(:order, purchases: [purchase])
          create(:charge, order:, purchases: [purchase], seller: purchase.seller)
          purchase.create_artifacts_and_send_receipt!
        end

        it "renders the purchased bundle instead of dropping the only receipt item" do
          expect(purchase.reload.purchase_state).to eq("test_successful")
          expect(purchase.charge.successful_purchases).to include(purchase)
          expect(purchase.product_purchases).to be_empty

          get :receipt, params: { id: purchase.external_id, email: purchase.email }

          expect(response).to be_successful
          expect(response.body).to include("Receipt sample bundle")
          # No live members to open, so hide View content rather than link to an empty download page.
          expect(response.body).not_to include("View content")
        end

        it "does not reveal the bundle when the email does not match" do
          expect(CustomerMailer).not_to receive(:receipt)

          get :receipt, params: { id: purchase.external_id, email: "wrong@example.com" }

          expect(response).to redirect_to(confirm_receipt_email_purchase_path(purchase.external_id))
          expect(response.body).not_to include("Receipt sample bundle")
        end

        it "requires email verification when no email is provided" do
          expect(CustomerMailer).not_to receive(:receipt)

          get :receipt, params: { id: purchase.external_id }

          expect(response).to redirect_to(confirm_receipt_email_purchase_path(purchase.external_id))
        end
      end

      context "when the purchase is one of a charge's two split receipts" do
        let(:seller) { create(:named_seller) }
        let(:purchase) { create(:purchase, link: create(:product, user: seller, name: "Paid edition"), seller:, email: "test@example.com") }
        let(:purchase_two) { create(:purchase, link: create(:product, user: seller, name: "Free edition"), seller:, email: "test@example.com") }

        # Only the item cards: "More from this creator" can recommend the other product, and a lone
        # recommendation is a product row too.
        def receipt_item_names
          Nokogiri::HTML(response.body).css(".card:not(.recommendation) table.product h4").map { _1.text.squish }
        end

        before do
          order = create(:order, purchases: [purchase, purchase_two])
          create(:charge, order:, purchases: [purchase, purchase_two], seller:)
          create(:customer_email_info, purchase:, email_name: SendgridEventInfo::RECEIPT_MAILER_METHOD)
        end

        it "shows every item in the order" do
          get :receipt, params: { id: purchase.external_id, email: "test@example.com" }

          expect(response).to be_successful
          expect(receipt_item_names).to eq(["Paid edition", "Free edition"])
          expect(response.body).not_to include("View every item in this order")
        end

        it "shows only this purchase when the items went to different buyer emails" do
          purchase_two.update!(email: "another-buyer@example.com")

          get :receipt, params: { id: purchase.external_id, email: "test@example.com" }

          expect(response).to be_successful
          expect(receipt_item_names).to eq(["Paid edition"])
        end

        it "does not show the order through another purchase on the charge with a different email" do
          failed_purchase = create(:failed_purchase, link: create(:product, user: seller, name: "Declined edition"), seller:, email: "another-buyer@example.com")
          failed_purchase.update!(charge: purchase.charge, order: purchase.charge.order)

          get :receipt, params: { id: failed_purchase.external_id, email: "another-buyer@example.com" }

          expect(receipt_item_names).to eq(["Declined edition"])
        end
      end

      context "when a three-item charge has an item for another buyer email" do
        let(:seller) { create(:named_seller) }
        let(:purchase) { create(:purchase, link: create(:product, user: seller, name: "Paid edition"), seller:, email: "test@example.com") }
        let(:purchase_two) { create(:purchase, link: create(:product, user: seller, name: "Free edition"), seller:, email: "test@example.com") }
        let(:other_buyer_purchase) { create(:purchase, link: create(:product, user: seller, name: "Other edition"), seller:, email: "another-buyer@example.com") }

        before do
          purchases = [purchase, purchase_two, other_buyer_purchase]
          create(:charge, order: create(:order, purchases:), purchases:, seller:)
        end

        it "shows only this purchase" do
          get :receipt, params: { id: purchase.external_id, email: "test@example.com" }

          expect(response).to be_successful
          expect(Nokogiri::HTML(response.body).css(".card:not(.recommendation) table.product h4").map { _1.text.squish }).to eq(["Paid edition"])
        end
      end

      context "when the purchase was transferred to another account" do
        let(:new_owner) { create(:user) }
        let(:purchase) { create(:purchase, email: new_owner.email, purchaser: new_owner, library_transferred_at: Time.current.iso8601) }

        it "asks for a login even with the right email" do
          get :receipt, params: { id: purchase.external_id, email: new_owner.email }

          expect(response).to redirect_to(login_url(next: receipt_purchase_path(purchase.external_id, email: new_owner.email), host: DOMAIN, protocol: PROTOCOL))
        end

        it "refuses the previous owner's account" do
          sign_in create(:user)
          get :receipt, params: { id: purchase.external_id, email: new_owner.email }

          expect(response).to redirect_to(confirm_receipt_email_purchase_path(purchase.external_id))
          expect(flash[:alert]).to eq("This product was transferred to another account. Please log in to that account to use it.")
        end

        it "opens for the new owner" do
          sign_in new_owner
          get :receipt, params: { id: purchase.external_id, email: new_owner.email }

          expect(response).to be_successful
        end

        it "opens for the seller" do
          sign_in purchase.seller
          get :receipt, params: { id: purchase.external_id, email: new_owner.email }

          expect(response).to be_successful
        end
      end

      context "when the purchase's charge has no successful items but the order has another seller's" do
        let(:purchase) { create(:failed_purchase, link: create(:product, name: "Declined edition"), email: "test@example.com") }

        before do
          other_purchase = create(:purchase, email: "test@example.com")
          order = create(:order, purchases: [purchase, other_purchase])
          create(:charge, order:, purchases: [purchase], seller: purchase.seller)
          create(:charge, order:, purchases: [other_purchase], seller: other_purchase.seller)
        end

        it "shows this purchase" do
          get :receipt, params: { id: purchase.external_id, email: "test@example.com" }

          expect(response).to be_successful
          expect(Nokogiri::HTML(response.body).css(".card:not(.recommendation) table.product h4").map { _1.text.squish }).to eq(["Declined edition"])
        end
      end

      context "when the order has no successful purchases" do
        # A charge-backed purchase promotes the receipt's chargeable to its Order;
        # when that Order has no successful purchase, the orderable has no email and
        # the receipt used to 500 (gumroad-private#483 / Sentry GUMROAD-4D).
        let(:purchase) { create(:failed_purchase, email: "test@example.com") }

        before do
          order = create(:order, purchases: [purchase])
          create(:charge, order:, purchases: [purchase], seller: purchase.seller)
        end

        it "404s instead of raising NoMethodError" do
          expect do
            get :receipt, params: { id: purchase.external_id, email: "test@example.com" }
          end.to raise_error(ActionController::RoutingError)
        end
      end

      context "when user is logged in as purchaser" do
        let(:user) { create(:user) }
        let(:purchase) { create(:purchase, email: "test@example.com", purchaser: user) }

        before do
          sign_in user
        end

        it "shows the receipt for the purchase" do
          get :receipt, params: { id: purchase.external_id }
          expect(response).to be_successful
          expect(response.body).to match("Generate invoice")
        end

        it "404s for an invalid id" do
          expect do
            get :receipt, params: { id: "1234" }
          end.to raise_error(ActionController::RoutingError)
        end

        it "adds X-Robots-Tag response header to avoid page indexing" do
          get :receipt, params: { id: purchase.external_id }
          expect(response).to be_successful
          expect(response.headers["X-Robots-Tag"]).to eq("noindex")
        end

        it "calls CustomerMailer with correct args" do
          expect(CustomerMailer).to receive(:receipt).with(purchase.id, for_email: false, single_purchase: true).and_call_original
          get :receipt, params: { id: purchase.external_id }
          expect(response).to be_successful
        end
      end

      context "when user is the purchaser" do
        let(:user) { create(:user) }
        let(:purchase) { create(:purchase, email: "test@example.com", purchaser: user) }

        before do
          sign_in user
        end

        it "renders the receipt without requiring email verification" do
          get :receipt, params: { id: purchase.external_id }
          expect(response).to be_successful
        end
      end

      context "when user is a team member" do
        let(:team_member) { create(:user) }
        let(:purchase) { create(:purchase, email: "test@example.com") }

        before do
          team_member.update!(is_team_member: true)
          sign_in team_member
        end

        it "renders the receipt without requiring email verification" do
          get :receipt, params: { id: purchase.external_id }
          expect(response).to be_successful
          expect(response.body).to match("Generate invoice")
        end
      end

      describe "View content button" do
        let(:purchase) { create(:purchase, email: "test@example.com") }

        before do
          purchase.create_url_redirect
        end

        it "renders View content button in English" do
          get :receipt, params: { id: purchase.external_id, email: purchase.email }
          expect(response).to be_successful
          expect(response.body).to have_text("View content")
        end
      end
    end
  end
end

describe PurchasesController, "UTC sales export boundaries" do
  [false, true].each do |force_async|
    it "includes the final UTC second in #{force_async ? 'emailed' : 'downloaded'} exports" do
      create(:merchant_account, user: nil) unless MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)
      seller = create(:named_seller, timezone: "Tokyo", created_at: Time.utc(2025, 1, 1))
      product = create(:product, user: seller)
      penultimate_second = create(:purchase, link: product, email: "first@example.com", created_at: Time.utc(2026, 1, 31, 23, 59, 58))
      final_second = create(:purchase, link: product, email: "last@example.com", created_at: Time.utc(2026, 1, 31, 23, 59, 59))
      next_day = create(:purchase, link: product, email: "next@example.com", created_at: Time.utc(2026, 2, 1))
      index_model_records(Purchase)
      sign_in seller

      get :export
      expect(response.body).to include(penultimate_second.external_id, final_second.external_id, next_day.external_id)

      export_params = { start_time: "2026-01-31", end_time: "2026-01-31" }
      export_params[:force_async] = true if force_async
      Sidekiq::Testing.inline! do
        get :export, params: export_params
      end

      csv = if force_async
        expect(response).to redirect_to(customers_path)
        email = ActionMailer::Base.deliveries.last
        expect(email.to).to eq([seller.email])
        email.attachments["sales_data.csv"].decoded
      else
        expect(response).to have_http_status(:ok)
        response.body
      end
      expect(csv).to include(penultimate_second.external_id, final_second.external_id)
      expect(csv).not_to include(next_day.external_id)
      expect(CSV.parse(csv).size).to eq(4)
    end
  end
end
