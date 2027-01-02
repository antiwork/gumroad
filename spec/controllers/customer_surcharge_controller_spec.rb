# frozen_string_literal: true

require "spec_helper"

describe CustomerSurchargeController, :vcr do
  include ManageSubscriptionHelpers
  include CurrencyHelper

  def expected_surcharge_response(**overrides)
    expected = {
      buyer_currency_quote: nil,
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal: 0,
    }.merge(overrides)
    expected[:charge_canonical_total_cents] = expected[:subtotal] + expected[:tax_cents] + expected[:shipping_rate_cents]
    expected.as_json
  end

  before do
    @user = create(:user)
    @product = create(:product, user: @user)
    @physical_product = create(:physical_product, user: @user)
    country_code = Compliance::Countries::USA.alpha2
    @physical_product.shipping_destinations << create(:shipping_destination, country_code:, one_item_rate_cents: 20)
    @zip_tax_rate = create(:zip_tax_rate, combined_rate: 0.1, zip_code: nil, state: "CA")
  end

  def listed_payment_method_list_token(*products, rate:)
    Checkout::PaymentMethodListToken.issue(
      payment_method_types: ["card"],
      sellers: products.map(&:user).uniq,
      direct_listed_currency: products.first.price_currency_type,
      direct_listed_currency_rate: rate
    )
  end

  def taxjar_result(price_cents:, tax_cents:)
    SalesTaxCalculation.new(price_cents:, tax_cents:, zip_tax_rate: nil, used_taxjar: true, gumroad_is_mpf: true)
  end

  it "responds with 400 when products is a string instead of an array" do
    post "calculate_all", params: { products: "not-an-array" }, as: :json
    expect(response).to have_http_status(:bad_request)
  end

  it "responds with 400 when products is an array of strings instead of product hashes" do
    post "calculate_all", params: { products: [@product.unique_permalink] }, as: :json
    expect(response).to have_http_status(:bad_request)
  end

  it "does not quote a deleted product" do
    @product.update!(deleted_at: Time.current)

    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }] }, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("subtotal" => 0, "buyer_currency_quote" => nil)
  end

  it "returns 0 if price input is invalid" do
    post "calculate_all", params: { products: [{ permalink: @physical_product.unique_permalink, price: "invalid", quantity: 1 }] }, as: :json
    expect(response.parsed_body).to include(expected_surcharge_response)
  end

  it "responds with 503 rather than quoting a surcharge priced off a substituted rate" do
    allow(controller).to receive(:get_rate).and_raise(CurrencyHelper::RateUnavailable.new("EUR"))

    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }] }, as: :json

    expect(response).to have_http_status(:service_unavailable)
  end

  it "returns the correct non-zero tax value when buyer location is EU and no VAT ID is provided" do
    create(:zip_tax_rate, combined_rate: 0.19, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)

    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }], postal_code: 10115, country: "DE" }, as: :json
    expect(response.parsed_body).to include(expected_surcharge_response(has_vat_id_input: true, tax_cents: 19, subtotal: 100))
  end

  it "returns the correct tax value and an invalid VAT ID status when buyer location is EU and the VAT ID provided is invalid" do
    create(:zip_tax_rate, combined_rate: 0.19, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)

    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }], postal_code: 10115, country: "DE", vat_id: "DE123" }, as: :json

    expect(response.parsed_body).to include(expected_surcharge_response(has_vat_id_input: true, tax_cents: 19, subtotal: 100))
  end

  it "returns the correct tax value when buyer location is British Columbia Canada" do
    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1, recommended_by: "discover" }], postal_code: "V6B 2L3", country: "CA", state: "BC" }, as: :json

    expect(response.parsed_body).to include(expected_surcharge_response(tax_cents: 12, subtotal: 100))
  end

  it "offers only USD until every seller is in the buyer-currency charging rollout" do
    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }] }, as: :json

    expected_currencies = [{ "code" => Currency::USD, "label" => "$ (US Dollars)" }]
    expect(response.parsed_body.fetch("available_buyer_currencies")).to eq(expected_currencies)
  end

  it "returns tax as 0 when buyer location is EU and a valid VAT ID is provided" do
    create(:zip_tax_rate, combined_rate: 0.19, country: "DE", state: nil, zip_code: nil)

    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }], postal_code: 10115, country: "DE", vat_id: "IE6388047V" }, as: :json

    expect(response.parsed_body).to include(expected_surcharge_response(vat_id_valid: true, subtotal: 100))
  end

  it "returns the canonical amount charged now for a taxed installment purchase" do
    @product.update!(price_cents: 10_00)
    create(:product_installment_plan, link: @product, number_of_installments: 3)
    create(:zip_tax_rate, combined_rate: 0.19, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)

    post "calculate_all", params: {
      products: [{ permalink: @product.unique_permalink, price: 10_00, quantity: 1, pay_in_installments: true }],
      postal_code: 10115,
      country: "DE",
    }, as: :json

    expect(response.parsed_body).to include(
      "subtotal" => 10_00,
      "tax_cents" => 1_90,
      "charge_canonical_total_cents" => 3_97
    )
  end

  it "returns the commission balance with the tax its own charge collects" do
    @user.update!(created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
    commission = create(:commission_product, user: @user, price_cents: 16_00)
    create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)

    post "calculate_all", params: {
      products: [{ permalink: commission.unique_permalink, price: 16_00, quantity: 1 }],
      postal_code: 10115,
      country: "DE",
    }, as: :json

    expect(response.parsed_body).to include(
      "subtotal" => 16_00,
      "tax_cents" => 3_20,
      "charge_canonical_total_cents" => 9_60,
      "commission_completion_canonical_total_cents" => 9_60
    )
  end

  context "when the deposit rounds" do
    before do
      @user.update!(created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
      create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)
    end

    it "returns the balance the completion charge bills, which repeats the rounded deposit" do
      commission = create(:commission_product, user: @user, price_cents: 16_01)

      post "calculate_all", params: {
        products: [{ permalink: commission.unique_permalink, price: 16_01, quantity: 1 }],
        postal_code: 10115,
        country: "DE",
      }, as: :json

      expect(response.parsed_body).to include(
        "charge_canonical_total_cents" => 9_61,
        "commission_completion_canonical_total_cents" => 9_61
      )
    end

    it "repeats the rounded deposit tip and its tax in the balance" do
      commission = create(:commission_product, user: @user, price_cents: 16_00)

      post "calculate_all", params: {
        products: [{ permalink: commission.unique_permalink, price: 17_01, tip_cents: 1_01, quantity: 1 }],
        postal_code: 10115,
        country: "DE",
      }, as: :json

      expect(response.parsed_body).to include(
        "charge_canonical_total_cents" => 10_21,
        "commission_completion_canonical_total_cents" => 10_21
      )
    end

    it "bills the rest of a once-per-cart fixed discount's total at completion" do
      commission = create(:commission_product, user: @user, price_cents: 20_01)
      create(:offer_code, user: @user, products: [commission], code: "oncepercart", amount_cents: 5_00, once_per_cart: true)

      post "calculate_all", params: {
        products: [{ permalink: commission.unique_permalink, price: 15_01, quantity: 1, discount_code: "oncepercart" }],
        postal_code: 10115,
        country: "DE",
      }, as: :json

      expect(response.parsed_body).to include(
        "charge_canonical_total_cents" => 7_51 + 1_50,
        "commission_completion_canonical_total_cents" => 7_50 + 1_50
      )
    end

    it "charges the tip the order puts on the deposit line" do
      @user.update!(tipping_enabled: true)
      commission = create(:commission_product, user: @user, price_cents: 16_04)

      # A 15% tip is $2.41 on the full price, but the order tips the $8.02 deposit: $1.20.
      post "calculate_all", params: {
        products: [{ permalink: commission.unique_permalink, price: 18_45, tip_cents: 2_41, deposit_tip_cents: 1_20, quantity: 1 }],
        postal_code: 10115,
        country: "DE",
      }, as: :json

      expect(response.parsed_body).to include(
        "charge_canonical_total_cents" => 9_22 + 1_84,
        "commission_completion_canonical_total_cents" => 9_22 + 1_84
      )
    end

    it "keeps the deposit a pay-what-you-want order stores, which drops the half cent" do
      commission = create(:commission_product, user: @user, price_cents: 10_00, customizable_price: true)

      post "calculate_all", params: {
        products: [{ permalink: commission.unique_permalink, price: 16_01, quantity: 1 }],
        postal_code: 10115,
        country: "DE",
      }, as: :json

      expect(response.parsed_body).to include(
        "charge_canonical_total_cents" => 8_00 + 1_60,
        "commission_completion_canonical_total_cents" => 8_00 + 1_60
      )
    end

    it "converts the deposit from the listed currency the way the order does" do
      commission = create(:commission_product, user: @user, price_cents: 16_01, price_currency_type: Currency::EUR)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR).and_return("0.87")

      post "calculate_all", params: {
        products: [{ permalink: commission.unique_permalink, price: 18_40, listed_price_cents: 16_01, quantity: 1 }],
        postal_code: 10115,
        country: "DE",
      }, as: :json

      # The order charges the rounded €8.01 deposit, $9.21 at 0.87, and the completion repeats it.
      expect(response.parsed_body).to include(
        "charge_canonical_total_cents" => 9_21 + 1_84,
        "commission_completion_canonical_total_cents" => 9_21 + 1_84
      )
    end
  end

  it "leaves a preorder balance out of the commission completion total" do
    @user.update!(created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
    commission = create(:commission_product, user: @user, price_cents: 16_00)
    @product.update!(is_in_preorder_state: true)

    post "calculate_all", params: {
      products: [
        { permalink: commission.unique_permalink, price: 16_00, quantity: 1 },
        { permalink: @product.unique_permalink, price: 10_00, quantity: 1 },
      ],
    }, as: :json

    expect(response.parsed_body).to include(
      "subtotal" => 26_00,
      "charge_canonical_total_cents" => 8_00,
      "commission_completion_canonical_total_cents" => 8_00
    )
  end

  context "when the checkout is eligible for a buyer-currency quote" do
    before do
      Feature.activate_user(:buyer_local_currency, @user)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, @user)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, @user)
      # Price-ending rounding is off so the quote props asserted below stay the exact
      # converted amounts. These examples cover what the surcharge endpoint returns —
      # the minor-unit scale, and the largest-remainder line allocations that must sum
      # to the locked total — not how the total is rounded. Rounding would shift both
      # figures and the examples would be tracking the rounding rule instead.
      # Checkout::PresentmentRounding has its own spec.
      @user.update!(disable_buyer_currency_rounding: true)
      MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)&.tap do |account|
        account.update!(charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
      end || create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
      allow(Stripe).to receive(:api_key).and_return("sk_test_surcharge")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(CustomerSurchargeController).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(StripeFxQuote).to receive(:create).and_return(
        StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      )
    end

    after do
      Feature.deactivate_user(:buyer_local_currency, @user)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, @user)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, @user)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::EUR_NATIVE_CHARGING_FEATURE_NAME, @user)
    end


    it "quotes the requested currency instead of the IP currency" do
      allow(StripeFxQuote).to receive(:create).and_return(
        StripeFxQuote::Quote.new(id: "fxq_gbp", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      )

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }],
        buyer_currency: Currency::GBP,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to include("currency" => Currency::GBP)
      expect(response.parsed_body.fetch("detected_buyer_currency")).to eq(Currency::CAD)
      expect(response.parsed_body.fetch("available_buyer_currencies")).to include(
        include("code" => Currency::USD, "label" => "$ (US Dollars)"),
        include("code" => Currency::CAD),
      )
      gbp = response.parsed_body.fetch("available_buyer_currencies").find { |currency| currency["code"] == Currency::GBP }
      expect(gbp).to include("label" => "£ (British Pounds)")
    end

    it "offers SEK, NOK, DKK, MXN and the eight new buyer currencies in the checkout currency picker" do
      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }],
      }, as: :json

      expect(response.parsed_body.fetch("available_buyer_currencies")).to include(
        include("code" => Currency::SEK, "label" => "kr (Swedish Krona)"),
        include("code" => Currency::NOK, "label" => "kr (Norwegian Krone)"),
        include("code" => Currency::DKK, "label" => "kr (Danish Krone)"),
        include("code" => Currency::MXN, "label" => "MX$ (Mexican Peso)"),
        include("code" => Currency::SAR, "label" => "SAR (Saudi Riyal)"),
        include("code" => Currency::AED, "label" => "AED (UAE Dirham)"),
        include("code" => Currency::TRY, "label" => "₺ (Turkish Lira)"),
        include("code" => Currency::COP, "label" => "COL$ (Colombian Peso)"),
        include("code" => Currency::RON, "label" => "lei (Romanian Leu)"),
        include("code" => Currency::THB, "label" => "฿ (Thai Baht)"),
        include("code" => Currency::MYR, "label" => "RM (Malaysian Ringgit)"),
        include("code" => Currency::IDR, "label" => "Rp (Indonesian Rupiah)"),
        include("code" => Currency::VND, "label" => "₫ (Vietnamese Dong)"),
        include("code" => Currency::KRW, "label" => "₩ (Korean Won)"),
        include("code" => Currency::TWD, "label" => "NT$ (Taiwanese Dollars)")
      )
    end

    it "does not quote when the buyer asks for US dollars" do
      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }],
        buyer_currency: Currency::USD,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
    end

    it "offers EUR and quotes it without Stripe when native EUR charging is on" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::EUR_NATIVE_CHARGING_FEATURE_NAME, @user)
      MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id).record_settlement_currency_mismatch!(Currency::EUR)
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_local_currency_rate).and_return(BigDecimal("1.1"))
      allow_any_instance_of(CustomerSurchargeController).to receive(:buyer_local_currency_rate).and_return(BigDecimal("1.1"))
      expect(StripeFxQuote).not_to receive(:create)

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }],
        buyer_currency: Currency::EUR,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to include(Currency::EUR)
      quote = response.parsed_body.fetch("buyer_currency_quote")
      expect(quote).to include("currency" => Currency::EUR)
      payload = Rails.application.message_verifier(:buyer_currency_quote).verify(quote.fetch("token"))
      expect(payload["stripe_fx_quote_id"]).to be_nil
    end

    it "keeps the quoted buyer currency available for a mixed listed-currency cart" do
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate) do |currency|
        currency == Currency::CAD ? "0.8" : "1"
      end

      post "calculate_all", params: {
        products: [
          { permalink: @product.unique_permalink, price: 100, quantity: 1 },
          { permalink: cad_product.unique_permalink, price: 100, quantity: 1 },
        ],
        buyer_currency: Currency::CAD,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to include("currency" => Currency::CAD)
      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to include(Currency::CAD)
    end

    it "quotes a tipped non-USD listing using signed canonical components" do
      eur_product = create(:product, user: @user, price_currency_type: Currency::EUR, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR).and_return("0.8")

      post "calculate_all", params: {
        products: [{ uid: "line-a", permalink: eur_product.unique_permalink, price: 13_75, tip_cents: 1_25, quantity: 1 }],
        buyer_currency: Currency::CAD,
      }, as: :json

      quote = response.parsed_body.fetch("buyer_currency_quote")
      expect(quote).to include("currency" => Currency::CAD, "canonical_total_cents" => 13_75)
      expect(quote.fetch("line_allocations").sole).to include("permalink" => eur_product.unique_permalink)
      expect(Checkout::BuyerCurrencyQuote.canonical_components_hint(
        token: quote.fetch("token"),
        seller_id: @user.id,
        permalink: eur_product.unique_permalink,
        currency: Currency::EUR,
        uid: "line-a"
      )).to include(price_cents: 12_50, tip_cents: 1_25)
    end

    it "prices each line from its listed price when the product page already did" do
      @user.update!(disable_buyer_currency_rounding: false)
      allow(Feature).to receive(:active?).and_call_original
      allow(Feature).to receive(:active?).with(Checkout::PagePrice::FEATURE_NAME, @user).and_return(true)
      allow(Checkout::PagePrice).to receive(:stored_rate).with(Currency::CAD).and_return(BigDecimal("0.8"))

      post "calculate_all", params: {
        page_pricing_version: 2,
        products: [{ uid: "line-a", permalink: @product.unique_permalink, price: 19_98, listed_line_price_cents: 19_98, quantity: 2 }],
        buyer_currency: Currency::CAD,
      }, as: :json

      quote = response.parsed_body.fetch("buyer_currency_quote")
      line = quote.fetch("line_allocations").sole
      # $9.99 is CA$12.49, and CA$11.99 with the seller's ending. The buyer takes two.
      expect(line).to include("price_cents" => 23_98, "total_cents" => 23_98)
      expect(line.fetch("pricing")).to include("rate" => 1.25, "exchange_rate" => 1.0)
      expect(quote.fetch("presentment_total_cents")).to eq(23_98)
    end

    it "takes a discount from the price of the line without it" do
      @user.update!(disable_buyer_currency_rounding: false)
      allow(Feature).to receive(:active?).and_call_original
      allow(Feature).to receive(:active?).with(Checkout::PagePrice::FEATURE_NAME, @user).and_return(true)
      allow(Checkout::PagePrice).to receive(:stored_rate).with(Currency::CAD).and_return(BigDecimal("0.8"))

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 15_98, listed_line_price_cents: 15_98, undiscounted_line_price_cents: 19_98, quantity: 2 }],
        buyer_currency: Currency::CAD,
      }, as: :json

      # $7.99 is CA$9.99. The line starts from the CA$11.99 that $9.99 costs.
      line = response.parsed_body.dig("buyer_currency_quote", "line_allocations").sole
      expect(line).to include("price_cents" => 2 * 9_58)
      expect(line).not_to have_key("pricing")
    end

    it "refuses a quote when the price before the discount is negative" do
      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 9_99, listed_line_price_cents: 9_99, undiscounted_line_price_cents: -1, quantity: 1 }],
        buyer_currency: Currency::CAD,
      }, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["buyer_currency_quote"]).to be_nil
    end

    it "sends no line pricing while the seller's pages show the older prices" do
      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 9_99, listed_line_price_cents: 9_99, quantity: 1 }],
        buyer_currency: Currency::CAD,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote").fetch("line_allocations").sole).not_to have_key("pricing")
    end

    it "keeps the listed currency available when the direct-listed lane can charge it" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
      codes = response.parsed_body.fetch("available_buyer_currencies").map { _1.fetch("code") }
      expect(codes).to contain_exactly(Currency::USD, Currency::CAD)
    end

    it "snaps a stale requested currency to the listed one when only that lane can charge" do
      # A leftover EUR preference (cookie, or a currency the buyer picked before this cart) on a
      # cart whose only non-USD client-confirm option is the listed currency. Without the snap the
      # endpoint mints an EUR FX token this surface can never confirm, while the menu it returns
      # alongside offers only US dollars and Canadian dollars.
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::EUR,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_direct_listed_currency: Currency::CAD,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
      codes = response.parsed_body.fetch("available_buyer_currencies").map { _1.fetch("code") }
      expect(codes).to contain_exactly(Currency::USD, Currency::CAD)
    end

    it "does not advertise the listed currency when the current payment element is mounted in USD" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::USD,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).not_to include(Currency::CAD)
    end

    it "keeps the listed selector option after the buyer switches the element to USD" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::USD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::USD,
        payment_element_direct_listed_currency: Currency::CAD,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
      codes = response.parsed_body.fetch("available_buyer_currencies").map { _1.fetch("code") }
      expect(codes).to contain_exactly(Currency::USD, Currency::CAD)
    end

    it "returns per-line rounded direct-listed tax allocations for the Element total" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      first_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 100)
      second_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 100)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("1.5")
      tax_results = [first_product, second_product].map do
        taxjar_result(price_cents: 10, tax_cents: 1)
      end
      allow(SalesTaxCalculator).to receive(:new).and_return(*tax_results.map { instance_double(SalesTaxCalculator, calculate: _1) })

      post "calculate_all", params: {
        products: [
          { permalink: first_product.unique_permalink, price: 10, listed_price_cents: 15, quantity: 1 },
          { permalink: second_product.unique_permalink, price: 10, listed_price_cents: 15, quantity: 1 },
        ],
        country: "US",
        state: "CA",
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        payment_method_list_token: listed_payment_method_list_token(first_product, second_product, rate: "1.5"),
      }, as: :json

      allocations = response.parsed_body.fetch("direct_listed_line_allocations")
      expect(allocations.map { _1.fetch("tax_cents") }).to eq([2, 2])
      expect(allocations.sum { _1.fetch("total_cents") }).to eq(34)
      expect(response.parsed_body.fetch("tax_cents")).to eq(2)
      expect(
        Checkout::DirectListedAmountToken.verify(
          response.parsed_body.fetch("direct_listed_amount_token"),
          sellers: [@user],
          currency: Currency::CAD
        )
      ).to eq(allocations)
      expect(Time.iso8601(response.parsed_body.fetch("direct_listed_amount_token_expires_at"))).to be_within(2.seconds).of(Checkout::DirectListedAmountToken::TTL.from_now)
    end

    it "returns method-forced allocations without the listed-card ramp" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, @user)
      first_product = create(:product, user: @user, price_currency_type: Currency::EUR, price_cents: 100)
      second_product = create(:product, user: @user, price_currency_type: Currency::EUR, price_cents: 100)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR).and_return("1.5")
      tax_results = [first_product, second_product].map do
        taxjar_result(price_cents: 10, tax_cents: 1)
      end
      allow(SalesTaxCalculator).to receive(:new).and_return(*tax_results.map { instance_double(SalesTaxCalculator, calculate: _1) })

      post "calculate_all", params: {
        products: [
          { permalink: first_product.unique_permalink, price: 10, listed_price_cents: 15, quantity: 1 },
          { permalink: second_product.unique_permalink, price: 10, listed_price_cents: 15, quantity: 1 },
        ],
        country: "DE",
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::EUR,
        payment_element_direct_listed_currency: Currency::EUR,
        payment_method_list_token: listed_payment_method_list_token(first_product, second_product, rate: "1.5"),
      }, as: :json

      allocations = response.parsed_body.fetch("direct_listed_line_allocations")
      expect(allocations.map { _1.fetch("tax_cents") }).to eq([2, 2])
      expect(allocations.sum { _1.fetch("total_cents") }).to eq(34)
      expect(
        Checkout::DirectListedAmountToken.verify(
          response.parsed_body.fetch("direct_listed_amount_token"),
          sellers: [@user],
          currency: Currency::EUR
        )
      ).to eq(allocations)
    end

    it "returns method-forced allocations for a Custom account outside the destination-charge ramp" do
      # The seller's only Stripe account is Gumroad-managed Custom. Prepare and the presenter
      # already charge iDEAL on it as a DESTINATION without the card-lane ramp, so the Element
      # needs the same allocations and amount token from here.
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, @user)
      create(:merchant_account, user: @user, currency: Currency::USD)
      eur_product = create(:product, user: @user, price_currency_type: Currency::EUR, price_cents: 100)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR).and_return("1.5")
      tax_result = taxjar_result(price_cents: 10, tax_cents: 1)
      allow(SalesTaxCalculator).to receive(:new).and_return(instance_double(SalesTaxCalculator, calculate: tax_result))

      post "calculate_all", params: {
        products: [{ permalink: eur_product.unique_permalink, price: 10, listed_price_cents: 15, quantity: 1 }],
        country: "DE",
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::EUR,
        payment_element_direct_listed_currency: Currency::EUR,
        payment_method_list_token: listed_payment_method_list_token(eur_product, rate: "1.5"),
      }, as: :json

      allocation = response.parsed_body.fetch("direct_listed_line_allocations").sole
      expect(allocation.fetch("tax_cents")).to eq(2)
      expect(allocation.fetch("total_cents")).to eq(17)
      expect(
        Checkout::DirectListedAmountToken.verify(
          response.parsed_body.fetch("direct_listed_amount_token"),
          sellers: [@user],
          currency: Currency::EUR
        )
      ).to eq([allocation])
    end

    it "includes shipping converted at the signed rate in method-forced allocations for a physical line" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, @user)
      eur_product = create(:physical_product, user: @user, price_currency_type: Currency::EUR, price_cents: 10_00)
      eur_product.shipping_destinations.destroy_all
      destination = create(:shipping_destination, country_code: Compliance::Countries::DEU.alpha2, one_item_rate_cents: 250, multiple_items_rate_cents: 200)
      eur_product.shipping_destinations << destination
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR).and_return("1.5")

      post "calculate_all", params: {
        products: [{ permalink: eur_product.unique_permalink, price: 6_67, listed_price_cents: 10_00, quantity: 1 }],
        postal_code: 10115,
        country: Compliance::Countries::DEU.alpha2,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::EUR,
        payment_element_direct_listed_currency: Currency::EUR,
        payment_method_list_token: listed_payment_method_list_token(eur_product, rate: "1.5"),
      }, as: :json

      allocation = response.parsed_body.fetch("direct_listed_line_allocations").sole
      shipping_usd_cents = destination.calculate_shipping_rate(quantity: 1, currency_type: Currency::EUR, rate: "1.5")
      expected_shipping_cents = usd_cents_to_currency(Currency::EUR, shipping_usd_cents, "1.5")
      expect(response.parsed_body.fetch("shipping_rate_cents")).to eq(shipping_usd_cents)
      expect(expected_shipping_cents).to be_positive
      expect(allocation.fetch("shipping_cents")).to eq(expected_shipping_cents)
      expect(allocation.fetch("total_cents")).to eq(10_00 + allocation.fetch("tax_cents") + expected_shipping_cents)
      expect(
        Checkout::DirectListedAmountToken.verify(
          response.parsed_body.fetch("direct_listed_amount_token"),
          sellers: [@user],
          currency: Currency::EUR
        )
      ).to eq([allocation])
    end

    describe "a shipped cart on the listed-price card lane" do
      let(:gbp_product) { create(:physical_product, user: @user, price_currency_type: Currency::GBP, price_cents: 45_00) }

      before do
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, @user)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
        gbp_product.shipping_destinations.destroy_all
        gbp_product.shipping_destinations << create(:shipping_destination, country_code: "GB", one_item_rate_cents: 4_00, multiple_items_rate_cents: 4_00)
        allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::GBP).and_return("0.8")
      end

      def calculate_shipped_cart
        post "calculate_all", params: {
          products: [{ permalink: gbp_product.unique_permalink, price: 56_25, listed_price_cents: 45_00, quantity: 1 }],
          country: "GB",
          buyer_currency: Currency::GBP,
          payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
          payment_element_mount_currency: Currency::GBP,
          payment_element_direct_listed_currency: Currency::GBP,
          payment_method_list_token: listed_payment_method_list_token(gbp_product, rate: "0.8"),
        }, as: :json
        response.parsed_body
      end

      it "offers the listed currency and signs a total that includes shipping when the seller's shipping flag is on" do
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_SHIPPING_FEATURE_NAME, @user)

        body = calculate_shipped_cart

        expect(body.fetch("available_buyer_currencies").map { _1["code"] }).to include(Currency::GBP)
        allocation = body.fetch("direct_listed_line_allocations").sole
        expect(allocation).to include("price_cents" => 45_00, "shipping_cents" => 4_00)
        expect(allocation["total_cents"]).to eq(49_00 + allocation["tax_cents"])
        expect(
          Checkout::DirectListedAmountToken.verify(body.fetch("direct_listed_amount_token"), sellers: [@user], currency: Currency::GBP)
        ).to eq([allocation])
      end

      it "does not offer the listed currency while the seller's shipping flag is off" do
        body = calculate_shipped_cart

        expect(body.fetch("available_buyer_currencies").map { _1["code"] }).not_to include(Currency::GBP)
      end
    end

    it "signs only the paid allocation when the Element displays a paid and free line" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      paid_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      free_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 0)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [
          { permalink: paid_product.unique_permalink, price: 10_00, listed_price_cents: 10_00, quantity: 1 },
          { permalink: free_product.unique_permalink, price: 0, listed_price_cents: 0, quantity: 1 },
        ],
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        payment_method_list_token: listed_payment_method_list_token(paid_product, free_product, rate: "0.8"),
      }, as: :json

      allocations = response.parsed_body.fetch("direct_listed_line_allocations")
      expect(allocations.map { _1.fetch("permalink") }).to eq([paid_product.unique_permalink, free_product.unique_permalink])
      expect(
        Checkout::DirectListedAmountToken.verify(
          response.parsed_body.fetch("direct_listed_amount_token"),
          sellers: [@user],
          currency: Currency::CAD
        )
      ).to eq([allocations.first])
    end

    it "converts direct-listed tax allocations with the signed page rate, not the live rate" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 100)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("1.5")
      tax_result = taxjar_result(price_cents: 10, tax_cents: 1)
      allow(SalesTaxCalculator).to receive(:new).and_return(instance_double(SalesTaxCalculator, calculate: tax_result))

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10, listed_price_cents: 15, quantity: 1 }],
        country: "US",
        state: "CA",
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        payment_method_list_token: listed_payment_method_list_token(cad_product, rate: "0.8"),
      }, as: :json

      expect(response.parsed_body.fetch("direct_listed_line_allocations").sole.fetch("tax_cents")).to eq(1)
    end

    it "omits direct-listed allocations when the page-issued rate token is missing" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, listed_price_cents: 10_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
      }, as: :json

      expect(response.parsed_body.fetch("direct_listed_line_allocations")).to be_nil
      expect(response.parsed_body.fetch("direct_listed_amount_token")).to be_nil
      expect(response.parsed_body.fetch("direct_listed_amount_token_expires_at")).to be_nil
    end

    it "does not advertise the listed currency for a saved-card checkout" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::SAVED_PAYMENT_METHOD,
        payment_element_mount_currency: Currency::CAD,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).not_to include(Currency::CAD)
    end

    it "keeps the listed currency when save-card intent does not change the client-confirm charge" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        save_card: true,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to include(Currency::CAD)
    end

    it "does not advertise the listed currency when the direct-listed lane is gated off" do
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).not_to include(Currency::CAD)
    end

    it "keeps the listed currency when the direct-listed lane carries a tip" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 11_00, tip_cents: 1_00, listed_price_cents: 10_00, listed_tip_cents: 1_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        payment_method_list_token: listed_payment_method_list_token(cad_product, rate: "0.8"),
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to contain_exactly(Currency::USD, Currency::CAD)
      expect(response.parsed_body.fetch("direct_listed_line_allocations").sole).to include(
        "price_cents" => 10_00,
        "tip_cents" => 1_00,
        "total_cents" => 11_00
      )
    end

    it "keeps the converted total at the listed price when the tax is inside it" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, @user)
      create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)
      line = { permalink: @product.unique_permalink, price: 11_00, tip_cents: 1_00, quantity: 1 }

      post "calculate_all", params: { products: [line], country: "DE", postal_code: 10115 }, as: :json

      quote_props = response.parsed_body["buyer_currency_quote"]
      expect(quote_props).to include("canonical_total_cents" => 11_00, "presentment_total_cents" => 13_75)
      expect(quote_props["line_allocations"].sole).to include(
        "price_cents" => 12_50,
        "tip_cents" => 1_25,
        "tax_cents" => 0,
        "total_cents" => 13_75,
        "tax_included_cents" => 2_29
      )
    end

    it "shows the price and the tip as listed when the price cannot hold all the tax" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, @user)
      create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)
      allow_any_instance_of(VatValidationService).to receive(:process).and_return(true)
      line = { permalink: @product.unique_permalink, price: 15_00, tip_cents: 14_00, quantity: 1 }

      rows = [nil, "IE6388047V"].map do |vat_id|
        post "calculate_all", params: { products: [line], country: "DE", postal_code: 10115, vat_id: }, as: :json
        response.parsed_body["buyer_currency_quote"]["line_allocations"].sole
      end

      expect(rows).to match([
                              include("price_cents" => 1_25, "tip_cents" => 17_50, "tax_included_cents" => 3_12, "total_cents" => 18_75),
                              include("price_cents" => 1_25, "tip_cents" => 17_50, "tax_removed_cents" => 3_12, "total_cents" => 15_63),
                            ])
    end

    it "takes the tax off the converted total for a business with a valid tax ID" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, @user)
      create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)
      allow_any_instance_of(VatValidationService).to receive(:process).and_return(true)
      line = { permalink: @product.unique_permalink, price: 10_00, quantity: 1 }

      post "calculate_all", params: { products: [line], country: "DE", postal_code: 10115, vat_id: "IE6388047V" }, as: :json

      quote_props = response.parsed_body["buyer_currency_quote"]
      expect(quote_props).to include("canonical_total_cents" => 8_33, "presentment_total_cents" => 10_41)
      allocation = quote_props["line_allocations"].sole
      expect(allocation).to include("tax_cents" => 0, "total_cents" => 10_41)
      expect(allocation["price_cents"] - allocation["tax_removed_cents"]).to eq(10_41)
    end

    it "shows the listed price as the total of a direct listed charge when the tax is inside it" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, @user)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("1.25")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 8_00, listed_price_cents: 10_00, quantity: 1 }],
        country: "DE",
        postal_code: 10115,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        payment_method_list_token: listed_payment_method_list_token(cad_product, rate: "1.25"),
      }, as: :json

      expect(response.parsed_body.fetch("direct_listed_line_allocations").sole).to include(
        "price_cents" => 10_00,
        "tax_cents" => 0,
        "total_cents" => 10_00,
        "tax_included_cents" => 1_67
      )
    end

    it "takes the tax off the listed price of a direct listed charge for a business with a valid tax ID" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, @user)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)
      allow_any_instance_of(VatValidationService).to receive(:process).and_return(true)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 14_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("1.25")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 11_20, listed_price_cents: 14_00, quantity: 1 }],
        country: "DE",
        postal_code: 10115,
        vat_id: "IE6388047V",
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        payment_method_list_token: listed_payment_method_list_token(cad_product, rate: "1.25"),
      }, as: :json

      # The same CA$2.33 that a consumer sees as the tax in CA$14.00. The split in US dollars, 1.87 of 11.20, would give CA$2.34.
      expect(response.parsed_body.fetch("direct_listed_line_allocations").sole).to include(
        "price_cents" => 14_00,
        "tax_cents" => 0,
        "total_cents" => 11_67,
        "tax_removed_cents" => 2_33
      )
    end

    it "calculates direct-listed tax from the same combined listed price and tip as purchase creation" do
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      @user.update!(tipping_enabled: true)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 1_99)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("1.35")
      tax_result = taxjar_result(price_cents: 1_70, tax_cents: 9)
      expect(SalesTaxCalculator).to receive(:new)
        .with(hash_including(price_cents: 1_70))
        .and_return(instance_double(SalesTaxCalculator, calculate: tax_result))

      post "calculate_all", params: {
        products: [{
          permalink: cad_product.unique_permalink,
          price: 1_69,
          tip_cents: 22,
          listed_price_cents: 1_99,
          listed_tip_cents: 30,
          quantity: 1,
        }],
        country: "CA",
        state: "AB",
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
        payment_method_list_token: listed_payment_method_list_token(cad_product, rate: "1.35"),
      }, as: :json

      expect(response.parsed_body.fetch("direct_listed_line_allocations").sole).to include(
        "price_cents" => 1_99,
        "tip_cents" => 30,
        "tax_cents" => 12,
        "total_cents" => 2_41
      )
    end

    it "does not advertise the listed currency when the seller's account cannot create the intent" do
      # A Gumroad-managed Stripe Custom account outside the destination-charge ramp. Prepare
      # refuses this cart at :unsupported_charge_model, so offering the listed currency here would
      # show a total in Canadian dollars for a charge that lands in US dollars.
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
      create(:merchant_account, user: @user, currency: Currency::USD)
      cad_product = create(:product, user: @user, price_currency_type: Currency::CAD, price_cents: 10_00)
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::CAD).and_return("0.8")

      post "calculate_all", params: {
        products: [{ permalink: cad_product.unique_permalink, price: 10_00, quantity: 1 }],
        buyer_currency: Currency::CAD,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::CAD,
        payment_element_direct_listed_currency: Currency::CAD,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to include(Currency::USD)
      expect(codes).not_to include(Currency::CAD)
    end

    it "omits a requested currency that failed to quote" do
      allow(Checkout::BuyerCurrencyQuote).to receive(:create).and_return(nil)

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }],
        buyer_currency: Currency::GBP,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to include(Currency::USD)
      expect(codes).not_to include(Currency::GBP)
    end

    it "omits a detected currency that failed to quote" do
      allow(Checkout::BuyerCurrencyQuote).to receive(:create).and_return(nil)

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }],
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to include(Currency::USD)
      expect(codes).not_to include(Currency::CAD)
    end

    # BuyerCurrencyQuote.create refuses these carts whatever currency is asked for, so listing the
    # currencies the sellers could settle would give the buyer a menu whose entries each disappear
    # as they are tried.
    it "offers only USD for a free cart, which no currency can be quoted for" do
      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 0, quantity: 1 }],
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to eq([Currency::USD])
    end

    it "offers only USD for a cart spanning more sellers than one request will quote" do
      extra_sellers = Array.new(Checkout::BuyerCurrencyQuote::MAX_QUOTED_CHARGES) do
        create(:user).tap do |seller|
          Feature.activate_user(:buyer_local_currency, seller)
          Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
        end
      end
      permalinks = [@product, *extra_sellers.map { create(:product, user: _1) }].map(&:unique_permalink)

      post "calculate_all", params: {
        products: permalinks.map { { permalink: _1, price: 100, quantity: 1 } },
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to eq([Currency::USD])
    ensure
      extra_sellers&.each do |seller|
        Feature.deactivate_user(:buyer_local_currency, seller)
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
      end
    end

    it "still offers the settleable currencies for a cart that only this currency cannot be quoted for" do
      # A quotable cart whose requested currency alone fails: the menu keeps its siblings and
      # drops the one that was refused.
      allow(StripeFxQuote).to receive(:create).and_raise(StripeFxQuote::SettlementCurrencyMismatch, "gbp")

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }],
        buyer_currency: Currency::GBP,
      }, as: :json

      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to include(Currency::USD, Currency::CAD)
      expect(codes).not_to include(Currency::GBP)
    end

    it "does not advertise non-USD currencies when a cart line cannot be quoted" do
      post "calculate_all", params: {
        products: [
          { permalink: @product.unique_permalink, price: 100, quantity: 1 },
          { permalink: "missing-product", price: 100, quantity: 1 },
        ],
        buyer_currency: Currency::GBP,
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to be_nil
      codes = response.parsed_body.fetch("available_buyer_currencies").map { |currency| currency["code"] }
      expect(codes).to eq([Currency::USD])
    end

    it "returns the locked quote props including the currency's minor-unit scale" do
      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }] }, as: :json

      quote_props = response.parsed_body["buyer_currency_quote"]
      expect(quote_props).to include(
        "currency" => Currency::CAD,
        "canonical_total_cents" => 100,
        "presentment_total_cents" => 125,
        "rate" => 1.25,
        "subunit_to_unit" => 100,
      )
      expect(quote_props["token"]).to be_present
    end

    it "returns server-owned per-line allocations that sum exactly to the locked total for odd-cent multi-item carts" do
      # The reviewer's odd-cent case: 334 + 667 cents at 0.8 USD per CAD unit locks
      # CA$12.51; naive per-line rounding in the browser would render 418 + 834 = 1252.
      # The response must carry the largest-remainder split [417, 834] in request order,
      # keyed by permalink, so the checkout renders what persistence will record.
      second_product = create(:product, user: @user)

      post "calculate_all", params: {
        products: [
          { permalink: @product.unique_permalink, price: 334, quantity: 1 },
          { permalink: second_product.unique_permalink, price: 667, quantity: 1 },
        ],
      }, as: :json

      quote_props = response.parsed_body["buyer_currency_quote"]
      expect(quote_props["presentment_total_cents"]).to eq(1251)
      expect(quote_props["line_allocations"]).to eq([
                                                      { "permalink" => @product.unique_permalink, "price_cents" => 417, "tip_cents" => 0, "tax_cents" => 0, "shipping_cents" => 0, "total_cents" => 417 },
                                                      { "permalink" => second_product.unique_permalink, "price_cents" => 834, "tip_cents" => 0, "tax_cents" => 0, "shipping_cents" => 0, "total_cents" => 834 },
                                                    ])
    end

    it "carves the submitted tip share out of each line's price component" do
      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 110, tip_cents: 10, quantity: 1 }],
      }, as: :json

      quote_props = response.parsed_body["buyer_currency_quote"]
      allocation = quote_props["line_allocations"].sole
      expect(allocation["price_cents"] + allocation["tip_cents"]).to eq(allocation["total_cents"])
      expect(allocation["tip_cents"]).to be_positive
      expect(quote_props["line_allocations"].sum { _1["total_cents"] }).to eq(quote_props["presentment_total_cents"])
    end

    it "returns the first-installment amount separately from the full agreement" do
      @product.update!(price_cents: 10_00)
      create(:product_installment_plan, link: @product, number_of_installments: 3)

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 10_00, quantity: 1, pay_in_installments: true }],
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to include(
        "presentment_total_cents" => 12_50,
        "charge_presentment_total_cents" => 4_18,
        "future_installments_presentment_total_cents" => 8_32
      )
    end

    it "binds the SAME listed-currency rate the shipping conversion used, not a second independent read" do
      # A physical non-USD-listed product's shipping conversion (inside calculate_surcharges,
      # via ShippingDestination#calculate_shipping_rate -> get_usd_cents) and its quote-token
      # binding used to be two INDEPENDENT `get_rate` calls in the same request. If
      # `UpdateCurrenciesWorker` refreshed the cache between them, the shipping total baked
      # into the canonical price and the rate signed into the token would disagree — the
      # intra-request half of the drift `buyer_currency_quote_invalid` fires on
      # (gumroad-private#1958, Greptile review on #7149).
      eur_product = create(:physical_product, user: @user, price_currency_type: Currency::EUR, price_cents: 10_00)
      eur_product.shipping_destinations.destroy_all
      destination = create(:shipping_destination, country_code: Compliance::Countries::DEU.alpha2, one_item_rate_cents: 250, multiple_items_rate_cents: 200)
      eur_product.shipping_destinations << destination

      rates = ["0.9", "0.8"]
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR) { rates.shift || "0.8" }

      post "calculate_all", params: {
        products: [{ permalink: eur_product.unique_permalink, price: 10_00, quantity: 1 }],
        postal_code: 10115, country: "DE",
      }, as: :json

      # Exactly one `get_rate(EUR)` call for this line: if the quote token's bound rate came
      # from a second independent read, the second array element would also be consumed.
      expect(rates).to eq(["0.8"])
      quote_props = response.parsed_body["buyer_currency_quote"]
      expect(quote_props).to be_present
    end

    it "reuses one listed-currency rate across repeated rows for the same product" do
      eur_product = create(:physical_product, user: @user, price_currency_type: Currency::EUR, price_cents: 10_00)
      eur_product.shipping_destinations.destroy_all
      eur_product.shipping_destinations << create(
        :shipping_destination,
        country_code: Compliance::Countries::DEU.alpha2,
        one_item_rate_cents: 250,
        multiple_items_rate_cents: 200
      )
      rates = ["0.9", "0.8"]
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR) { rates.shift || "0.8" }

      post "calculate_all", params: {
        products: [
          { permalink: eur_product.unique_permalink, price: 10_00, quantity: 1 },
          { permalink: eur_product.unique_permalink, price: 10_00, quantity: 1 },
        ],
        postal_code: 10115,
        country: Compliance::Countries::DEU.alpha2,
      }, as: :json

      expect(rates).to eq(["0.8"])
      token = response.parsed_body.dig("buyer_currency_quote", "token")
      payload = Rails.application.message_verifier(Checkout::BuyerCurrencyQuote::TOKEN_PURPOSE).verify(token)
      charge_payload = payload.fetch("charges").sole
      expect(charge_payload.fetch("listed_currency_rates")).to eq(eur_product.unique_permalink => "0.9")
      expect(charge_payload.fetch("listed_currency_codes")).to eq(eur_product.unique_permalink => Currency::EUR)
      expect(charge_payload.fetch("canonical_line_items").map(&:last).uniq).to contain_exactly(1278)
    end

    it "returns zero as the initial charge for a preorder agreement" do
      @product.update!(is_in_preorder_state: true)

      post "calculate_all", params: {
        products: [{ permalink: @product.unique_permalink, price: 10_00, quantity: 1 }],
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to include(
        "presentment_total_cents" => 12_50,
        "charge_presentment_total_cents" => 0
      )
    end

    it "returns the commission deposit separately from the full agreement" do
      @user.update!(created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
      commission = create(:commission_product, user: @user, price_cents: 10_00)

      post "calculate_all", params: {
        products: [{ permalink: commission.unique_permalink, price: 10_00, quantity: 1 }],
      }, as: :json

      expect(response.parsed_body.fetch("buyer_currency_quote")).to include(
        "presentment_total_cents" => 12_50,
        "charge_presentment_total_cents" => 6_25
      )
    end

    it "locks one quote per seller and returns their sum for a cart spanning several sellers" do
      # Two sellers means two charges (two PaymentIntents), each with its own locked quote.
      # The cart total the buyer sees is the sum, so nothing is ever split across intents.
      other_seller = create(:user, disable_buyer_local_currency: false, disable_buyer_currency_rounding: true)
      other_product = create(:product, user: other_seller)
      [@user, other_seller].each do |seller|
        Feature.activate_user(:buyer_local_currency, seller)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
      end

      post "calculate_all", params: {
        products: [
          { permalink: @product.unique_permalink, price: 100, quantity: 1 },
          { permalink: other_product.unique_permalink, price: 200, quantity: 1 },
        ],
      }, as: :json

      quote_props = response.parsed_body["buyer_currency_quote"]
      expect(quote_props).to include("canonical_total_cents" => 300, "presentment_total_cents" => 375)
      expect(quote_props["line_allocations"].map { _1["permalink"] })
        .to eq([@product.unique_permalink, other_product.unique_permalink])
      expect(quote_props["line_allocations"].sum { _1["total_cents"] }).to eq(375)
    ensure
      [other_seller].compact.each do |seller|
        Feature.deactivate_user(:buyer_local_currency, seller)
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller)
      end
    end

    it "quotes KRW in whole won for a Korean IP" do
      allow(StripeFxQuote).to receive(:create).and_return(
        StripeFxQuote::Quote.new(id: "fxq_krw", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.00072"))
      )
      allow_any_instance_of(CustomerSurchargeController).to receive(:buyer_currency_for_ip).and_return(Currency::KRW)

      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }] }, as: :json

      expect(response.parsed_body.fetch("detected_buyer_currency")).to eq(Currency::KRW)
      expect(response.parsed_body.fetch("buyer_currency_quote")).to include(
        "currency" => Currency::KRW,
        "subunit_to_unit" => 1
      )
    end

    context "with a product listed in won and a Korean buyer" do
      let(:won_product) { create(:product, user: @user, price_currency_type: Currency::KRW, price_cents: 18_000_00) }

      before do
        [Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, Checkout::PagePrice::FEATURE_NAME].each { Feature.activate_user(_1, @user) }
        allow_any_instance_of(CustomerSurchargeController).to receive(:buyer_currency_for_ip).and_return(Currency::KRW)
        allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::KRW)
        allow(StripeFxQuote).to receive(:create).and_return(
          StripeFxQuote::Quote.new(id: "fxq_krw", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.0006891"))
        )
        @saved_won_rate = @controller.currency_namespace.get("KRW")
        @controller.currency_namespace.set("KRW", "1435.2")
        allow(Checkout::PagePrice).to receive(:stored_rate).and_call_original
        allow(Checkout::PagePrice).to receive(:stored_rate).with(Currency::KRW).and_return(BigDecimal("0.0006891"))
      end

      after do
        @controller.currency_namespace.set("KRW", @saved_won_rate)
        Feature.deactivate_user(Checkout::PagePrice::FEATURE_NAME, @user)
      end

      def calculate_won_product
        usd_cents = @controller.get_usd_cents(Currency::KRW, 18_000_00)
        post "calculate_all", params: {
          products: [{ permalink: won_product.unique_permalink, price: usd_cents, listed_line_price_cents: 18_000_00, quantity: 1 }],
        }, as: :json
        response.parsed_body
      end

      it "quotes the listed price in whole won and offers won in the picker" do
        body = calculate_won_product

        expect(body.fetch("buyer_currency_quote")).to include(
          "currency" => Currency::KRW,
          "subunit_to_unit" => 1,
          "presentment_total_cents" => 18_000
        )
        expect(body.fetch("available_buyer_currencies")).to include(include("code" => Currency::KRW))
      end

      it "omits won from the picker when a discount leaves a fractional won price" do
        post "calculate_all", params: {
          products: [{ permalink: won_product.unique_permalink, price: @controller.get_usd_cents(Currency::KRW, 17_500_50),
                       listed_line_price_cents: 17_500_50, undiscounted_line_price_cents: 18_000_00, quantity: 1 }],
        }, as: :json

        expect(response.parsed_body["buyer_currency_quote"]).to be_nil
        expect(response.parsed_body.fetch("available_buyer_currencies").pluck("code")).not_to include(Currency::KRW)
      end

      it "neither quotes nor offers won when Stripe recently refused to settle it in US dollars" do
        allow_any_instance_of(MerchantAccount).to receive(:settlement_currency_mismatch_active?).and_return(true)
        body = calculate_won_product

        expect(body["buyer_currency_quote"]).to be_nil
        expect(body.fetch("available_buyer_currencies").pluck("code")).not_to include(Currency::KRW)
      end

      it "neither quotes nor offers won when charging listed prices is switched off" do
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @user)
        body = calculate_won_product

        expect(body["buyer_currency_quote"]).to be_nil
        expect(body.fetch("available_buyer_currencies").pluck("code")).not_to include(Currency::KRW)
      end
    end

    it "responds without a quote instead of erroring when a crafted request submits a negative price" do
      # A negative submitted price flows through SalesTaxCalculation.zero_tax unchanged;
      # the line-item tip clamp must not raise (clamp with min > max is an ArgumentError)
      # and the malformed cart must simply get no quote.
      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: -100, quantity: 1 }] }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["buyer_currency_quote"]).to be_nil
    end

    it "responds without a quote instead of erroring when tip_cents is not a scalar" do
      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, tip_cents: { x: 1 }, quantity: 1 }] }, as: :json

      expect(response).to have_http_status(:ok)
      quote_props = response.parsed_body["buyer_currency_quote"]
      # The malformed tip is treated as zero, so the quote still locks the plain price.
      expect(quote_props["line_allocations"].sole["tip_cents"]).to eq(0)
    end
  end

  it "allows querying multiple products at once" do
    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }, { permalink: @physical_product.unique_permalink, price: 200, quantity: 3 }], postal_code: 98039, country: "US" }, as: :json
    expect(response.parsed_body).to include(expected_surcharge_response(shipping_rate_cents: 20, tax_cents: 32, subtotal: 300))
  end

  it "quotes a string quantity the same as the numeric form" do
    post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 100, quantity: 1 }, { permalink: @physical_product.unique_permalink, price: 200, quantity: "3" }], postal_code: 98039, country: "US" }, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(expected_surcharge_response(shipping_rate_cents: 20, tax_cents: 32, subtotal: 300))
  end

  it "quotes shipping for the printed edition of a digital product and not for the ebook" do
    allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
      "rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {}
    )
    Feature.activate_user(:printed_editions, @user)
    category = create(:variant_category, link: @product)
    ebook = create(:variant, variant_category: category, name: "Ebook")
    paperback = create(:variant, variant_category: category, name: "Paperback", is_printed_edition: true)
    @product.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 20)
    quote = lambda do |variant|
      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, option_id: variant.external_id, price: 100, quantity: 1 }], postal_code: 98039, country: "US" }, as: :json
      response.parsed_body
    end

    expect(quote.call(paperback)["shipping_rate_cents"]).to eq(20)
    expect(quote.call(ebook)["shipping_rate_cents"]).to eq(0)
  end

  it "quotes Lulu's rate for a version that Lulu prints, the same as the charge" do
    allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
      "rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {}
    )
    %i[printed_editions lulu_printing].each { Feature.activate_user(_1, @user) }
    paperback = create(:variant, variant_category: create(:variant_category, link: @product), is_printed_edition: true)
    create(:lulu_edition, :passed, base_variant: paperback)
    %w[US CA GB].each { |country_code| @product.shipping_destinations << create(:shipping_destination, country_code:, one_item_rate_cents: 20) }

    [["US", "98039", 1, 629], ["US", "98039", 2, 767], ["US", "99501", 1, 823], ["CA", "M5V 2T6", 1, 1302], ["GB", "SW1A 2AA", 1, 522]].each do |country, postal_code, quantity, expected|
      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, option_id: paperback.external_id, price: 2000, quantity: }], postal_code:, country: }, as: :json
      purchase = build(:purchase, link: @product.reload, seller: @user, variant_attributes: [paperback], quantity:, zip_code: postal_code, country: Compliance::Countries.mapping[country])
      purchase.send(:calculate_shipping)

      expect(response.parsed_body["shipping_rate_cents"]).to eq(expected)
      expect(purchase.shipping_cents).to eq(expected)
    end
  end

  it "refuses an unavailable Lulu shipment before quoting a total" do
    allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
      "rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {}
    )
    %i[printed_editions lulu_printing].each { Feature.activate_user(_1, @user) }
    paperback = create(:variant, variant_category: create(:variant_category, link: @product), is_printed_edition: true)
    edition = create(:lulu_edition, :passed, base_variant: paperback)
    @product.shipping_destinations << create(:shipping_destination, country_code: "US")

    [["US", "98039", 3, "lower the quantity to 2"], ["US", "00901", 1, "ZIP code"], ["DE", "10115", 1, "country"], ["CA", "V6B 1A1", 1, "country"]].each do |country, postal_code, quantity, reason|
      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, option_id: paperback.external_id, price: 2000, quantity: }], postal_code:, country: }, as: :json

      expect(response).to have_http_status(422)
      expect(response.parsed_body.fetch("shipping_error")).to include(reason)
      expect(response.parsed_body).not_to have_key("shipping_rate_cents")
      expect(response.parsed_body).not_to have_key("buyer_currency_quote")
    end

    # Another address does not help when only the seller can solve it.
    quote_one_copy = -> do
      post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, option_id: paperback.external_id, price: 2000, quantity: 1 }], postal_code: "98039", country: "US" }, as: :json
      response.parsed_body["shipping_error"]
    end
    edition.update!(cover_status: "failed")
    expect(quote_one_copy.call).to eq("We can't print and ship #{@product.name} right now. Try again later.")

    edition.update!(cover_status: "passed")
    expect(quote_one_copy.call).to be_nil
    allow_any_instance_of(User).to receive(:has_stripe_account_connected?).and_return(true)
    expect(quote_one_copy.call).to eq("We can't print and ship #{@product.name} right now. Try again later.")
  end

  it "quotes the shipping of the printed copies in a bundle, the same as the charge" do
    allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
      "rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {}
    )
    Feature.activate_user(:printed_editions, @user)
    bundle = create(:product, user: @user, is_bundle: true, native_type: "bundle", price_cents: 100)
    [20, 35].each do |rate|
      book = create(:product, user: @user)
      book.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: rate, multiple_items_rate_cents: 5)
      paperback = create(:variant, variant_category: create(:variant_category, link: book), is_printed_edition: true)
      create(:bundle_product, bundle:, product: book, variant: paperback)
    end

    post "calculate_all", params: { products: [{ permalink: bundle.unique_permalink, price: 200, quantity: 2 }], postal_code: 98039, country: "US" }, as: :json
    purchase = build(:purchase, link: bundle.reload, seller: @user, quantity: 2, country: "United States")
    purchase.send(:calculate_shipping)

    expect(response.parsed_body["shipping_rate_cents"]).to eq(20 + 5 + 35 + 5)
    expect(purchase.shipping_cents).to eq(65)
  end

  it "converts each non-USD shipping rate term the same way the charge path does" do
    # Purchase#calculate_shipping calls calculate_shipping_rate with the product currency
    # (sum of per-term conversions). The surcharge path used to convert the summed listed
    # cents afterward, which disagrees by a cent for non-integer FX rates and made checkout
    # display a different shipping total than the charge booked.
    eur_product = create(:physical_product, user: @user, price_currency_type: Currency::EUR, price_cents: 1000)
    eur_product.shipping_destinations.destroy_all
    destination = create(
      :shipping_destination,
      country_code: Compliance::Countries::DEU.alpha2,
      one_item_rate_cents: 250,
      multiple_items_rate_cents: 200
    )
    eur_product.shipping_destinations << destination
    allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR).and_return("0.879624")

    expected_shipping_usd = destination.calculate_shipping_rate(quantity: 2, currency_type: Currency::EUR)
    expect(expected_shipping_usd).to eq(511)
    # convert(sum) of the listed one+multiple terms: the old surcharge path's answer.
    expect(destination.send(:get_usd_cents, Currency::EUR, 450)).to eq(512)

    purchase = build(
      :purchase,
      link: eur_product,
      seller: @user,
      quantity: 2,
      country: "Germany"
    )
    purchase.send(:calculate_shipping)
    expect(purchase.shipping_cents).to eq(expected_shipping_usd)

    post "calculate_all",
         params: {
           products: [{ permalink: eur_product.unique_permalink, price: 1137, quantity: 2 }],
           country: Compliance::Countries::DEU.alpha2
         },
         as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["shipping_rate_cents"]).to eq(purchase.shipping_cents)
  end

  context "when the listed price includes tax" do
    before do
      Feature.activate_user(TaxInclusivePricing::FEATURE, @user)
      create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false)
      @product.update!(price_cents: 10_00)
    end

    def surcharges_for(*products, country: "DE", postal_code: 10115, **params)
      products = [@product] if products.empty?
      products = products.map { |product| { permalink: product.unique_permalink, price: product.price_cents, quantity: 1 } } if products.first.is_a?(Link)
      post "calculate_all", params: { products:, country:, postal_code:, **params }, as: :json
      response.parsed_body
    end

    it "takes the tax out of the price and leaves the total at the listed price" do
      expect(surcharges_for).to include(expected_surcharge_response(has_vat_id_input: true, tax_included_cents: 1_67, subtotal: 10_00))
    end

    it "adds the tax on top when the feature is off for the seller" do
      Feature.deactivate_user(TaxInclusivePricing::FEATURE, @user)

      expect(surcharges_for).to include(expected_surcharge_response(has_vat_id_input: true, tax_cents: 2_00, subtotal: 10_00))
    end

    it "adds the tax on top when the seller has the setting off" do
      @user.update!(tax_inclusive_pricing_enabled: false)

      expect(surcharges_for).to include(expected_surcharge_response(has_vat_id_input: true, tax_cents: 2_00, subtotal: 10_00))
    end

    it "keeps the total at the listed price where no tax is collected" do
      expect(surcharges_for(country: "MA", postal_code: nil)).to include(expected_surcharge_response(subtotal: 10_00))
    end

    it "adds sales tax on top for a buyer in the United States" do
      allow_any_instance_of(SalesTaxCalculator).to receive(:calculate_with_taxjar).and_return(taxjar_result(price_cents: 10_00, tax_cents: 85))

      expect(surcharges_for(country: "US", postal_code: "98121")).to include(expected_surcharge_response(tax_cents: 85, subtotal: 10_00))
    end

    it "takes the tax off the price for a business with a valid tax ID" do
      allow_any_instance_of(VatValidationService).to receive(:process).and_return(true)

      result = surcharges_for(vat_id: "IE6388047V")

      expect(result).to include(expected_surcharge_response(vat_id_valid: true, subtotal: 8_33))
      expect(result["tax_removed_cents"]).to eq(1_67)
    end

    it "keeps each seller's rule in a cart with several sellers" do
      Feature.activate(TaxInclusivePricing::FEATURE)
      other_product = create(:product, price_cents: 10_00)
      other_product.user.update!(tax_inclusive_pricing_enabled: false)

      expect(surcharges_for(@product, other_product)).to include(
        expected_surcharge_response(has_vat_id_input: true, tax_cents: 2_00, tax_included_cents: 1_67, subtotal: 20_00)
      )
    end

    it "names the cart lines that have the tax inside the price or taken off it" do
      other_product = create(:product, price_cents: 10_00)
      lines = { "inside" => @product, "on top" => other_product }.map { |uid, product| { uid:, permalink: product.unique_permalink, price: 10_00, quantity: 1 } }

      expect(surcharges_for(*lines)).to include("tax_inclusive_line_uids" => ["inside"])
      expect(surcharges_for(*lines, country: "MA", postal_code: nil)).to include("tax_inclusive_line_uids" => [])

      allow_any_instance_of(VatValidationService).to receive(:process).and_return(true)
      expect(surcharges_for(*lines, vat_id: "IE6388047V")).to include("tax_inclusive_line_uids" => ["inside"])
    end

    it "charges the listed price of the first installment now" do
      create(:product_installment_plan, link: @product, number_of_installments: 3)

      result = surcharges_for({ permalink: @product.unique_permalink, price: 10_00, quantity: 1, pay_in_installments: true })

      expect(result).to include("subtotal" => 10_00, "tax_cents" => 0, "tax_included_cents" => 1_67, "charge_canonical_total_cents" => 3_34)
    end

    it "splits the listed price of a commission between the deposit and the completion" do
      @user.update!(created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
      commission = create(:commission_product, user: @user, price_cents: 16_00)

      expect(surcharges_for(commission)).to include(
        "subtotal" => 16_00,
        "tax_cents" => 0,
        "tax_included_cents" => 2_67,
        "charge_canonical_total_cents" => 8_00,
        "commission_completion_canonical_total_cents" => 8_00
      )
    end

    it "adds shipping on top of the listed price" do
      @physical_product.shipping_destinations << create(:shipping_destination, country_code: "DE", one_item_rate_cents: 5_00)

      expect(surcharges_for(@physical_product)).to include(
        expected_surcharge_response(shipping_rate_cents: 5_00, subtotal: @physical_product.price_cents)
      )
    end

    context "for a membership that already exists" do
      let(:product) { create(:membership_product, user: @user, price_cents: 5_00) }

      def surcharges_for_membership_sold(tax_inclusive:)
        original_purchase = create(:membership_purchase, link: product, price_cents: 5_00, was_priced_tax_inclusive: tax_inclusive)
        original_purchase.create_purchase_sales_tax_info!(country_code: "DE", ip_country_code: "DE")

        surcharges_for({ permalink: product.unique_permalink, price: 5_00, quantity: 1, subscription_id: original_purchase.subscription.external_id })
      end

      it "keeps the tax on top when the membership was sold that way" do
        expect(surcharges_for_membership_sold(tax_inclusive: false)).to include("subtotal" => 5_00, "tax_cents" => 1_00, "tax_included_cents" => 0)
      end

      it "keeps the tax in the price when the membership was sold that way and the feature is off now" do
        Feature.deactivate_user(TaxInclusivePricing::FEATURE, @user)

        expect(surcharges_for_membership_sold(tax_inclusive: true)).to include("subtotal" => 5_00, "tax_cents" => 0, "tax_included_cents" => 83)
      end
    end
  end

  context "for a subscription", :vcr do
    context "when original purchase was charged VAT" do
      before :each do
        setup_subscription_with_vat
      end

      context "and the buyer is in the EU" do
        it "uses the original purchase's location info" do
          post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 500, quantity: 1, subscription_id: @subscription.external_id }], postal_code: 10115, country: "DE" }, as: :json

          expect(response.parsed_body["tax_cents"]).to eq 100
        end
      end

      context "and the buyer is currently not in the EU" do
        it "still uses the original purchase's location info" do
          post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 500, quantity: 1, subscription_id: @subscription.external_id }], postal_code: 94_301, country: "US" }, as: :json

          expect(response.parsed_body["tax_cents"]).to eq 100
        end
      end
    end

    context "when original purchase was not charged VAT" do
      before :each do
        setup_subscription
      end

      it "uses the original purchase's location info" do
        post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 500, quantity: 1, subscription_id: @subscription.external_id }] }, as: :json

        expect(response.parsed_body["tax_cents"]).to eq 0
      end

      context "and the buyer is currently in the EU" do
        it "still uses the original purchase's location info" do
          post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 500, quantity: 1, subscription_id: @subscription.external_id }], postal_code: 10115, country: "DE" }, as: :json

          expect(response.parsed_body["tax_cents"]).to eq 0
          expect(response.parsed_body["tax_info"]).to be_nil
        end
      end
    end

    context "when original purchase had a VAT ID" do
      it "uses the VAT ID" do
        allow_any_instance_of(VatValidationService).to receive(:process).and_return(true)
        setup_subscription_with_vat(vat_id: "FR123456789")

        post "calculate_all", params: { products: [{ permalink: @product.unique_permalink, price: 500, quantity: 1, subscription_id: @subscription.external_id }] }, as: :json

        expect(response.parsed_body["tax_cents"]).to eq 0
        expect(response.parsed_body["vat_id_valid"]).to eq true
      end
    end
  end
end
