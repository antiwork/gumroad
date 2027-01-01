# frozen_string_literal: false

include CurrencyHelper

describe Purchase::CreateService, :vcr do
  let(:user) { create(:user) }
  let(:email) { "sahil@gumroad.com" }
  let(:buyer) { create(:user, email:) }
  let(:zip_code) { "12345" }

  def signed_buyer_currency_quote(seller:, product:, rate:, canonical_components: nil)
    charge = {
      "seller_id" => seller.id,
      "stripe_fx_quote_expires_at" => 30.minutes.from_now.iso8601,
      "listed_currency_rates" => { product.unique_permalink => rate },
      "listed_currency_codes" => { product.unique_permalink => product.price_currency_type.to_s.downcase },
    }
    if canonical_components.present?
      charge["canonical_line_components"] = canonical_components.is_a?(Array) ? canonical_components : { product.unique_permalink => canonical_components.stringify_keys }
    end
    payload = { "charges" => [charge] }
    Rails.application.message_verifier(Checkout::BuyerCurrencyQuote::TOKEN_PURPOSE).generate(payload)
  end

  let(:price) { 600 }
  let(:max_purchase_count) { nil }
  let(:product) { create(:product, user:, price_cents: price, max_purchase_count:) }
  let(:subscription_product) { create(:subscription_product, user:, price_cents: price) }
  let(:browser_guid) { SecureRandom.uuid }
  let(:successful_card_chargeable) do
    CardParamsHelper.build_chargeable(
      StripePaymentMethodHelper.success.with_zip_code(zip_code).to_stripejs_params,
      browser_guid
    )
  end
  let(:successful_paypal_chargeable) { build(:paypal_chargeable) }
  let(:failed_chargeable) do
    CardParamsHelper.build_chargeable(
      StripePaymentMethodHelper.decline.to_stripejs_params,
      browser_guid
    )
  end
  let(:base_params) do
    {
      purchase: {
        email:,
        quantity: 1,
        perceived_price_cents: price,
        ip_address: "0.0.0.0",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
        browser_guid:
      }
    }
  end
  let(:params) do
    base_params[:purchase].merge!(
      card_data_handling_mode: "stripejs.0",
      credit_card_zipcode: zip_code,
      chargeable: successful_card_chargeable
    )
    base_params
  end
  let(:paypal_params) do
    base_params[:purchase].merge!(
      chargeable: successful_paypal_chargeable
    )
    base_params
  end
  let(:native_paypal_params) do
    base_params[:purchase].merge!(
      chargeable: build(:native_paypal_chargeable)
    )
    base_params
  end
  let(:base_subscription_params) do
    base_params[:purchase].delete(:perceived_price_cents)
    base_params[:price_id] = subscription_product.prices.alive.first.external_id
    base_params
  end
  let(:subscription_params) do
    base_subscription_params[:purchase].merge!(
      card_data_handling_mode: "stripejs.0",
      credit_card_zipcode: zip_code,
      chargeable: successful_card_chargeable
    )
    base_subscription_params
  end
  let(:base_preorder_params) do
    base_params[:purchase][:is_preorder_authorization] = "true"
    base_params
  end
  let(:preorder_params) do
    base_preorder_params[:purchase].merge!(
      card_data_handling_mode: "stripejs.0",
      credit_card_zipcode: zip_code,
      chargeable: successful_card_chargeable
    )
    base_preorder_params
  end
  let(:paypal_preorder_params) do
    base_preorder_params[:purchase].merge!(
      chargeable: successful_paypal_chargeable
    )
    base_preorder_params
  end
  let(:shipping_params) do
    params[:purchase].merge!(
      full_name: "Edgar Gumstein",
      street_address: "123 Gum Road",
      country: "IR",
      state: "CA",
      city: "San Francisco",
      zip_code: "94117"
    )
    params
  end

  it "uses signed canonical tip components for a tipped non-USD quote" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 12_50,
        tip_cents: 1_26,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.tip.value_cents).to eq(1_00)
    expect(purchase.reload.tip.value_usd_cents).to eq(1_26)
    expect(purchase.total_transaction_cents).to eq(13_76)
  end

  it "converts a listed non-USD tip at the quote's locked rate when the live rate has drifted" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 12_50,
        tip_cents: 1_26,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    allow_any_instance_of(described_class).to receive(:get_usd_cents).and_wrap_original do |method, currency_type, quantity, **kwargs|
      kwargs = kwargs.merge(rate: 0.5) if kwargs[:rate].blank?
      method.call(currency_type, quantity, **kwargs)
    end

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.tip.value_cents).to eq(1_00)
    expect(purchase.tip.value_usd_cents).to eq(1_26)
    expect(purchase.total_transaction_cents).to eq(13_76)
  end

  it "accepts the preview EUR-listed tipped CAD quote shape" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 15_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8571",
      canonical_components: {
        price_cents: 17_50,
        tip_cents: 2_63,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 17_25),
        tip_cents: 2_25,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.tip.value_cents).to eq(2_25)
    expect(purchase.tip.value_usd_cents).to eq(2_63)
    expect(purchase.total_transaction_cents).to eq(20_13)
  end

  it "refuses signed canonical components when submit-time tip remaps to zero" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 12_50,
        tip_cents: 1_26,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        tip_cents: 0,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.tip).to be_nil
    expect(purchase.total_transaction_cents).to eq(12_50)
  end

  it "does not apply signed components when submit economics diverge from the quote" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 12_50,
        tip_cents: 1_26,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 20_00, quantity: 2),
        tip_cents: 0,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.total_transaction_cents).to eq(25_00)
  end

  it "does not apply signed components when only the aggregate non-tip total still matches" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 11_50,
        tip_cents: 1_26,
        seller_tax_cents: 1_00,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.tip.value_usd_cents).to eq(1_25)
    expect(purchase.tax_cents).to eq(0)
    expect(purchase.total_transaction_cents).not_to eq(13_76)
  end

  it "does not apply signed components when a slack-sized signed tip has no submitted tip" do
    user.update!(tipping_enabled: true)
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 10_00,
        tip_cents: 5,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        tip_cents: 0,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.tip).to be_nil
    expect(purchase.total_transaction_cents).to eq(10_00)
  end

  it "does not apply signed components when a slack-sized submitted tip has no signed tip" do
    user.update!(tipping_enabled: true)
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 10_00,
        tip_cents: 0,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_05),
        tip_cents: 5,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.tip.value_usd_cents).to eq(5)
    expect(purchase.total_transaction_cents).to eq(10_05)
  end

  it "does not apply signed components when a slack-sized seller tax has no submitted tax" do
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 9_95,
        tip_cents: 0,
        seller_tax_cents: 5,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.tax_cents).to eq(0)
    expect(purchase.total_transaction_cents).to eq(10_00)
  end

  it "does not apply signed components when slack-sized Gumroad tax has no submitted tax" do
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 9_95,
        tip_cents: 0,
        seller_tax_cents: 0,
        gumroad_tax_cents: 5,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.gumroad_tax_cents).to eq(0)
    expect(purchase.total_transaction_cents).to eq(10_00)
  end

  it "does not apply signed components when slack-sized shipping has no submitted shipping" do
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 9_95,
        tip_cents: 0,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 5,
      }
    )

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.shipping_cents).to eq(0)
    expect(purchase.total_transaction_cents).to eq(10_00)
  end

  it "does not erase newly submitted slack-sized Gumroad tax" do
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 10_00,
        tip_cents: 0,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )
    allow_any_instance_of(Purchase).to receive(:calculate_taxes) do |purchase|
      purchase.gumroad_tax_cents = 5
    end

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.gumroad_tax_cents).to eq(5)
    expect(purchase.total_transaction_cents).to eq(10_05)
  end

  it "does not erase newly submitted slack-sized shipping" do
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 10_00,
        tip_cents: 0,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )
    allow_any_instance_of(Purchase).to receive(:calculate_shipping) do |purchase|
      purchase.shipping_cents = 5
    end

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.shipping_cents).to eq(5)
    expect(purchase.total_transaction_cents).to eq(10_05)
  end

  it "refuses signed components on a USD line when submit-time tip is removed" do
    user.update!(tipping_enabled: true)
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: usd_product,
      rate: "1",
      canonical_components: {
        price_cents: 10_00,
        tip_cents: 1_00,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        tip_cents: 0,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
    expect(purchase.tip).to be_nil
    expect(purchase.total_transaction_cents).to eq(10_00)
  end

  it "accepts a tip_cents the client serialized as a string" do
    user.update!(tipping_enabled: true)
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: "100",
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.tip.value_cents).to eq(1_00)
  end

  it "treats a string tip_cents of \"0\" as no tip" do
    user.update!(tipping_enabled: true)
    usd_product = create(:product, user:, price_currency_type: Currency::USD, price_cents: 10_00)

    purchase, error = described_class.new(
      product: usd_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 10_00),
        tip_cents: "0",
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.tip).to be_nil
  end

  it "converts a string tip_cents on a listed-currency product at the quote's locked rate" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 12_50,
        tip_cents: 1_26,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: "100",
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.tip.value_cents).to eq(1_00)
    expect(purchase.reload.tip.value_usd_cents).to eq(1_26)
    expect(purchase.total_transaction_cents).to eq(13_76)
  end

  it "fails closed when repeated permalink rows cannot be bound by uid" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: [
        {
          "uid" => "line-a",
          "line_index" => 0,
          "permalink" => eur_product.unique_permalink,
          "price_cents" => 12_50,
          "tip_cents" => 1_26,
          "seller_tax_cents" => 0,
          "gumroad_tax_cents" => 0,
          "shipping_cents" => 0,
        },
        {
          "uid" => "line-b",
          "line_index" => 1,
          "permalink" => eur_product.unique_permalink,
          "price_cents" => 12_50,
          "tip_cents" => 1_27,
          "seller_tax_cents" => 0,
          "gumroad_tax_cents" => 0,
          "shipping_cents" => 0,
        },
      ]
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        buyer_currency_quote_line_index: 1,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
  end

  it "selects the matching signed components for repeated product rows by uid" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: [
        {
          "uid" => "line-a",
          "line_index" => 0,
          "permalink" => eur_product.unique_permalink,
          "price_cents" => 12_50,
          "tip_cents" => 1_26,
          "seller_tax_cents" => 0,
          "gumroad_tax_cents" => 0,
          "shipping_cents" => 0,
        },
        {
          "uid" => "line-b",
          "line_index" => 1,
          "permalink" => eur_product.unique_permalink,
          "price_cents" => 12_50,
          "tip_cents" => 1_27,
          "seller_tax_cents" => 0,
          "gumroad_tax_cents" => 0,
          "shipping_cents" => 0,
        },
      ]
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        buyer_currency_quote_line_uid: "line-b",
        buyer_currency_quote_line_index: 1,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.tip.value_usd_cents).to eq(1_27)
    expect(purchase.total_transaction_cents).to eq(13_77)
  end

  it "does not apply signed canonical components on a PayPal chargeable" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 12_50,
        tip_cents: 1_26,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(
          perceived_price_cents: 11_00,
          chargeable: successful_paypal_chargeable
        ),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.buyer_currency_quote_canonical_components).to be_nil
    expect(purchase.tip.value_usd_cents).to eq(1_23)
    expect(purchase.total_transaction_cents).not_to eq(13_76)
  end

  it "does not reprice a PayPal purchase at the leftover quote's locked listed rate" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: {
        price_cents: 12_50,
        tip_cents: 1_26,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0,
      }
    )

    allow_any_instance_of(described_class).to receive(:get_usd_cents).and_wrap_original do |method, currency_type, quantity, **kwargs|
      kwargs = kwargs.merge(rate: 0.5) if kwargs[:rate].blank?
      method.call(currency_type, quantity, **kwargs)
    end
    allow_any_instance_of(Purchase).to receive(:get_usd_cents).and_wrap_original do |method, currency_type, quantity, **kwargs|
      kwargs = kwargs.merge(rate: 0.5) if kwargs[:rate].blank?
      method.call(currency_type, quantity, **kwargs)
    end

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(
          perceived_price_cents: 11_00,
          chargeable: successful_paypal_chargeable
        ),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to be_nil
    expect(purchase.buyer_currency_quote_canonical_components).to be_nil
    expect(purchase.tip.value_usd_cents).to eq(2_00)
    expect(purchase.rate_converted_to_usd).not_to eq("0.8")
  end

  it "fails closed when signed quote components cannot be bound to this line" do
    user.update!(tipping_enabled: true)
    eur_product = create(:product, user:, price_currency_type: Currency::EUR, price_cents: 10_00)
    quote = signed_buyer_currency_quote(
      seller: user,
      product: eur_product,
      rate: "0.8",
      canonical_components: [
        {
          "uid" => "line-a",
          "line_index" => 0,
          "permalink" => eur_product.unique_permalink,
          "price_cents" => 12_50,
          "tip_cents" => 1_26,
          "seller_tax_cents" => 0,
          "gumroad_tax_cents" => 0,
          "shipping_cents" => 0,
        },
        {
          "uid" => "line-b",
          "line_index" => 1,
          "permalink" => eur_product.unique_permalink,
          "price_cents" => 12_50,
          "tip_cents" => 1_27,
          "seller_tax_cents" => 0,
          "gumroad_tax_cents" => 0,
          "shipping_cents" => 0,
        },
      ]
    )

    purchase, error = described_class.new(
      product: eur_product,
      params: {
        purchase: base_params.fetch(:purchase).merge(perceived_price_cents: 11_00),
        tip_cents: 1_00,
        buyer_currency_quote: quote,
        buyer_currency_quote_line_uid: "line-b",
        buyer_currency_quote_line_index: 0,
        is_part_of_combined_charge: true,
      },
      buyer:
    ).perform

    expect(error).to eq(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
  end

  it "creates a purchase and sets the proper state" do
    expect do
      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.purchase_state).to eq "successful"
      expect(purchase.card_country).to be_present
      expect(purchase.stripe_fingerprint).to be_present
      expect(purchase.reload.succeeded_at).to be_present
      expect(purchase.ip_address).to eq "0.0.0.0"
      expect(purchase.session_id).to eq "a107d0b7ab5ab3c1eeb7d3aaf9792977"
      expect(purchase.card_data_handling_mode).to eq CardDataHandlingMode::TOKENIZE_VIA_STRIPEJS
      expect(purchase.purchase_refund_policy.title).to eq(product.user.refund_policy.title)
      expect(purchase.purchase_refund_policy.fine_print).to eq(product.user.refund_policy.fine_print)
    end.to change { Purchase.count }.by 1
  end

  it "sets the buyer when provided" do
    purchase, _ = Purchase::CreateService.new(
      product:,
      params:,
      buyer:
    ).perform

    expect(purchase.purchaser).to eq buyer
  end

  describe "attaching a guest purchase to the account with the same email" do
    let(:free_product) { create(:product, user:, price_cents: 0) }
    let(:guest_params) do
      {
        purchase: {
          email: account.email,
          quantity: 1,
          perceived_price_cents: 0,
          ip_address: "0.0.0.0",
          session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
          is_mobile: false,
          browser_guid:,
        }
      }
    end

    context "when the account has confirmed the email" do
      let(:account) { create(:user) }

      it "attaches the purchase to the account" do
        purchase, error = Purchase::CreateService.new(product: free_product, params: guest_params).perform

        expect(error).to be_nil
        expect(purchase.purchaser).to eq account
      end
    end

    context "when the account has not confirmed the email" do
      let(:account) { create(:unconfirmed_user) }

      it "leaves the purchase unattached" do
        purchase, error = Purchase::CreateService.new(product: free_product, params: guest_params).perform

        expect(error).to be_nil
        expect(purchase).to be_successful
        expect(purchase.purchaser).to be_nil
      end
    end
  end

  context "when the product has a product refund policy enabled" do
    before do
      product.user.update!(refund_policy_enabled: false)
      product.update!(product_refund_policy_enabled: true)
    end

    context "when the refund policy has a fine print" do
      let!(:refund_policy) do
        create(:product_refund_policy, fine_print: "This is a product-level refund policy", product:, seller: user)
      end

      it "saves product refund policy fine print on purchase" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(purchase.purchase_refund_policy.max_refund_period_in_days).to eq(30)
        expect(purchase.purchase_refund_policy.title).to eq("30-day money back guarantee")
        expect(purchase.purchase_refund_policy.fine_print).to eq("This is a product-level refund policy")
      end

      context "when the account-level refund policy is enabled" do
        before do
          user.refund_policy.update!(fine_print: "This is an account-level refund policy")
          user.update!(refund_policy_enabled: true)
        end

        it "saves the seller-level refund policy" do
          purchase, _ = Purchase::CreateService.new(
            product:,
            params:,
            buyer:
          ).perform

          expect(purchase.purchase_refund_policy.max_refund_period_in_days).to eq(30)
          expect(purchase.purchase_refund_policy.title).to eq("30-day money back guarantee")
          expect(purchase.purchase_refund_policy.fine_print).to eq("This is an account-level refund policy")
        end

        context "when seller_refund_policy_disabled_for_all feature flag is set to true" do
          before do
            Feature.activate(:seller_refund_policy_disabled_for_all)
          end

          it "saves product refund policy fine print on purchase" do
            purchase, _ = Purchase::CreateService.new(
              product:,
              params:,
              buyer:
            ).perform

            expect(purchase.purchase_refund_policy.title).to eq("30-day money back guarantee")
            expect(purchase.purchase_refund_policy.fine_print).to eq("This is a product-level refund policy")
          end
        end
      end
    end

    context "when the refund policy record is missing despite the flag being enabled" do
      it "does not build a purchase refund policy and does not raise" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(error).to be_nil
        expect(purchase.purchase_refund_policy).to be_nil
      end
    end

    context "when the refund policy has no fine print" do
      let!(:refund_policy) do
        create(:product_refund_policy, fine_print: "", product:, seller: user)
      end

      it "saves product refund policy title on purchase" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(purchase.purchase_refund_policy.max_refund_period_in_days).to eq(30)
        expect(purchase.purchase_refund_policy.title).to eq("30-day money back guarantee")
        expect(purchase.purchase_refund_policy.fine_print).to eq(nil)
      end

      context "when the account-level refund policy is enabled" do
        before do
          user.refund_policy.update!(max_refund_period_in_days: 0)
          user.update!(refund_policy_enabled: true)
        end

        it "saves the seller-level refund policy" do
          purchase, _ = Purchase::CreateService.new(
            product:,
            params:,
            buyer:
          ).perform

          expect(purchase.purchase_refund_policy.max_refund_period_in_days).to eq(0)
          expect(purchase.purchase_refund_policy.title).to eq("No refunds allowed")
          expect(purchase.purchase_refund_policy.fine_print).to eq(nil)
        end
      end
    end
  end

  it "validates accepted-offer prices with variants, quantity, and tip" do
    offered_product = create(:product_with_digital_versions, user:, price_cents: 100)
    variant = offered_product.alive_variants.first
    variant.update!(price_difference_cents: 200)
    offer_code = create(:offer_code, user:, products: [offered_product], amount_cents: 100)
    purchase = build(:purchase, link: offered_product, quantity: 2, perceived_price_cents: 450)
    purchase.variant_attributes = [variant]
    accepted_offer_params = { purchase: { perceived_price_cents: 450 }, tip_cents: 50 }
    service = described_class.new(product: offered_product, params: accepted_offer_params, buyer:)
    service.purchase = purchase

    expect(service.send(:perceived_price_matches_accepted_offer?, offer_code)).to be(true)
    expect(purchase.offer_code).to be_nil
  end

  context "when the purchase has an upsell" do
    let(:product) { create(:product_with_digital_versions, user:) }
    let(:upsell) { create(:upsell, seller: user, product:) }
    let!(:upsell_variant) { create(:upsell_variant, upsell:, selected_variant: product.alive_variants.first, offered_variant: product.alive_variants.second) }

    before do
      params[:variants] = [product.alive_variants.second.external_id]
      params[:purchase][:perceived_price_cents] = 100
      params[:accepted_offer] = {
        id: upsell.external_id,
        original_product_id: product.external_id,
        original_variant_id: product.alive_variants.first.external_id,
      }
    end

    context "when the upsell is valid" do
      it "creates an upsell purchase record" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(purchase.upsell_purchase.upsell).to eq(upsell)
        expect(purchase.upsell_purchase.upsell_variant).to eq(upsell_variant)
        expect(purchase.upsell_purchase.selected_product).to eq(product)
        expect(error).to be_nil
      end
    end

    context "when the upsell is paused" do
      before do
        upsell.update!(paused: true)
      end

      it "returns an error" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(error).to eq("Sorry, this offer is no longer available.")
        expect(purchase.error_code).to eq(PurchaseErrorCode::ACCEPTED_OFFER_UNAVAILABLE)
      end
    end

    context "when the upsell variant doesn't exist" do
      before do
        params[:accepted_offer][:original_variant_id] = "invalid"
      end

      it "returns an error" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform
        expect(error).to eq("The upsell purchase must have an associated upsell variant.")
        expect(purchase.error_code).to eq(PurchaseErrorCode::ACCEPTED_OFFER_UNAVAILABLE)
      end
    end
  end

  context "when a cross-sell offers an affiliated product" do
    let(:seller) { create(:user) }
    let(:selected_product) { create(:product, user: seller) }
    let(:product) { create(:product, user:, price_cents: 1000) }
    let(:owner_code) { create(:offer_code, user:, products: [product], code: "half", amount_cents: nil, amount_percentage: 50) }
    let!(:affiliate) { create(:direct_affiliate, seller: user, affiliate_user: seller, affiliate_basis_points: 3000, products: [product]) }
    let(:cross_sell) { create(:upsell, seller:, product:, selected_products: [selected_product], offer_code: owner_code, cross_sell: true) }

    before do
      Feature.activate_user(:affiliate_cross_sells, seller)
      params[:purchase].merge!(perceived_price_cents: 500, affiliate_id: affiliate.id)
      params[:accepted_offer] = { id: cross_sell.external_id, original_product_id: selected_product.external_id }
      params[:cart_items] = [{ permalink: product.unique_permalink, price_cents: 500 }, { permalink: selected_product.unique_permalink, price_cents: 100 }]
    end

    def perform
      Purchase::CreateService.new(product:, params:, buyer:).perform
    end

    it "sells the owner's product at the owner's discount and credits the seller's commission" do
      purchase, error = perform

      expect(error).to be_nil
      expect(purchase).to have_attributes(seller: user, price_cents: 500, offer_code: owner_code, affiliate:)
      expect(purchase.upsell_purchase.upsell).to eq(cross_sell)
      expect(purchase.affiliate_credit_cents).to eq(106)
    end

    it "credits the seller's commission beside the product's collaborator" do
      collaborator = create(:collaborator, seller: user, products: [product])

      purchase, error = perform

      expect(error).to be_nil
      expect(purchase).to have_attributes(affiliate: collaborator, direct_affiliate: affiliate)
      expect(purchase.direct_affiliate_credit_cents).to be_positive
      expect(purchase.own_affiliate_credit_cents).to be_positive
    end

    it "refuses the offer once the affiliation has ended" do
      affiliate.mark_deleted!

      purchase, error = perform
      expect(error).to eq("Sorry, this offer is no longer available.")
      expect(purchase.error_code).to eq(PurchaseErrorCode::ACCEPTED_OFFER_UNAVAILABLE)
    end

    it "does not apply the owner's code after it is used up" do
      owner_code.update!(max_purchase_count: 1)
      create(:free_purchase, link: product, offer_code: owner_code)

      purchase, error = perform
      expect(error).to be_present
      expect(purchase.offer_code).to be_nil
    end

    it "matches a universal cross-sell against the offering seller's products" do
      cross_sell.update!(universal: true, selected_products: [])
      params[:cart_items] = [{ permalink: product.unique_permalink, price_cents: 500 }, { permalink: create(:product, user:).unique_permalink, price_cents: 100 }]

      _, error = perform
      expect(error).to eq("The cart does not have any products to which the upsell applies.")
    end
  end

  context "when the purchase has a cross-sell" do
    let(:selected_product) { create(:product, user:) }
    let(:product) { create(:product_with_digital_versions, user:) }
    let(:cross_sell) { create(:upsell, seller: user, product:, variant: product.alive_variants.first, selected_products: [selected_product], offer_code: create(:offer_code, user:, products: [product]), cross_sell: true) }

    before do
      params[:purchase][:perceived_price_cents] = 0
      params[:variants] = [product.alive_variants.first.external_id]
      params[:accepted_offer] = {
        id: cross_sell.external_id,
        original_product_id: selected_product.external_id,
      }
      params[:cart_items] = [
        {
          permalink: product.unique_permalink,
          price_cents: 0,
        },
        {
          permalink: selected_product.unique_permalink,
          price_cents: 0,
        }
      ]
    end

    context "when the cross-sell is valid" do
      it "creates an upsell purchase record" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(purchase.upsell_purchase.upsell).to eq(cross_sell)
        expect(purchase.upsell_purchase.upsell_variant).to eq(nil)
        expect(purchase.upsell_purchase.selected_product).to eq(selected_product)
        expect(purchase.offer_code).to eq(cross_sell.offer_code)
        expect(purchase.purchase_offer_code_discount.offer_code).to eq(cross_sell.offer_code)
        expect(purchase.purchase_offer_code_discount.offer_code_amount).to eq(100)
        expect(purchase.purchase_offer_code_discount.offer_code_is_percent?).to eq(false)
        expect(purchase.purchase_offer_code_discount.pre_discount_minimum_price_cents).to eq(100)
        expect(error).to be_nil
      end
    end

    context "when the cross-sell offer code is only for existing customers" do
      let(:ownership_product) { create(:product, user:) }
      let(:existing_customer_offer_code) do
        create(:percentage_offer_code,
               user:,
               products: [product],
               ownership_products: [ownership_product],
               existing_customers_only: true,
               amount_percentage: 1)
      end
      let(:cross_sell) { create(:upsell, seller: user, product:, variant: product.alive_variants.first, selected_products: [selected_product], offer_code: existing_customer_offer_code, cross_sell: true) }

      before do
        product.update!(price_cents: 0)
        params[:purchase][:perceived_price_cents] = 0
      end

      it "creates the cross-sell purchase without applying the ineligible offer code",
         vcr: { cassette_name: "Purchase_CreateService/when_the_purchase_has_a_cross-sell/when_the_cross-sell_is_valid/creates_an_upsell_purchase_record" } do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(purchase.upsell_purchase.upsell).to eq(cross_sell)
        expect(purchase.upsell_purchase.selected_product).to eq(selected_product)
        expect(purchase.offer_code).to be_nil
        expect(purchase.purchase_offer_code_discount).to be_nil
        expect(error).to be_nil
      end
    end

    context "when the selected product isn't in the cart" do
      before do
        params[:cart_items] = [{ permalink: product.unique_permalink, price_cents: 0 }]
      end

      it "returns an error" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(error).to eq("The cart does not have any products to which the upsell applies.")
        expect(purchase.error_code).to eq(PurchaseErrorCode::ACCEPTED_OFFER_UNAVAILABLE)
      end

      context "when the cross-sell is a replacement cross-sell" do
        before do
          cross_sell.update!(replace_selected_products: true)
        end

        it "creates an upsell purchase record" do
          purchase, error = Purchase::CreateService.new(
            product:,
            params:,
            buyer:
          ).perform

          expect(purchase.upsell_purchase.upsell).to eq(cross_sell)
          expect(purchase.upsell_purchase.upsell_variant).to eq(nil)
          expect(purchase.upsell_purchase.selected_product).to eq(selected_product)
          expect(purchase.offer_code).to eq(cross_sell.offer_code)
          expect(purchase.purchase_offer_code_discount.offer_code).to eq(cross_sell.offer_code)
          expect(purchase.purchase_offer_code_discount.offer_code_amount).to eq(100)
          expect(purchase.purchase_offer_code_discount.offer_code_is_percent?).to eq(false)
          expect(purchase.purchase_offer_code_discount.pre_discount_minimum_price_cents).to eq(100)
          expect(error).to be_nil
        end
      end
    end

    context "when the purchase already has an offer code" do
      let(:existing_offer_code) { create(:offer_code, user:, products: [product], amount_cents: 200, code: "existing789") }

      before do
        params[:purchase][:offer_code] = existing_offer_code
      end

      it "retains the existing offer code instead of using the upsell offer code" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(purchase.upsell_purchase.upsell).to eq(cross_sell)
        expect(purchase.upsell_purchase.selected_product).to eq(selected_product)
        expect(purchase.offer_code).to eq(existing_offer_code)
        expect(purchase.purchase_offer_code_discount.offer_code).to eq(existing_offer_code)
        expect(purchase.purchase_offer_code_discount.offer_code_amount).to eq(200)
        expect(error).to be_nil
      end
    end
  end

  describe "bundle purchases" do
    let(:product) { create(:product, :bundle) }

    context "when the bundle's products have not changed" do
      before do
        product.bundle_products.create(product: create(:product, user: product.user), deleted_at: Time.current)
        params[:purchase][:perceived_price_cents] = 100
        params[:bundle_products] = [
          {
            product_id: product.bundle_products.first.product.external_id,
            variant_id: nil,
            quantity: 1,
          },
          {
            product_id: product.bundle_products.second.product.external_id,
            variant_id: nil,
            quantity: 1,
          }
        ]
      end

      it "creates a purchase" do
        purchase, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(error).to be_nil
        expect(purchase.purchase_state).to eq("successful")
        expect(purchase.is_bundle_purchase?).to eq(true)
      end
    end

    context "when the bundle's products have changed" do
      before do
        params[:purchase][:perceived_price_cents] = 100
        params[:bundle_products] = [
          {
            product_id: product.bundle_products.first.product.external_id,
            variant_id: nil,
            quantity: 1,
          }
        ]
      end

      it "returns an error" do
        _, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(error).to eq("The bundle's contents have changed. Please refresh the page!")
      end
    end

    context "when the client does not submit the bundle contents" do
      before do
        params[:purchase][:perceived_price_cents] = 100
        params.delete(:bundle_products)
      end

      it "returns an error instead of raising" do
        _, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer:
        ).perform

        expect(error).to eq("The bundle's contents have changed. Please refresh the page!")
      end
    end

    context "when a component product is sold out" do
      # The component is taken to its cap by real sales rather than by setting the counter directly,
      # so remaining_for_sale_count is derived the same way it is in production.
      let(:sold_out_component) { product.bundle_products.second.product }

      before do
        params[:purchase][:perceived_price_cents] = 100
        params[:bundle_products] = product.bundle_products.alive.map do |bundle_product|
          { product_id: bundle_product.product.external_id, variant_id: nil, quantity: bundle_product.quantity }
        end
        sold_out_component.update!(max_purchase_count: 1, sales_count_for_inventory_cache: 1)
      end

      it "fails the whole bundle purchase before charging, naming the unavailable component" do
        purchase, error = Purchase::CreateService.new(product:, params:, buyer:).perform

        expect(error).to eq("#{sold_out_component.name} is no longer available in the quantity this bundle includes. Please refresh the page!")
        expect(purchase).not_to be_persisted
        expect(purchase.charge_intent).to be_nil
        # The whole point: no child row is minted for any component, not just the exhausted one.
        expect(purchase.product_purchases).to be_empty
      end
    end

    context "when a component product has enough inventory left" do
      before do
        params[:purchase][:perceived_price_cents] = 100
        params[:bundle_products] = product.bundle_products.alive.map do |bundle_product|
          { product_id: bundle_product.product.external_id, variant_id: nil, quantity: bundle_product.quantity }
        end
        product.bundle_products.second.product.update!(max_purchase_count: 5)
      end

      it "creates the purchase" do
        purchase, error = Purchase::CreateService.new(product:, params:, buyer:).perform

        expect(error).to be_nil
        expect(purchase.purchase_state).to eq("successful")
      end
    end

    context "when a component's variant has stock but the component's product-wide cap is exhausted" do
      let(:versioned_component) { product.bundle_products.second.product }
      let(:variant_category) { create(:variant_category, link: versioned_component) }
      let(:component_variant) { create(:variant, variant_category:, max_purchase_count: 5) }

      before do
        product.bundle_products.second.update!(variant: component_variant)
        # Product-wide cap exhausted while the selected variant itself still has room —
        # checking only variant.quantity_left would miss this and let the sale through.
        versioned_component.update!(max_purchase_count: 1, sales_count_for_inventory_cache: 1)

        params[:purchase][:perceived_price_cents] = 100
        params[:bundle_products] = product.bundle_products.alive.map do |bundle_product|
          { product_id: bundle_product.product.external_id, variant_id: bundle_product.variant&.external_id, quantity: bundle_product.quantity }
        end
      end

      it "fails the whole bundle purchase before charging" do
        purchase, error = Purchase::CreateService.new(product:, params:, buyer:).perform

        expect(error).to eq("#{versioned_component.name} is no longer available in the quantity this bundle includes. Please refresh the page!")
        expect(purchase).not_to be_persisted
        expect(purchase.product_purchases).to be_empty
      end
    end
  end

  context "when the discount code has a minimum amount" do
    let(:seller) { create(:named_seller) }
    let(:product1) { create(:product, name: "Product 1", user: seller) }
    let(:product2) { create(:product, name: "Product 2", user: seller) }
    let(:product3) { create(:product, name: "Product 3", user: seller) }
    let(:offer_code) { create(:offer_code, user: seller, products: [product1, product3], minimum_amount_cents: 200) }

    context "when the cart items meet the minimum amount" do
      before do
        params[:purchase][:perceived_price_cents] = 0
        params[:cart_items] = [
          {
            permalink: product1.unique_permalink,
            price_cents: 100,
          },
          {
            permalink: product3.unique_permalink,
            price_cents: 100,
          }
        ]
        params[:purchase][:discount_code] = offer_code.code
      end

      it "creates the purchase" do
        purchase, error = Purchase::CreateService.new(
          product: product1,
          params:,
          buyer:
        ).perform

        expect(purchase.offer_code).to eq(offer_code)
        expect(purchase.link).to eq(product1)
        expect(error).to be_nil
      end
    end

    context "when an ineligible option leaves the cart below the minimum amount" do
      let(:category) { create(:variant_category, link: product1) }
      let(:eligible_option) { create(:variant, variant_category: category) }
      let(:ineligible_option) { create(:variant, variant_category: category) }

      before do
        offer_code.update!(minimum_amount_cents: 200, variants: [eligible_option])
        params[:purchase][:perceived_price_cents] = 0
        params[:purchase][:discount_code] = offer_code.code
        params[:cart_items] = [
          {
            permalink: product1.unique_permalink,
            price_cents: 100,
            variants: [eligible_option.external_id],
          },
          {
            permalink: product1.unique_permalink,
            price_cents: 100,
            variants: [ineligible_option.external_id],
          }
        ]
      end

      it "refuses the code instead of counting the ineligible option's spend" do
        _, error = Purchase::CreateService.new(
          product: product1,
          params:,
          buyer:
        ).perform

        expect(error).to eq("Sorry, you have not met the offer code's minimum amount.")
      end
    end

    context "when a universal code's cart holds another seller's products" do
      let(:other_seller) { create(:user) }
      let(:other_product) { create(:product, name: "Other seller's product", user: other_seller, price_cents: 1_000) }
      let(:universal_offer_code) { create(:universal_offer_code, user: seller, minimum_amount_cents: 200) }

      before do
        params[:purchase][:perceived_price_cents] = 0
        params[:purchase][:discount_code] = universal_offer_code.code
        params[:cart_items] = [
          {
            permalink: product1.unique_permalink,
            price_cents: 100,
          },
          {
            permalink: other_product.unique_permalink,
            price_cents: 1_000,
          }
        ]
      end

      it "refuses the code instead of counting another creator's spend toward the minimum" do
        _, error = Purchase::CreateService.new(
          product: product1,
          params:,
          buyer:
        ).perform

        expect(error).to eq("Sorry, you have not met the offer code's minimum amount.")
      end

      it "accepts the code once the seller's own items reach the minimum" do
        params[:cart_items] = [
          {
            permalink: product1.unique_permalink,
            price_cents: 100,
          },
          {
            permalink: product3.unique_permalink,
            price_cents: 100,
          },
          {
            permalink: other_product.unique_permalink,
            price_cents: 1_000,
          }
        ]

        purchase, error = Purchase::CreateService.new(
          product: product1,
          params:,
          buyer:
        ).perform

        expect(error).to be_nil
        expect(purchase.offer_code).to eq(universal_offer_code)
      end
    end

    context "when the cart items don't meet the minimum amount" do
      before do
        params[:purchase][:perceived_price_cents] = 0
        params[:cart_items] = [
          {
            permalink: product1.unique_permalink,
            price_cents: 100,
          },
          {
            permalink: product2.unique_permalink,
            price_cents: 100,
          }
        ]
        params[:purchase][:discount_code] = offer_code.code
      end

      it "creates the purchase" do
        _, error = Purchase::CreateService.new(
          product: product1,
          params:,
          buyer:
        ).perform

        expect(error).to eq("Sorry, you have not met the offer code's minimum amount.")
      end
    end
  end

  context "for failed purchase" do
    it "creates a purchase and sets the proper state" do
      params[:purchase][:chargeable] = failed_chargeable

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.purchase_state).to eq "failed"
      expect(purchase.card_country).to be_present
      expect(purchase.stripe_fingerprint).to be_present
    end

    it "does not enqueue activate integrations worker" do
      params[:purchase][:chargeable] = failed_chargeable

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.purchase_state).to eq "failed"
      expect(ActivateIntegrationsWorker.jobs.size).to eq(0)
    end

    describe "handling of unexpected errors" do
      context "when a rate limit error occurs" do
        it "does not leave the purchase in in_progress state" do
          expect do
            expect do
              expect do
                expect(Stripe::PaymentIntent).to receive(:create).and_raise(Stripe::RateLimitError)
                Purchase::CreateService.new(product:, params:).perform
              end.to raise_error(ChargeProcessorError)
            end.to change { Purchase.failed.count }.by(1)
          end.not_to change { Purchase.in_progress.count }
        end
      end

      context "when a generic Stripe error occurs" do
        it "does not leave the purchase in in_progress state" do
          expect do
            expect(Stripe::PaymentIntent).to receive(:create).and_raise(Stripe::IdempotencyError)
            purchase, _ = Purchase::CreateService.new(product:, params:).perform
            expect(purchase.purchase_state).to eq("failed")
          end.not_to change { Purchase.in_progress.count }
        end
      end

      context "when a generic Braintree error occurs" do
        it "does not leave the purchase in in_progress state" do
          expect do
            expect(Braintree::Transaction).to receive(:sale).and_raise(Braintree::BraintreeError)
            purchase, _ = Purchase::CreateService.new(product:, params: paypal_params).perform
            expect(purchase.purchase_state).to eq("failed")
          end.not_to change { Purchase.in_progress.count }
        end
      end

      context "when a PayPal connection error occurs" do
        it "does not leave the purchase in in_progress state" do
          create(:merchant_account_paypal, user: product.user, charge_processor_merchant_id: "CJS32DZ7NDN5L", currency: "gbp")

          expect do
            expect_any_instance_of(PayPal::PayPalHttpClient).to receive(:execute).and_raise(PayPalHttp::HttpError.new(418, OpenStruct.new(details: [OpenStruct.new(description: "IO Error")]), nil))
            purchase, _ = Purchase::CreateService.new(product:, params: native_paypal_params).perform
            expect(purchase.purchase_state).to eq("failed")
          end.not_to change { Purchase.in_progress.count }
        end
      end

      context "when unexpected runtime error occurs mid purchase" do
        it "does not leave the purchase in in_progress state" do
          expect do
            expect do
              expect do
                expect_any_instance_of(Purchase).to receive(:charge!).and_raise(RuntimeError)
                Purchase::CreateService.new(product:, params: paypal_params).perform
              end.to raise_error(RuntimeError)
            end.to change { Purchase.failed.count }.by(1)
          end.not_to change { Purchase.in_progress.count }
        end
      end
    end
  end

  it "enqueues activate integrations worker if purchase succeeds" do
    purchase, _ = Purchase::CreateService.new(product:, params:).perform

    expect(purchase.purchase_state).to eq("successful")
    expect(ActivateIntegrationsWorker).to have_enqueued_sidekiq_job(purchase.id)
  end

  it "saves the users locale in json_data" do
    params[:purchase][:locale] = "de"

    purchase, _ = Purchase::CreateService.new(product:, params:).perform

    expect(purchase.locale).to eq "de"
  end

  describe "purchases that require SCA" do
    describe "preorder" do
      let(:product_in_preorder) { create(:product, user:, price_cents: price, is_in_preorder_state: true) }
      let!(:preorder_product) { create(:preorder_link, link: product_in_preorder) }

      before do
        allow_any_instance_of(StripeSetupIntent).to receive(:requires_action?).and_return(true)
      end

      it "creates an in_progress purchase and scheduled a job to check for abandoned SCA later" do
        expect do
          expect do
            purchase, _ = Purchase::CreateService.new(product: product_in_preorder, params: preorder_params).perform

            expect(purchase.purchase_state).to eq "in_progress"
            expect(purchase.preorder.state).to eq "in_progress"
            expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(purchase.id)
          end.to change(Purchase, :count).by(1)
        end.to change(Preorder, :count).by(1)
      end
    end

    describe "classic product" do
      before do
        allow_any_instance_of(StripeChargeIntent).to receive(:requires_action?).and_return(true)
      end

      it "creates an in_progress purchase and scheduled a job to check for abandoned SCA later" do
        expect do
          purchase, _ = Purchase::CreateService.new(product:, params:).perform

          expect(purchase.purchase_state).to eq "in_progress"
          expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(purchase.id)
        end.to change { Purchase.count }.by 1
      end
    end

    describe "membership" do
      before do
        allow_any_instance_of(StripeChargeIntent).to receive(:requires_action?).and_return(true)
      end

      it "creates an in_progress purchase and renders a proper response" do
        expect do
          expect do
            purchase, _ = Purchase::CreateService.new(product: subscription_product, params: subscription_params).perform

            expect(purchase.purchase_state).to eq "in_progress"
            expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(purchase.id)
          end.to change(Purchase.in_progress, :count).by(1)
        end.not_to change(Subscription, :count)
      end
    end
  end

  describe "perceived_price_cents" do
    context "when present" do
      it "sets the purchase's perceived_price_cents" do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.perceived_price_cents).to eq 600
      end
    end

    context "when absent" do
      it "sets the purchase's perceived_price_cents to nil" do
        params[:purchase][:perceived_price_cents] = nil

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.perceived_price_cents).to be_nil
      end
    end
  end

  describe "is_mobile" do
    it "sets is_mobile to `false` if not mobile" do
      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.is_mobile).to be false
    end

    it "sets is_mobile to `true` if is mobile" do
      params[:purchase][:is_mobile] = true

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.is_mobile).to be true
    end
  end

  describe "multi_buy" do
    it "sets is_multi_buy field to true if purchase is part of multi-buy" do
      params[:purchase][:is_multi_buy] = "true"

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.is_multi_buy).to be true
    end

    it "sets is_multi_buy field to false if purchase is not part of multi-buy" do
      params[:purchase][:is_multi_buy] = nil

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.is_multi_buy).to be false
    end
  end

  describe "expiry fields" do
    it "allows a bad expiry_date" do
      _, error = Purchase::CreateService.new(
        product:,
        params: params.merge(expiry_date: "01/01/2011")
      ).perform

      expect(error).to be_nil
    end

    it "accepts 4 digit expiry year and does not prepend it with 20" do
      params[:expiry_date] = "12/2023"

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.purchase_state).to eq "successful"
      expect(purchase.card_expiry_month).to eq 12
      expect(purchase.card_expiry_year).to eq 2023
    end

    context "with expiry date field instead of month and year" do
      it "accepts expiry date in one field" do
        params[:expiry_month] = params[:expiry_year] = ""
        params[:expiry_date] = "12/23"

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(purchase.card_expiry_month).to eq 12
        expect(purchase.card_expiry_year).to eq 2023
      end

      it "accepts 5 digit expiry date field with spaces and dash" do
        params[:expiry_month] = params[:expiry_year] = ""
        params[:expiry_date] = "12 - 23"

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(purchase.card_expiry_month).to eq 12
        expect(purchase.card_expiry_year).to eq 2023
      end
    end
  end

  context "when the user has a different currency" do
    it "uses the quote-bound rate for physical shipping" do
      physical_product = create(
        :physical_product,
        user:,
        price_currency_type: Currency::EUR,
        price_cents: 10_00
      )
      physical_product.shipping_destinations.destroy_all
      physical_product.shipping_destinations << create(
        :shipping_destination,
        country_code: Compliance::Countries::DEU.alpha2,
        one_item_rate_cents: 250,
        multiple_items_rate_cents: 200
      )
      quote_params = base_params.deep_dup
      quote_params[:purchase].merge!(
        perceived_price_cents: 10_00,
        full_name: "Buyer Example",
        street_address: "123 Example Street",
        city: "Berlin",
        country: Compliance::Countries::DEU.alpha2,
        state: "BE",
        zip_code: "10115"
      )
      quote_params[:is_part_of_combined_charge] = true
      quote_params[:buyer_currency_quote] = signed_buyer_currency_quote(
        seller: user,
        product: physical_product,
        rate: "0.9"
      )
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(Currency::EUR).and_return("0.8")

      purchase, _ = Purchase::CreateService.new(product: physical_product, params: quote_params).perform

      expect(purchase.errors).to be_empty
      expect(purchase.shipping_cents).to eq(278)
    end

    it "ignores a quote-bound rate after the product's listed currency changes" do
      product.update!(price_currency_type: Currency::EUR, price_cents: price)
      quote = signed_buyer_currency_quote(seller: user, product:, rate: "0.9")
      product.update!(price_currency_type: Currency::GBP, price_cents: price)
      quote_params = base_params.deep_dup
      quote_params[:is_part_of_combined_charge] = true
      quote_params[:buyer_currency_quote] = quote
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(:gbp).and_return("0.8")

      purchase, _ = Purchase::CreateService.new(product:, params: quote_params).perform

      expect(purchase.errors).to be_empty
      expect(purchase.rate_converted_to_usd.to_d).to eq(BigDecimal("0.8"))
      expect(purchase.price_cents).to eq(750)
    end

    describe "english pound" do
      it "sets the displayed price on the purchase" do
        product.update!(price_currency_type: :gbp, price_cents: 600)
        product.reload

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.displayed_price_cents).to eq price
        expect(purchase.displayed_price_currency_type).to eq :gbp

        expect(purchase.price_cents).to eq 919
        expect(purchase.total_transaction_cents).to eq 919
        expect(purchase.rate_converted_to_usd).to eq "0.652571"
      end
    end

    describe "yen" do
      before :each do
        product.update!(price_currency_type: :jpy, price_cents: 100)
        product.reload
      end

      it "sets the displayed price on the purchase" do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.price_cents).to eq 128 # in usd
        expect(purchase.total_transaction_cents).to eq 128 # in usd
        expect(purchase.displayed_price_cents).to eq 100 # in jpy
      end

      it "properly increments users balance" do
        params[:purchase][:perceived_price_cents] = 100

        Purchase::CreateService.new(
          product:,
          params:
        ).perform

        expect(user.unpaid_balance_cents).to eq 31 # 128c (price) - 13c (10% flat fee) - 50c - 4c (2.9% cc fee) - 30c (fixed cc fee)
      end
    end
  end

  describe "purchase emails" do
    it "sends the correct purchase emails" do
      mail_double = double
      allow(mail_double).to receive(:deliver_later)
      expect(ContactingCreatorMailer).to receive(:notify).and_return(mail_double)

      Purchase::CreateService.new(product:, params:).perform
      expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(Purchase.last.id).on("critical")
    end

    it "sends the correct purchase emails for zero plus links" do
      mail_double = double
      allow(mail_double).to receive(:deliver_later)
      expect(ContactingCreatorMailer).to receive(:notify).and_return(mail_double)

      product.update!(price_range: "0+")
      params[:purchase].merge!(perceived_price_cents: 0, price_range: "0")

      Purchase::CreateService.new(product:, params:).perform
      expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(Purchase.last.id).on("critical")
    end

    it "does not send the purchase emails to creator for free downloads if notifications are disabled" do
      expect(ContactingCreatorMailer).to_not receive(:mail)

      user.update!(enable_free_downloads_email: true)
      product.update!(price_range: "0")
      params[:purchase].merge!(perceived_price_cents: 0, price_range: "0")

      Sidekiq::Testing.inline! do
        Purchase::CreateService.new(product:, params:).perform
      end
    end

    it "does not send the purchase notification to creator for free downloads if notifications are disabled" do
      user.update!(enable_free_downloads_push_notification: true)
      product.update!(price_range: "0")
      params[:purchase].merge!(perceived_price_cents: 0, price_range: "0")

      Sidekiq::Testing.inline! do
        Purchase::CreateService.new(product:, params:).perform
      end

      expect(PushNotificationWorker.jobs.size).to eq(0)
    end

    it "does not send the owner an email update if they've turned off payment notifications" do
      user.update_attribute(:enable_payment_email, false)
      expect(ContactingCreatorMailer).to_not receive(:mail)

      Sidekiq::Testing.inline! do
        Purchase::CreateService.new(product:, params:).perform
      end
    end

    it "does not send the creator a push notification if they've turned off payment notifications" do
      user.update!(enable_payment_push_notification: true)

      Sidekiq::Testing.inline! do
        Purchase::CreateService.new(product:, params:).perform
      end

      expect(PushNotificationWorker.jobs.size).to eq(0)
    end
  end

  context "with quantity greater than 1" do
    let(:quantity_params) do
      params[:purchase].merge!(quantity: 4)
      params
    end

    it "creates a purchase with quantity set" do
      expect do
        purchase, _ = Purchase::CreateService.new(product:, params: quantity_params).perform

        expect(purchase.quantity).to eq 4
      end.to change { Purchase.count }.by(1)
    end

    context "and greater than what is available for the product" do
      it "returns an error" do
        product.update!(max_purchase_count: 3)

        purchase, error = Purchase::CreateService.new(product:, params: quantity_params).perform

        expect(purchase.failed?).to be true
        expect(purchase.error_code).to eq "exceeding_product_quantity"
        expect(error).to eq "You have chosen a quantity that exceeds what is available."
      end
    end
  end

  context "with url redirect" do
    it "creates a UrlRedirect object" do
      expect do
        Purchase::CreateService.new(product:, params:).perform
      end.to change { UrlRedirect.count }.by(1)
    end
  end

  context "with url_parameters" do
    it "parses 'url_parameters' containing single quotes correctly and allows purchase" do
      params[:purchase][:url_parameters] = "{'source_url':'https%3A%2F%2Fwww.afrodjmac.com%2Fblog%2F2013%2F01%2F10%2Ffender-rhodes-ableton-live-pack'}"

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.url_parameters["source_url"]).to eq "https%3A%2F%2Fwww.afrodjmac.com%2Fblog%2F2013%2F01%2F10%2Ffender-rhodes-ableton-live-pack"
      expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, JSON.parse(params[:purchase][:url_parameters]))
    end

    it "parses 'url_parameters' not containing single quotes correctly and allows purchase" do
      params[:purchase][:url_parameters] = "{\"source_url\":\"https%3A%2F%2Fwww.afrodjmac.com%2Fblog%2F2013%2F01%2F10%2Ffender-rhodes-ableton-live-pack\"}"

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.url_parameters["source_url"]).to eq "https%3A%2F%2Fwww.afrodjmac.com%2Fblog%2F2013%2F01%2F10%2Ffender-rhodes-ableton-live-pack"
      expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, JSON.parse(params[:purchase][:url_parameters]))
    end

    it "keeps the buyer's name and country from a checkout link" do
      Feature.activate(:checkout_link_buyer_prefill)
      params[:purchase][:url_parameters] = { full_name: "Jane Doe", country: "DE", source: "ad" }.to_json

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expected = { "full_name" => "Jane Doe", "country" => "DE", "source" => "ad" }
      expect(purchase.url_parameters).to eq(expected)
      expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, expected)
    end

    it "takes 'url_parameters' as an object" do
      params[:purchase][:url_parameters] = { "source" => "ad" }

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.reload.url_parameters).to eq("source" => "ad")
      expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, { "source" => "ad" })
    end

    it "allows purchase even when 'url_parameters' contains an invalid json string" do
      params[:purchase][:url_parameters] = "{{"

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.url_parameters).to be_nil
      expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(Purchase.last.id, nil)
    end
  end

  context "with wallet_type parameter" do
    it "creates a PurchaseWalletType when valid params" do
      expect do
        Purchase::CreateService.new(product:, params: params.merge(wallet_type: "apple_pay")).perform
      end.to change { PurchaseWalletType.count }.by(1)
      .and change { Purchase.count }.by(1)
      expect(PurchaseWalletType.last.wallet_type).to eq("apple_pay")
    end

    it "creates a PurchaseWalletType when valid params despite invalid record" do
      PurchaseWalletType.create(purchase_id: 0, wallet_type: "apple_pay")
      expect do
        Purchase::CreateService.new(product:, params: params.merge(wallet_type: "apple_pay")).perform
      end.to change { PurchaseWalletType.count }.by(1)
      .and change { Purchase.count }.by(1)
      expect(PurchaseWalletType.last.wallet_type).to eq("apple_pay")
    end

    it "does not create a PurchaseWalletType when invalid params" do
      variant_for_other_product = create(:variant, name: "Small")
      params[:variants] = [variant_for_other_product.external_id]
      params.merge!(wallet_type: "apple_pay")
      expect do
        Purchase::CreateService.new(product:, params:).perform
      end.to change { PurchaseWalletType.count }.by(0)
      .and change { Purchase.count }.by(0)
    end
  end

  context "when sales tax is not applicable" do
    let(:product) { create(:product, user:, price_cents: price) }
    let(:sales_tax_params) do
      base_params[:purchase].merge!(
        full_name: "Edgar Gumstein",
        street_address: "123 Gum Road",
        country: "US",
        state: "CA",
        city: "San Francisco",
        zip_code: "94104"
      )
      base_params
    end

    context "and zip code validation is used" do
      it "creates a purchase for a valid 5-digit zip code" do
        expect do
          Purchase::CreateService.new(product:, params: sales_tax_params).perform
        end.to change { Purchase.count }.by(1)

        expect(Purchase.last.zip_code).to eq("94104")
      end

      it "creates a purchase for a valid 5-digit zip code in Puerto Rico" do
        expect do
          Purchase::CreateService.new(product:, params: sales_tax_params.deep_merge(purchase: { zip_code: "00735" })).perform
        end.to change { Purchase.count }.by(1)

        expect(Purchase.last.zip_code).to eq("00735")
      end

      it "creates a purchase for a valid zip+4 code" do
        expect do
          Purchase::CreateService.new(product:, params: sales_tax_params.deep_merge(purchase: { zip_code: "94104-5401" })).perform
        end.to change { Purchase.count }.by(1)

        expect(Purchase.last.zip_code).to eq("94104-5401")
      end

      it "returns an error for an non-existent 5-digit zip code" do
        expect do
          _, error = Purchase::CreateService.new(product:, params: sales_tax_params.deep_merge(purchase: { zip_code: "11111" })).perform
          expect(error).to eq "You entered a ZIP Code that doesn't exist within your country."
        end.to change { Purchase.count }.by(0)
      end

      it "returns an error for a zip code that is less than 5 digits" do
        expect do
          _, error = Purchase::CreateService.new(product:, params: sales_tax_params.deep_merge(purchase: { zip_code: "9410" })).perform
          expect(error).to eq "You entered a ZIP Code that doesn't exist within your country."
        end.to change { Purchase.count }.by(0)
      end

      it "returns an error for a zip code that is more than 5 digits but not a zip+4" do
        expect do
          _, error = Purchase::CreateService.new(product:, params: sales_tax_params.deep_merge(purchase: { zip_code: "94104-540" })).perform
          expect(error).to eq "You entered a ZIP Code that doesn't exist within your country."
        end.to change { Purchase.count }.by(0)
      end
    end
  end

  context "when sales tax is applicable" do
    let(:product) { create(:physical_product, user:, price_cents: price) }
    let(:sales_tax_params) do
      base_params[:purchase].merge!(
        full_name: "Edgar Gumstein",
        street_address: "123 Gum Road",
        country: "US",
        state: "CA",
        city: "San Francisco",
        zip_code: "94117"
      )
      base_params
    end

    context "and zip code validation is used" do
      context "with an invalid zip code" do
        it "returns an error if the product is tax eligible and shipped to anywhere in the US" do
          sales_tax_params[:purchase].merge!(zip_code: "invalidzip")
          _, error = Purchase::CreateService.new(product:, params: sales_tax_params).perform

          expect(error).to eq "You entered a ZIP Code that doesn't exist within your country."
        end
      end
    end

    context "for a foreign sale" do
      it "creates a purchase_sales_tax_info entry for the purchase" do
        product.shipping_destinations << ShippingDestination.new(country_code: "US", one_item_rate_cents: 0, multiple_items_rate_cents: 0)

        sales_tax_params[:purchase].merge!(
          sales_tax_country_code_election: "IT",
          ip_address: "2.47.255.255", # Italy
          ip_country: "Italy"
        )

        purchase, _ = Purchase::CreateService.new(product:, params: sales_tax_params).perform

        actual_purchase_sales_tax_info = purchase.purchase_sales_tax_info
        expect(actual_purchase_sales_tax_info).not_to be_nil
        expect(actual_purchase_sales_tax_info.elected_country_code).to eq "IT"
        expect(actual_purchase_sales_tax_info.card_country_code).to be_nil
        expect(actual_purchase_sales_tax_info.postal_code).to eq "94117"
        expect(actual_purchase_sales_tax_info.ip_country_code).to eq "IT"
        expect(actual_purchase_sales_tax_info.country_code).to eq Compliance::Countries::USA.alpha2
        expect(actual_purchase_sales_tax_info.ip_address).to eq "2.47.255.255"
      end
    end

    context "when VAT ID is provided" do
      it "creates a purchase_sales_tax_info record with the provided VAT ID" do
        sales_tax_params[:purchase][:business_vat_id] = "IE6388047V"

        purchase, _ = Purchase::CreateService.new(product:, params: sales_tax_params).perform

        actual_purchase_sales_tax_info = purchase.purchase_sales_tax_info
        expect(actual_purchase_sales_tax_info).to_not be_nil
        expect(actual_purchase_sales_tax_info.business_vat_id).to eq "IE6388047V"
      end

      context "but is invalid" do
        it "creates a purchase_sales_tax_info record without a VAT ID" do
          sales_tax_params[:purchase][:business_vat_id] = "DE123"

          purchase, _ = Purchase::CreateService.new(product:, params: sales_tax_params).perform

          actual_purchase_sales_tax_info = purchase.purchase_sales_tax_info
          expect(actual_purchase_sales_tax_info).to_not be_nil
          expect(actual_purchase_sales_tax_info.business_vat_id).to be_nil
        end
      end
    end
  end

  context "for a preorder purchase" do
    let(:product_in_preorder) { create(:product, user:, price_cents: price, is_in_preorder_state: true) }
    let!(:preorder_product) { create(:preorder_link, link: product_in_preorder) }

    it "uses the quote-bound rate for the later charge amount" do
      product_in_preorder.update!(price_currency_type: Currency::EUR, price_cents: price)
      quote_params = base_preorder_params.deep_dup
      quote_params[:is_part_of_combined_charge] = true
      quote_params[:buyer_currency_quote] = signed_buyer_currency_quote(
        seller: user,
        product: product_in_preorder,
        rate: "0.9"
      )
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with(:eur).and_return("0.8")

      purchase, _ = Purchase::CreateService.new(product: product_in_preorder, params: quote_params).perform

      expect(purchase.errors).to be_empty
      expect(purchase.rate_converted_to_usd.to_d).to eq(BigDecimal("0.9"))
      expected_line_items = [{ permalink: product_in_preorder.unique_permalink, canonical_price_cents: 667 }]
      expect(Purchase::FixLaterChargePresentmentService.canonical_line_items_for([purchase])).to eq(expected_line_items)
    end

    it "creates the preorder and its auth charge, with successful states" do
      purchase, _ = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params,
      ).perform

      preorder = Preorder.last

      expect(preorder.state).to eq "authorization_successful"
      expect(preorder.authorization_purchase).to eq purchase
      expect(preorder.authorization_purchase.credit_card).to be_present
      expect(purchase.purchase_state).to eq "preorder_authorization_successful"
      expect(purchase.url_redirect).not_to be_present
      expect(product_in_preorder.user.balances).to be_empty
    end

    it "creates the preorder and its auth charge, with successful states for paypal chargeable" do
      purchase, _ = Purchase::CreateService.new(
        product: product_in_preorder,
        params: paypal_preorder_params,
      ).perform

      preorder = Preorder.last

      expect(preorder.state).to eq "authorization_successful"
      expect(preorder.authorization_purchase).to eq purchase
      expect(preorder.authorization_purchase.credit_card).to be_present
      expect(purchase.purchase_state).to eq "preorder_authorization_successful"
      expect(purchase.url_redirect).not_to be_present
      expect(product_in_preorder.user.balances).to be_empty
    end

    it "creates a successful multi-quantity preorder" do
      preorder_params[:purchase][:perceived_price_cents] = price * 3
      preorder_params[:purchase][:quantity] = 3

      purchase, _ = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      preorder = Preorder.last

      expect(preorder.state).to eq "authorization_successful"
      expect(preorder.authorization_purchase).to eq purchase
      expect(preorder.authorization_purchase.credit_card).to be_present
      expect(purchase.purchase_state).to eq "preorder_authorization_successful"
      expect(purchase.quantity).to eq 3
      expect(purchase.url_redirect).not_to be_present
      expect(product_in_preorder.user.balances).to be_empty
    end

    it "sends the correct preorder emails" do
      mail_double = double
      allow(mail_double).to receive(:deliver_later)
      expect(ContactingCreatorMailer).to receive(:notify).and_return(mail_double)
      expect(CustomerMailer).to receive(:preorder_receipt).and_return(mail_double)

      Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params,
      ).perform
    end

    it "counts a successful preorder towards the product's max purchase count" do
      product_in_preorder.update(max_purchase_count: 1)

      purchase, _ = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      preorder = Preorder.last

      expect(preorder.state).to eq "authorization_successful"
      expect(purchase.purchase_state).to eq "preorder_authorization_successful"

      preorder_params[:purchase][:email] = "gumgum@gumroad.gum"
      Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      preorder = Preorder.last
      expect(preorder.state).to eq "authorization_failed"
      expect(preorder.authorization_purchase.purchase_state).to eq "preorder_authorization_failed"
    end

    it "counts a successful preorder towards the variant's max purchase count" do
      category = create(:variant_category, title: "sizes", link: product_in_preorder)
      variant = create(:variant, name: "small", max_purchase_count: 1, variant_category: category)
      preorder_params[:variants] = [variant.external_id]

      purchase, _ = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      preorder = Preorder.last
      expect(preorder.state).to eq "authorization_successful"
      expect(purchase.purchase_state).to eq "preorder_authorization_successful"

      preorder_params[:purchase][:email] = "gumgum@gumroad.gum"
      Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      preorder = Preorder.last
      expect(preorder.state).to eq "authorization_failed"
      expect(preorder.authorization_purchase.purchase_state).to eq "preorder_authorization_failed"
    end

    it "counts a successful preorder towards the offer code's max purchase count" do
      offer_code = create(:offer_code, products: [product_in_preorder], amount_cents: 200, max_purchase_count: 1)
      preorder_params[:purchase][:discount_code] = offer_code.code
      preorder_params[:purchase][:perceived_price_cents] = 400

      purchase, _ = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      preorder = Preorder.last

      expect(preorder.state).to eq "authorization_successful"
      expect(purchase.purchase_state).to eq "preorder_authorization_successful"

      travel_to(1.day.from_now) do
        preorder_params[:purchase][:email] = "gumgum@gumroad.gum"

        Purchase::CreateService.new(
          product: product_in_preorder,
          params: preorder_params
        ).perform

        preorder = Preorder.last

        expect(preorder.state).to eq "authorization_failed"
        expect(preorder.authorization_purchase.purchase_state).to eq "preorder_authorization_failed"
        expect(preorder.authorization_purchase.error_code).to eq "offer_code_sold_out"
      end
    end

    it "allows the normal purchase of the product once it's released" do
      product_in_preorder.update(is_in_preorder_state: false)
      preorder_params[:purchase].delete(:is_preorder_authorization)

      expect do
        purchase, _ = Purchase::CreateService.new(
          product: product_in_preorder,
          params: preorder_params
        ).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(product_in_preorder.user.unpaid_balance_cents).to eq 443 # 600c (price) - 60c (10 % flat fee) - 50c - 17c (2.9% cc fee) - 30c (fixed cc fee)
      end.not_to change { Preorder.count }
    end

    it "disallows 2 preorder auth charges in a row" do
      purchase, _ = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      expect(purchase.purchase_state).to eq "preorder_authorization_successful"

      _, error = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      expect(error).to eq "You have already pre-ordered this product. A confirmation has been emailed to you."
    end

    it "does not allow the product to be purchased if it's in preorder state" do
      preorder_params[:purchase][:is_preorder_authorization] = false

      _, error = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      expect(error).to eq "Something went wrong. Please refresh the page to pre-order the product."
    end

    it "does not allow the product to be preordered if it's released" do
      product_in_preorder.update(is_in_preorder_state: false)

      _, error = Purchase::CreateService.new(
        product: product_in_preorder,
        params: preorder_params
      ).perform

      expect(error).to eq "The product was just released. Refresh the page to purchase it."
    end

    describe "shipping details" do
      let(:shipping_params) do
        preorder_params[:purchase].merge!(
          full_name: "Edgar Gumstein",
          street_address: "123 Gum Road",
          country: "US",
          state: "CA",
          city: "San Francisco",
          zip_code: "94117"
        )
        preorder_params
      end

      it "does not save the country if the product is not physical or shipping required" do
        purchase, _ = Purchase::CreateService.new(
          product: product_in_preorder,
          params: shipping_params
        ).perform

        expect(purchase.country).to be_nil
      end

      it "saves the country if the product is physical or shipping required" do
        product_in_preorder.update!(require_shipping: true)

        purchase, _ = Purchase::CreateService.new(
          product: product_in_preorder,
          params: shipping_params
        ).perform

        expect(purchase.country).to eq("United States")

        product_in_preorder.update!(is_physical: true)
        product_in_preorder.shipping_destinations << ShippingDestination.new(country_code: Product::Shipping::ELSEWHERE, one_item_rate_cents: 0, multiple_items_rate_cents: 0)

        purchase, _ = Purchase::CreateService.new(
          product: product_in_preorder,
          params: shipping_params
        ).perform

        expect(purchase.country).to eq("United States")
      end
    end

    describe "test purchases" do
      it "allows the buyer to test-purchase a preorder" do
        expect do
          expect do
            purchase, _ = Purchase::CreateService.new(
              product: product_in_preorder,
              params: preorder_params,
              buyer: user
            ).perform

            expect(purchase.purchase_state).to eq "test_preorder_successful"
            expect(Preorder.last.state).to eq("test_authorization_successful")
          end.to_not change { UrlRedirect.count }
        end.to_not change { user.unpaid_balance_cents }
      end
    end

    describe "affiliate notification" do
      context "digital product" do
        it "notifies the affiliate" do
          direct_affiliate = create(:direct_affiliate, seller: product.user)
          params[:purchase][:affiliate_id] = direct_affiliate.id

          mail_double = double
          allow(mail_double).to receive(:deliver_later)
          expect(AffiliateMailer).to receive(:notify_affiliate_of_sale).and_return(mail_double)

          Purchase::CreateService.new(product:, params:).perform
        end

        it "still enqueues the sale ping when the affiliate notification enqueue fails" do
          direct_affiliate = create(:direct_affiliate, seller: product.user)
          params[:purchase][:affiliate_id] = direct_affiliate.id

          mail_double = double
          allow(mail_double).to receive(:deliver_later).and_raise(StandardError.new("mailer queue unavailable"))
          allow(AffiliateMailer).to receive(:notify_affiliate_of_sale).and_return(mail_double)
          allow(Rails.logger).to receive(:error)

          purchase, error = nil
          expect do
            purchase, error = Purchase::CreateService.new(product:, params:).perform
          end.to_not raise_error

          expect(error).to be_nil
          expect(purchase.purchase_state).to eq "successful"
          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, nil)
        end
      end

      context "membership product" do
        let(:product) { create(:membership_product, price_cents: price) }
        let(:direct_affiliate) { create(:direct_affiliate, seller: product.user) }
        let(:tiered_membership_params) do
          subscription_params[:purchase][:is_original_subscription_purchase] = true
          subscription_params[:price_id] = product.default_price.external_id
          subscription_params[:variants] = [product.tiers.first.external_id]
          subscription_params[:purchase][:affiliate_id] = direct_affiliate.id
          subscription_params
        end

        it "notifies the affiliate" do
          mail_double = double
          allow(mail_double).to receive(:deliver_later)
          expect(AffiliateMailer).to receive(:notify_affiliate_of_sale).and_return(mail_double)

          Purchase::CreateService.new(product:, params: tiered_membership_params).perform
        end

        context "with free trial enabled" do
          it "notifies the affiliate" do
            product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
            tiered_membership_params[:purchase][:is_free_trial_purchase] = true
            tiered_membership_params[:perceived_free_trial_duration] = { amount: product.free_trial_duration_amount, unit: product.free_trial_duration_unit }

            mail_double = double
            allow(mail_double).to receive(:deliver_later)
            expect(AffiliateMailer).to receive(:notify_affiliate_of_sale).and_return(mail_double)

            Purchase::CreateService.new(product:, params: tiered_membership_params).perform
          end
        end
      end
    end

    context "for a product with a collaborator" do
      it "sets the collaborator as the purchase affiliate" do
        collaborator = create(:collaborator, affiliate_basis_points: 40_00)
        create(:product_affiliate, affiliate: collaborator, product:, affiliate_basis_points: 50_00)
        params[:purchase][:affiliate_id] = create(:user).global_affiliate.id # overrides affiliate passed in params

        purchase, error = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.affiliate).to eq collaborator
        expect(purchase.affiliate_credit_cents).to eq 2_21
        expect(purchase.affiliate_credit.fee_cents).to eq 79
        expect(error).to be_nil
      end
    end

    context "with invalid params" do
      it "creates the preorder and its auth charge with failed states if bad card number" do
        preorder_params[:purchase][:chargeable] = CardParamsHelper.build_chargeable(
          StripePaymentMethodHelper.decline_invalid_luhn.to_stripejs_params,
          browser_guid
        )

        purchase, _ = Purchase::CreateService.new(
          product: product_in_preorder,
          params: preorder_params,
        ).perform

        preorder = Preorder.last

        expect(preorder.state).to eq "authorization_failed"
        expect(preorder.authorization_purchase).to eq purchase
        expect(purchase.purchase_state).to eq "preorder_authorization_failed"
      end

      it "creates the preorder and its auth charge with failed states if bad cvc" do
        preorder_params[:purchase][:chargeable] = CardParamsHelper.build_chargeable(
          StripePaymentMethodHelper.decline_cvc_check_fails.to_stripejs_params,
          browser_guid
        )

        purchase, _ = Purchase::CreateService.new(
          product: product_in_preorder,
          params: preorder_params,
        ).perform

        preorder = Preorder.last

        expect(preorder.state).to eq "authorization_failed"
        expect(preorder.authorization_purchase).to eq purchase
        expect(purchase.purchase_state).to eq "preorder_authorization_failed"
      end

      it "creates the preorder and its auth charge with failed states if declining card" do
        preorder_params[:purchase][:chargeable] = CardParamsHelper.build_chargeable(
          StripePaymentMethodHelper.decline.to_stripejs_params,
          browser_guid
        )

        purchase, _ = Purchase::CreateService.new(
          product: product_in_preorder,
          params: preorder_params,
        ).perform

        preorder = Preorder.last

        expect(preorder.state).to eq "authorization_failed"
        expect(preorder.authorization_purchase).to eq purchase
        expect(purchase.purchase_state).to eq "preorder_authorization_failed"
      end
    end
  end

  context "for a product that requires shipping" do
    it "creates a shipment" do
      product = create(:physical_product)

      expect do
        Purchase::CreateService.new(product:, params:).perform
      end.to change { Shipment.count }.by(1)
    end

    describe "failures" do
      let(:product) { create(:physical_product, price_cents: price, user:) }

      it "returns an error message if country is not in compliance" do
        _, error = Purchase::CreateService.new(product:, params: shipping_params).perform

        expect(error).to eq "The creator cannot ship the product to the country you have selected."
      end

      it "returns an error message and fails purchase if the seller cannot ship to the country" do
        product.shipping_destinations.destroy_all
        product.shipping_destinations << ShippingDestination.new(
          country_code: "CA",
          one_item_rate_cents: 10_00,
          multiple_items_rate_cents: 5_00
        )
        shipping_params[:purchase][:country] = "US"

        purchase, error = Purchase::CreateService.new(product:, params: shipping_params).perform

        expect(purchase.failed?).to be true
        expect(error).to eq "The creator cannot ship the product to the country you have selected."
      end

      it "returns an error message and fails purchase if the seller excludes the buyer's country" do
        product.shipping_destinations.destroy_all
        product.shipping_destinations << ShippingDestination.new(
          country_code: ShippingDestination::Destinations::ELSEWHERE,
          one_item_rate_cents: 10_00,
          multiple_items_rate_cents: 5_00
        )
        product.shipping_exclusions.create!(country_code: "US")
        shipping_params[:purchase][:country] = "US"

        purchase, error = Purchase::CreateService.new(product:, params: shipping_params).perform

        expect(purchase.failed?).to be true
        expect(error).to eq "The creator cannot ship the product to the country you have selected."
      end

      it "returns an error message if the shipping address is in a sanctioned region of a country we sell to" do
        shipping_params[:purchase][:country] = "UA"
        shipping_params[:purchase][:state] = "43" # Crimea

        _, error = Purchase::CreateService.new(product:, params: shipping_params).perform

        expect(error).to eq "The creator cannot ship the product to the country you have selected."
      end
    end
  end

  context "when the buyer is in a sanctioned jurisdiction" do
    it "fails a digital purchase whose declared tax country is comprehensively sanctioned" do
      # For a digital product `build_purchase` discards the billing country and keeps only the tax
      # country election, so that is the address signal this path actually has.
      params[:purchase][:sales_tax_country_code_election] = "IR"

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.failed?).to be true
      expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
      expect(error).to eq "Sorry, this item is not available in your location."
      expect(purchase.stripe_transaction_id).to be_nil
    end

    it "fails a digital purchase declaring Crimea under Russian attribution" do
      # The buyer declares both halves of this pair, so it is screened regardless of what the geo
      # database attributes the occupied regions to.
      params[:purchase][:sales_tax_country_code_election] = "RU"
      params[:purchase][:state] = "CR"

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.failed?).to be true
      expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
      expect(error).to eq "Sorry, this item is not available in your location."
      expect(purchase.stripe_transaction_id).to be_nil
    end

    it "fails a digital purchase whose stored IP country is comprehensively sanctioned" do
      # The column `Order::CreateService` fills in, which is a separate signal from a live lookup.
      params[:purchase][:ip_country] = "Cuba"

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.failed?).to be true
      expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
      expect(error).to eq "Sorry, this item is not available in your location."
      expect(purchase.stripe_transaction_id).to be_nil
    end

    it "fails a digital purchase whose stored IP region is a sanctioned region" do
      params[:purchase][:ip_country] = "Ukraine"
      params[:purchase][:ip_state] = "14" # Donetsk

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.failed?).to be true
      expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
      expect(purchase.stripe_transaction_id).to be_nil
    end

    it "fails a digital purchase geolocated to a comprehensively sanctioned country" do
      allow(GeoIp).to receive(:lookup).and_return(
        GeoIp::Result.new(country_name: "Cuba", country_code: "CU", region_name: "03",
                          city_name: "Havana", postal_code: nil, latitude: nil, longitude: nil)
      )

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.failed?).to be true
      expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
      expect(error).to eq "Sorry, this item is not available in your location."
      expect(purchase.stripe_transaction_id).to be_nil
    end

    it "fails a digital purchase geolocated to a sanctioned region of a country we sell to" do
      allow(GeoIp).to receive(:lookup).and_return(
        GeoIp::Result.new(country_name: "Ukraine", country_code: "UA", region_name: "14",
                          city_name: "Donetsk", postal_code: nil, latitude: nil, longitude: nil)
      )

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.failed?).to be true
      expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
      expect(error).to eq "Sorry, this item is not available in your location."
      expect(purchase.stripe_transaction_id).to be_nil
    end

    it "allows a digital purchase from an unsanctioned region of the same country" do
      allow(GeoIp).to receive(:lookup).and_return(
        GeoIp::Result.new(country_name: "Ukraine", country_code: "UA", region_name: "30",
                          city_name: "Kyiv", postal_code: nil, latitude: nil, longitude: nil)
      )

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(error).to be_nil
      expect(purchase.purchase_state).to eq "successful"
    end
  end

  context "for a product with variants" do
    it "associates the selected variants" do
      product = create(:product)
      size = create(:variant_category, link: product, title: "Size")
      small = create(:variant, variant_category: size, name: "Small")

      params[:variants] = [small.external_id]

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.variant_attributes).to match_array [small]
    end
  end

  context "for a product with SKUs" do
    it "associates the default SKU if no variants provided" do
      product = create(:physical_product)
      default_sku = product.skus.is_default_sku.first

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.variant_attributes).to match_array [default_sku]
    end
  end

  context "for a subscription or tiered membership product" do
    let(:product) { create(:membership_product, price_cents: price) }
    let(:tier) { product.tiers.first }
    let(:second_tier) { create(:variant, variant_category: product.tier_category) }
    let(:tiered_membership_params) do
      subscription_params[:purchase][:is_original_subscription_purchase] = true
      subscription_params[:price_id] = product.default_price.external_id
      subscription_params[:variants] = [tier.external_id]
      subscription_params
    end

    it "creates a new purchase" do
      expect do
        Purchase::CreateService.new(
          product:,
          params: tiered_membership_params
        ).perform
      end.to change { product.sales.count }.by(1)

      purchase = product.sales.last
      expect(purchase.is_original_subscription_purchase).to be(true)
    end

    it "creates a new subscription" do
      expect do
        Purchase::CreateService.new(
          product:,
          params: tiered_membership_params
        ).perform
      end.to change { product.subscriptions.count }.by(1)

      subscription = product.subscriptions.last
      expect(subscription.link).to eq product
      expect(subscription.cancelled_at).to be(nil)
      expect(subscription.failed_at).to be(nil)
      expect(subscription.payment_options.count).to eq 1
      payment_option = subscription.payment_options.last
      expect(payment_option.price).to eq product.prices.alive.is_buy.last
    end

    it "does not allow a purchase through with a quantity greater than what is available for the tier" do
      tier.update!(max_purchase_count: 1)

      active_subscription = create(:subscription, link: product)
      create(:purchase, link: product, variant_attributes: [tier], subscription: active_subscription, is_original_subscription_purchase: true)

      purchase, error = Purchase::CreateService.new(
        product:,
        params: tiered_membership_params,
      ).perform

      expect(purchase.failed?).to be true
      expect(error).to eq "Sold out, please go back and pick another option."
    end

    context "when selecting a specific price" do
      before :each do
        tier.save_recurring_prices!({
                                      BasePrice::Recurrence::YEARLY => {
                                        enabled: true,
                                        price_cents: 100_00
                                      },
                                      BasePrice::Recurrence::MONTHLY => {
                                        enabled: true,
                                        price_cents: 10_00
                                      }
                                    })
        second_tier.save_recurring_prices!(
          BasePrice::Recurrence::YEARLY => {
            enabled: true,
            price_cents: 120_00
          },
          BasePrice::Recurrence::MONTHLY => {
            enabled: true,
            price_cents: 12_00
          }
        )
        @yearly_price = product.prices.alive.find_by!(recurrence: BasePrice::Recurrence::YEARLY)
        tiered_membership_params[:price_id] = @yearly_price.external_id
      end

      it "sets the purchase's price correctly given the product price_id provided" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params: tiered_membership_params
        ).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(purchase.displayed_price_cents).to eq 100_00
      end

      it "associates the price with the subscription payment option" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params: tiered_membership_params
        ).perform

        payment_option = purchase.subscription.last_payment_option

        expect(payment_option).to be
        expect(payment_option.price).to eq @yearly_price
      end

      context "for a tier with pay-what-you-want pricing" do
        before :each do
          tier.save_recurring_prices!({
                                        BasePrice::Recurrence::YEARLY => {
                                          enabled: true,
                                          price_cents: 100_00,
                                          suggested_price_cents: 120_00
                                        },
                                        BasePrice::Recurrence::MONTHLY => {
                                          enabled: true,
                                          price_cents: 10_00,
                                          suggested_price_cents: 12_00
                                        }
                                      })
          tier.update!(customizable_price: true)
          tiered_membership_params[:purchase][:perceived_price_cents] = 110_00
        end

        it "sets the purchase's price correctly given perceived_price_cents" do
          purchase, _ = Purchase::CreateService.new(
            product:,
            params: tiered_membership_params
          ).perform

          expect(purchase.purchase_state).to eq "successful"
          expect(purchase.displayed_price_cents).to eq 110_00
        end

        it "still associates the right price with the subscription payment option" do
          purchase, _ = Purchase::CreateService.new(
            product:,
            params: tiered_membership_params
          ).perform

          payment_option = purchase.subscription.last_payment_option

          expect(payment_option).to be
          expect(payment_option.price).to eq @yearly_price
        end

        context "missing perceived_price_cents" do
          it "uses the price_cents of the associated price_id" do
            tiered_membership_params[:purchase].delete(:perceived_price_cents)

            purchase, _ = Purchase::CreateService.new(
              product:,
              params: tiered_membership_params
            ).perform

            expect(purchase.displayed_price_cents).to eq 100_00
          end
        end

        context "with a price that is too low" do
          it "returns an error" do
            tiered_membership_params[:purchase][:perceived_price_cents] = 90_00

            purchase, error = Purchase::CreateService.new(
              product:,
              params: tiered_membership_params
            ).perform

            expect(purchase.purchase_state).to eq "failed"
            expect(error).to eq "Please enter an amount greater than or equal to the minimum."
          end
        end
      end

      context "with an invalid price_id" do
        it "assigns the product's default price to the purchase" do
          default_price = product.prices.alive.find_by!(recurrence: BasePrice::Recurrence::MONTHLY)

          tiered_membership_params[:variants] = [second_tier.external_id]
          tiered_membership_params[:price_id] = "invalid-id"

          purchase, _ = Purchase::CreateService.new(
            product:,
            params: tiered_membership_params
          ).perform

          expect(purchase.purchase_state).to eq "successful"
          expect(purchase.displayed_price_cents).to eq 12_00
          expect(purchase.subscription.last_payment_option.price).to eq default_price
        end
      end

      context "when the variant is missing a price for that recurrence" do
        it "treats the product as free" do
          tier.prices.destroy_all
          tier.update!(price_difference_cents: 5_00)

          purchase, _ = Purchase::CreateService.new(
            product:,
            params: tiered_membership_params
          ).perform

          expect(purchase.displayed_price_cents).to eq 0
        end
      end

      context "with an invalid tier ID" do
        it "returns an error" do
          tiered_membership_params[:variants] = ["invalid-id"]

          _, error = Purchase::CreateService.new(
            product:,
            params: tiered_membership_params
          ).perform

          expect(error).to eq "The product's variants have changed, please refresh the page!"
        end
      end
    end

    context "when the product has a free trial enabled" do
      let(:free_trial_membership_params) do
        tiered_membership_params[:purchase][:is_free_trial_purchase] = true
        tiered_membership_params[:perceived_free_trial_duration] = {
          unit: product.free_trial_duration_unit,
          amount: product.free_trial_duration_amount,
        }
        tiered_membership_params
      end

      before do
        product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
      end

      it "creates a not_charged purchase but does not charge the user immediately" do
        expect(Stripe::PaymentIntent).not_to receive(:create)

        purchase, _ = Purchase::CreateService.new(
          product:,
          params: free_trial_membership_params
        ).perform

        expect(purchase.purchase_state).to eq "not_charged"
        expect(purchase.stripe_transaction_id).to be_nil
        expect(purchase.displayed_price_cents).to eq 600
      end

      it "creates a setup_intent for the purchase" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params: free_trial_membership_params
        ).perform

        expect(purchase.processor_setup_intent_id).to be_present
      end

      it "creates a subscription" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params: free_trial_membership_params
        ).perform

        expect(purchase.subscription_id).to be_present
        expect(purchase.subscription.recurrence).to eq "monthly"
        expect(purchase.subscription.free_trial_ends_at.to_date).to eq 1.week.from_now.to_date
      end

      it "creates a credit card" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params: free_trial_membership_params
        ).perform

        expect(purchase.credit_card_id).to be_present
        expect(purchase.subscription.credit_card_id).to be_present
      end

      it "queues a job to charge the subscriber at the end of the free trial" do
        freeze_time do
          purchase, _ = Purchase::CreateService.new(
            product:,
            params: free_trial_membership_params
          ).perform

          expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(purchase.subscription_id).in(1.week)
        end
      end

      it "queues a job to remind the subscriber their trial is expiring" do
        freeze_time do
          purchase, _ = Purchase::CreateService.new(
            product:,
            params: free_trial_membership_params
          ).perform

          expect(FreeTrialExpiringReminderWorker).to have_enqueued_sidekiq_job(purchase.subscription.id).at(5.days.from_now)
        end
      end

      context "missing or incorrect perceived free trial duration" do
        it "returns an error if missing perceived free trial duration" do
          free_trial_membership_params.delete(:perceived_free_trial_duration)

          _, error = Purchase::CreateService.new(
            product:,
            params: free_trial_membership_params
          ).perform

          expect(error).to eq "Invalid free trial information provided. Please try again."
        end

        it "returns an error if missing perceived free trial duration amount" do
          free_trial_membership_params[:perceived_free_trial_duration].delete(:amount)

          _, error = Purchase::CreateService.new(
            product:,
            params: free_trial_membership_params
          ).perform

          expect(error).to eq "Invalid free trial information provided. Please try again."
        end

        it "returns an error if missing perceived free trial duration unit" do
          free_trial_membership_params[:perceived_free_trial_duration].delete(:unit)

          _, error = Purchase::CreateService.new(
            product:,
            params: free_trial_membership_params
          ).perform

          expect(error).to eq "Invalid free trial information provided. Please try again."
        end

        it "returns an error if perceived free trial duration amount is incorrect" do
          free_trial_membership_params[:perceived_free_trial_duration][:amount] = 3

          purchase, error = Purchase::CreateService.new(
            product:,
            params: free_trial_membership_params
          ).perform

          expect(error).to eq "The product's free trial has changed, please refresh the page!"
          expect(purchase).to be_present
        end

        it "returns an error if perceived free trial duration unit is incorrect" do
          free_trial_membership_params[:perceived_free_trial_duration][:unit] = "month"

          purchase, error = Purchase::CreateService.new(
            product:,
            params: free_trial_membership_params
          ).perform

          expect(error).to eq "The product's free trial has changed, please refresh the page!"
          expect(purchase).to be_present
        end
      end
    end

    describe "test purchases" do
      before do
        product.user = user
        product.save!
      end

      it "allows the buyer to test-purchase a subscription" do
        expect do
          expect do
            purchase, _ = Purchase::CreateService.new(
              product:,
              params: tiered_membership_params,
              buyer: user
            ).perform

            expect(purchase.purchase_state).to eq "test_successful"
            expect(purchase.succeeded_at).to be_present

            expect(purchase.subscription.is_test_subscription).to be(true)
            expect(purchase.subscription.cancelled_by_buyer).to be(false)
          end.to change { UrlRedirect.count }.from(0).to(1)
        end.to_not change { user.unpaid_balance_cents }
      end
    end
  end

  context "when purchase is a gift" do
    let(:country_field) { create(:custom_field, products: [product], name: "country") }
    let(:zip_field) { create(:custom_field, products: [product], name: "zip") }

    it "rejects the purchase when is_gift is set without any gift fields" do
      # A chargeable would build a Stripe payment method the guard never reaches.
      purchase, error = Purchase::CreateService.new(
        product:,
        params: {
          is_gift: "true",
          purchase: { email:, quantity: 1, perceived_price_cents: price, ip_address: "0.0.0.0", session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977", is_mobile: false, browser_guid: },
        }
      ).perform

      expect(purchase).to be_nil
      expect(error).to eq("This gift is missing the recipient details. Please refresh the page and try again.")
    end

    let(:gift_params) do
      params[:is_gift] = "true"
      params[:gift] = {
        gifter_email: "gifter@gumroad.com",
        giftee_email: "giftee@gumroad.com",
        gift_note: "Happy birthday!",
      }
      params[:purchase][:email] = "gifter@gumroad.com"
      params[:custom_fields] = [
        { id: country_field.external_id, value: "Brazil" },
        { id: zip_field.external_id, value: "123456" }
      ]
      params
    end

    it "creates a gift and associated gifter and giftee purchases with the right fields" do
      purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

      gift = purchase.gift_given
      expect(gift).to be_successful
      expect(gift.gift_note).to eq "Happy birthday!"
      expect(gift.giftee_email).to eq "giftee@gumroad.com"
      expect(gift.gifter_email).to eq "gifter@gumroad.com"
      expect(gift.is_gifter_hidden).to eq false

      giftee_purchase = gift.giftee_purchase
      expect(giftee_purchase.quantity).to eq 1
      expect(giftee_purchase.purchase_state).to eq "gift_receiver_purchase_successful"
      expect(giftee_purchase.is_gift_sender_purchase).to be false
      expect(giftee_purchase.is_gift_receiver_purchase).to be true
      expect(giftee_purchase.price_cents).to eq 0
      expect(giftee_purchase.total_transaction_cents).to eq 0
      expect(giftee_purchase.displayed_price_cents).to eq 0
      expect(giftee_purchase.card_type).to be_nil
      expect(giftee_purchase.card_visual).to be_nil
      expect(giftee_purchase.custom_fields).to eq(
        [
          { name: "country", value: "Brazil", type: CustomField::TYPE_TEXT },
          { name: "zip", value: "123456", type: CustomField::TYPE_TEXT }
        ]
      )
      expect(giftee_purchase.street_address).to be_nil
      expect(giftee_purchase.city).to be_nil
      expect(giftee_purchase.state).to be_nil
      expect(giftee_purchase.zip_code).to be_nil
      expect(giftee_purchase.country).to be_nil
      expect(giftee_purchase.variant_attributes).to eq []

      # giftee purchase will have nil giftee_email, and gifter purchase will not
      gifter_purchase = gift.gifter_purchase
      expect(gifter_purchase.quantity).to eq 1
      expect(gifter_purchase.purchase_state).to eq "successful"
      expect(gifter_purchase.is_gift_sender_purchase).to be true
      expect(gifter_purchase.is_gift_receiver_purchase).to be false
      expect(gifter_purchase.card_type).to_not be_nil
      expect(gifter_purchase.card_visual).to_not be_nil
      expect(gifter_purchase.custom_fields).to eq(
        [
          { name: "country", value: "Brazil", type: CustomField::TYPE_TEXT },
          { name: "zip", value: "123456", type: CustomField::TYPE_TEXT }
        ]
      )
      expect(gifter_purchase.street_address).to be_nil
      expect(gifter_purchase.city).to be_nil
      expect(gifter_purchase.state).to be_nil
      expect(gifter_purchase.zip_code).to be_nil
      expect(gifter_purchase.country).to be_nil
      expect(gifter_purchase.variant_attributes).to eq []
    end

    it "sets the purchaser of giftee purchase to the user account with giftee email" do
      user = create(:user, email: gift_params[:gift][:giftee_email])

      purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

      gift = purchase.gift_given
      expect(gift).to be_successful
      expect(gift.gifter_purchase).to be_successful
      expect(gift.giftee_purchase.gift_receiver_purchase_successful?).to be true
      expect(gift.giftee_purchase.purchaser_id).to eq user.id
    end

    it "leaves the giftee purchase unattached until the account with giftee email is confirmed" do
      user = create(:unconfirmed_user, email: gift_params[:gift][:giftee_email])

      purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

      giftee_purchase = purchase.gift_given.giftee_purchase
      expect(giftee_purchase.gift_receiver_purchase_successful?).to be true
      expect(giftee_purchase.purchaser_id).to be_nil

      user.confirm
      AttachPastPurchasesToUserWorker.drain

      expect(giftee_purchase.reload.purchaser_id).to eq user.id
    end

    it "creates a giftee and a gifter purchase successfully if user with giftee email doesn't exist" do
      purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

      gift = purchase.gift_given
      expect(gift).to be_successful
      expect(gift.gifter_purchase).to be_successful
      expect(gift.giftee_purchase.gift_receiver_purchase_successful?).to be true
      expect(gift.giftee_purchase.purchaser_id).to be_nil
    end

    it "handles multi-quantity gifts" do
      gift_params[:purchase].merge!(quantity: 4, perceived_price_cents: 4 * price)

      purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

      gift = purchase.gift_given
      giftee_purchase = gift.giftee_purchase
      expect(giftee_purchase.quantity).to eq 4
      expect(giftee_purchase.purchase_state).to eq "gift_receiver_purchase_successful"

      gifter_purchase = gift.gifter_purchase
      expect(gifter_purchase.quantity).to eq 4
      expect(gifter_purchase.purchase_state).to eq "successful"
    end

    it "handles gifts of customizable price products" do
      product.update!(customizable_price: true)

      purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

      gift = purchase.gift_given
      expect(gift).to be_successful
    end

    context "with variants" do
      before :each do
        category = create(:variant_category, title: "sizes", link: product)
        @variant = create(:variant, name: "small", variant_category: category)

        gift_params[:variants] = [@variant.external_id]
      end

      it "associates the variants with the giftee purchase" do
        purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

        gift = purchase.gift
        giftee_purchase = gift.giftee_purchase
        expect(gift.state).to eq "successful"
        expect(giftee_purchase.variant_attributes).to eq [@variant]
      end

      context "that have limited quantity" do
        it "succeeds" do
          @variant.update!(max_purchase_count: 1)

          purchase, _ = Purchase::CreateService.new(
            product:,
            params: gift_params
          ).perform

          expect(purchase).to be_successful
        end
      end

      context "that are out of stock" do
        it "returns an error" do
          create(:purchase, link: product, variant_attributes: [@variant])

          @variant.update!(max_purchase_count: 1)

          _, error = Purchase::CreateService.new(
            product:,
            params: gift_params
          ).perform

          expect(error).to eq "Sold out, please go back and pick another option."
        end
      end
    end

    context "with offer codes" do
      let(:offer_code) { create(:offer_code, products: [product], amount_cents: 200, max_purchase_count: 1) }
      before :each do
        gift_params[:purchase].merge!(discount_code: offer_code.code, perceived_price_cents: price - 200)
      end

      it "allows gifting until the offer code is used up" do
        purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform
        expect(purchase).to be_successful

        gift_params[:purchase][:email] = "newgifter@gumroad.com"
        gift_params[:gift].merge!(
          gifter_email: "newgifter@gumroad.com",
          giftee_email: "newgiftee@gumroad.com"
        )

        purchase, error = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(purchase).not_to be_successful
        expect(error).to eq "Sorry, the discount code you wish to use has reached its usage limit."
      end

      it "does not associate the offer code with the giftee purchase" do
        purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

        giftee_purchase = purchase.gift.giftee_purchase
        expect(giftee_purchase.offer_code).to be_nil
      end
    end

    context "for a product that has already been gifted" do
      let!(:giftee_email) { "foo@foo.foo" }

      before :each do
        gift = create(:gift, giftee_email:)
        @gifter_purchase = create(:purchase, link: product, gift_given: gift, purchaser: user, email: user.email, is_gift_sender_purchase: true)
        create(:purchase, link: product, gift_received: gift, is_gift_receiver_purchase: true)
      end

      it "can't be bought again by the giftee" do
        giftee = create(:user, email: giftee_email)
        params[:purchase][:email] = giftee_email

        _, error = Purchase::CreateService.new(
          product:,
          params:,
          buyer: giftee
        ).perform

        expect(error).to eq "You have already paid for this product. It has been emailed to you. Do you want to buy it again?"
      end

      context "by a signed-in user" do
        it "can't be gifted again to the same person" do
          gift_params[:gift][:giftee_email] = giftee_email

          expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)

          purchase, error = Purchase::CreateService.new(
            product:,
            params: gift_params,
            buyer:
          ).perform

          gift = purchase.gift_given
          expect(error).to eq "This product was just sent as a gift to #{giftee_email}. Check with them before sending it again."
          expect(gift.state).to eq "failed"
          expect(gift.gifter_purchase).to be_nil
          expect(gift.giftee_purchase.purchase_state).to eq("gift_receiver_purchase_failed")
        end

        it "can be gifted again to other people" do
          gift_params[:gift][:giftee_email] = "newgiftee@gumroad.com"

          purchase, _ = Purchase::CreateService.new(
            product:,
            params: gift_params,
            buyer:
          ).perform

          gift = purchase.gift_given
          expect(gift.state).to eq "successful"
          expect(gift.gifter_purchase).not_to be_nil
          expect(gift.giftee_purchase).not_to be_nil
        end
      end

      context "when the earlier gift was sent long ago" do
        before :each do
          @gifter_purchase.update!(created_at: 2.days.ago)
        end

        it "can be gifted to the same person again" do
          gift_params[:gift][:giftee_email] = giftee_email

          purchase, error = Purchase::CreateService.new(
            product:,
            params: gift_params
          ).perform

          expect(error).to be_nil
          expect(purchase).to be_successful
          gift = purchase.gift_given
          expect(gift.state).to eq "successful"
          expect(gift.giftee_purchase.purchase_state).to eq "gift_receiver_purchase_successful"
        end
      end

      context "by a signed-out user" do
        it "can't be gifted again to the same person" do
          gift_params[:gift][:giftee_email] = giftee_email

          expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)

          purchase, error = Purchase::CreateService.new(
            product:,
            params: gift_params
          ).perform

          gift = purchase.gift_given
          expect(error).to eq "This product was just sent as a gift to #{giftee_email}. Check with them before sending it again."
          expect(gift.state).to eq "failed"
          expect(gift.gifter_purchase).to be_nil
          expect(gift.giftee_purchase.purchase_state).to eq("gift_receiver_purchase_failed")
        end

        it "can be gifted again to other people" do
          gift_params[:gift][:giftee_email] = "newgiftee@gumroad.com"

          purchase, _ = Purchase::CreateService.new(
            product:,
            params: gift_params
          ).perform

          gift = purchase.gift_given
          expect(gift.state).to eq "successful"
          expect(gift.gifter_purchase).not_to be_nil
          expect(gift.giftee_purchase).not_to be_nil
        end
      end

      context "when is gifting a membership product" do
        let(:product) { create(:membership_product, price_cents: price) }

        it "create the subscription for the giftee, without credit card" do
          user = create(:user, email: gift_params[:gift][:giftee_email])
          purchase = nil

          expect do
            purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform
          end.to change { product.subscriptions.count }.by(1)
          expect(purchase.purchase_state).to eq "successful"

          subscription = product.subscriptions.last
          expect(subscription.link).to eq product
          expect(subscription.cancelled_at).to be(nil)
          expect(subscription.failed_at).to be(nil)
          expect(subscription.user).to eq user
          expect(subscription.credit_card).to be_nil
        end

        context "when product has a free trial enabled" do
          before do
            product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
          end

          it "creates a subscription without free trial and charge the user immediately" do
            purchase = nil
            gift_params[:purchase][:is_original_subscription_purchase] = true

            expect do
              purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform
            end.to change { product.subscriptions.count }.by(1)

            expect(purchase.purchase_state).to eq "successful"
            expect(purchase.is_original_subscription_purchase).to be true
            expect(purchase.save_card).to be false
            expect(purchase.should_exclude_product_review).to be false

            subscription = product.subscriptions.last
            expect(subscription.link).to eq product
            expect(subscription.free_trial_ends_at).to be_nil
            expect(subscription.purchases.count).to eq 2
            expect(subscription.credit_card).to be_nil

            expect(Gift.last).to have_attributes(
              link: product,
              gift_note: gift_params[:gift][:gift_note],
            )

            expect(Gift.last.giftee_purchase).to have_attributes(
              email: gift_params[:gift][:giftee_email],
              is_original_subscription_purchase: false
            )
          end
        end
      end
    end

    describe "shipping" do
      before :each do
        product.update!(require_shipping: true)
        gift_params[:purchase].merge!(
          full_name: "Edgar Gumstein",
          street_address: "123 Gum Road",
          country: "US",
          state: "CA",
          city: "San Francisco",
          zip_code: "94117"
        )
      end

      it "records the shipping info in the giftee purchase" do
        purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

        giftee_purchase = purchase.gift.giftee_purchase
        expect(giftee_purchase.full_name).to eq "Edgar Gumstein"
        expect(giftee_purchase.street_address).to eq "123 Gum Road"
        expect(giftee_purchase.country).to eq "United States"
        expect(giftee_purchase.state).to eq "CA"
        expect(giftee_purchase.city).to eq "San Francisco"
        expect(giftee_purchase.zip_code).to eq "94117"
      end

      it "creates a shipment" do
        purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(purchase.shipment).to be_present
      end
    end

    context "when given giftee ID instead of email" do
      let(:giftee) { create(:user) }

      before do
        gift_params[:gift].delete(:giftee_email)
        gift_params[:gift][:giftee_id] = giftee.external_id
      end

      it "finds the giftee" do
        purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(purchase.gift.giftee_email).to eq giftee.email
        expect(purchase.gift.is_recipient_hidden).to eq true
        expect(purchase.gift.giftee_purchase.purchaser).to eq giftee
      end
    end

    it "hides the gifter from the recipient when hide_gifter is set" do
      gift_params[:gift][:hide_gifter] = true

      purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform

      expect(purchase.gift.is_gifter_hidden).to eq true
      expect(purchase.gift.giftee_purchase.gifter_hidden_from_recipient?).to eq true
    end

    context "but is missing giftee email" do
      it "returns an error message" do
        gift_params[:gift][:giftee_email] = nil

        expect do
          expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)
          _, error = Purchase::CreateService.new(product:, params: gift_params).perform
          expect(error).to eq "Giftee email can't be blank"
        end.to_not change(Gift, :count)
      end
    end

    context "but has an invalid giftee email" do
      it "returns an error message" do
        gift_params[:gift][:giftee_email] = "foo"

        expect do
          expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)
          _, error = Purchase::CreateService.new(product:, params: gift_params).perform
          expect(error).to eq "Giftee email is invalid"
        end.to_not change(Gift, :count)
      end
    end

    context "but current user is the creator" do
      it "returns an error message naming self-gifting and the discount-code alternative" do
        expect do
          _, error = Purchase::CreateService.new(
            product:,
            params: gift_params,
            buyer: product.user
          ).perform
          expect(error).to eq "You can't gift your own product. To give it away for free, create a 100% off discount code under Checkout > Discounts and share the checkout link."
        end.to_not change(Purchase, :count)
      end

      it "does not mention test purchases, which sellers read as a flag we can enable for them" do
        _, error = Purchase::CreateService.new(
          product:,
          params: gift_params,
          buyer: product.user
        ).perform

        expect(error).to be_present
        expect(error).to_not match(/test/i)
        expect(error).to_not match(/enabled/i)
      end

      # Purchase error messages reach the buyer through Receipt.tsx, which renders them with
      # dangerouslySetInnerHTML, so anything in this string is interpreted as markup rather than
      # text. The current wording contains "Checkout > Discounts"; a bare ">" is inert, but a "<"
      # or a bare "&" would be swallowed or mis-rendered. This pins that constraint so a future
      # rewording of the message cannot silently start emitting markup.
      it "returns a message that is safe to render as HTML" do
        _, error = Purchase::CreateService.new(
          product:,
          params: gift_params,
          buyer: product.user
        ).perform

        expect(error).to_not include("<")
        expect(error).to_not match(/&(?!amp;|lt;|gt;|quot;|#)/)
      end
    end

    context "but the gifter and giftee emails are the same" do
      it "returns an error message" do
        gifter_email = gift_params[:purchase][:email]
        gift_params[:gift][:giftee_email] = gifter_email

        expect do
          _, error = Purchase::CreateService.new(product:, params: gift_params).perform

          expect(error).to eq "You cannot gift a product to yourself. Please try gifting to another email."
        end.not_to change { Gift.count }
      end
    end

    context "but product cannot be gifted" do
      it "returns an error message" do
        not_giftable = create(:product, is_in_preorder_state: true)

        _, error = Purchase::CreateService.new(product: not_giftable, params: gift_params).perform

        expect(error).to eq "Gifting is not yet enabled for pre-orders."
      end
    end

    context "but the seller has disabled gifting at checkout" do
      it "returns a gifting-disabled error message and creates no gift" do
        not_giftable = create(:product)
        not_giftable.user.update!(gifting_disabled: true)

        expect do
          _, error = Purchase::CreateService.new(product: not_giftable, params: gift_params).perform

          expect(error).to eq "The creator has disabled gifting for their products."
        end.not_to change { Gift.count }
      end
    end

    context "but the gift fails to save" do
      it "returns an error message" do
        gift_params[:gift].merge!(giftee_email: nil, gifter_email: nil)

        _, error = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(error).to eq "Giftee email can't be blank"
      end
    end

    context "but the charge is declined" do
      it "creates failed purchases and returns an error message" do
        gift_params[:purchase][:chargeable] = failed_chargeable
        purchase, error = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(error).to eq("Your card was declined.")
        expect(purchase.purchase_state).to eq("failed")
        expect(purchase.gift_given.state).to eq("failed")
        expect(purchase.gift_given.giftee_purchase.purchase_state).to eq("gift_receiver_purchase_failed")
      end
    end

    context "but product only has one available" do
      before :each do
        product.update!(max_purchase_count: 1)
      end

      it "only allows one gift purchase" do
        purchase, _ = Purchase::CreateService.new(product:, params: gift_params).perform
        expect(purchase).to be_successful
        gift_params[:purchase][:email] = "newemail@gumroad.com"

        purchase, error = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(purchase).not_to be_successful
        expect(error).to eq "This product was just sent as a gift to giftee@gumroad.com. Check with them before sending it again."
      end

      it "does not allow purchase if quantity exceeds product availability" do
        gift_params[:purchase][:quantity] = 2

        purchase, error = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(purchase).not_to be_successful
        expect(error).to eq "You have chosen a quantity that exceeds what is available."
      end
    end

    # The receiver's row of a gift is a $0 row on the gifter's ip_address. Guests behind the same
    # NAT who took the product for free too often have already written a product/ip_address block,
    # and that block used to refuse the receiver's row and so fail a paid gift before the charge.
    context "when guest free downloads have blocked the product on the gifter's ip_address" do
      let(:blocked_ip_address) { "0.0.0.0" }
      let!(:free_download_code) { create(:offer_code, products: [product], amount_cents: nil, amount_percentage: 100) }

      def guest_free_download(email)
        guest_params = {
          purchase: {
            email:,
            quantity: 1,
            perceived_price_cents: 0,
            discount_code: free_download_code.code,
            ip_address: blocked_ip_address,
            session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
            is_mobile: false,
            browser_guid: SecureRandom.uuid,
          }
        }
        Purchase::CreateService.new(product:, params: guest_params).perform
      end

      # A successful paid row must carry a merchant account (Purchase#financial_transaction_validation),
      # and the charge path falls back to the seeded Gumroad Stripe account, which an unseeded test
      # database lacks. Same guard as the model spec's paid-gifter fixture.
      before do
        MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
          create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id)
      end

      before do
        3.times do |index|
          purchase, error = guest_free_download("guest-#{index}@example.com")

          expect(error).to be_nil
          expect(purchase).to be_successful
          expect(purchase.price_cents).to eq 0
          expect(purchase.purchaser).to be_nil
        end

        expect(PlatformBlock.product_ip_address.active.find_by(object_value: "#{product.id}:#{blocked_ip_address}")).to be_present
        expect(PlatformBlock.ip_address.active).to be_empty
        expect(PlatformBlock.product.active).to be_empty
      end

      it "still refuses a fourth guest free download from that ip_address" do
        purchase, error = guest_free_download("guest-3@example.com")

        expect(error).to eq "The transaction could not complete."
        expect(purchase.error_code).to eq PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT
        expect(purchase.owner_sign_in_lifts_product_block?).to be true
        expect(purchase).not_to be_successful
      end

      # The only example here that reaches Stripe. It is the baseline `gift_params` charge, so it
      # replays that example's cassette instead of recording a new one.
      it "completes a paid gift from that ip_address, including the receiver's free row, without refreshing the block",
         vcr: { cassette_name: "Purchase_CreateService/when_purchase_is_a_gift/creates_a_giftee_and_a_gifter_purchase_successfully_if_user_with_giftee_email_doesn_t_exist" } do
        expect(gift_params[:purchase][:ip_address]).to eq blocked_ip_address
        block = PlatformBlock.product_ip_address.active.find_by!(object_value: "#{product.id}:#{blocked_ip_address}")
        blocked_at = block.blocked_at

        purchase, error = Purchase::CreateService.new(product:, params: gift_params).perform

        expect(error).to be_nil
        expect(purchase).to be_successful
        expect(purchase.price_cents).to eq price
        expect(purchase.ip_address).to eq blocked_ip_address

        gift = purchase.gift_given
        expect(gift).to be_successful

        giftee_purchase = gift.giftee_purchase
        expect(giftee_purchase.purchase_state).to eq "gift_receiver_purchase_successful"
        expect(giftee_purchase.ip_address).to eq blocked_ip_address
        expect(giftee_purchase.price_cents).to eq 0
        expect(giftee_purchase.error_code).to be_nil

        expect(block.reload.blocked_at).to eq blocked_at
        expect(PlatformBlock.product_ip_address.active.count).to eq 1
      end

      it "still refuses a gift taken for free with the 100%-off code from that ip_address" do
        # Built standalone, like `guest_free_download`, rather than from `gift_params`: evaluating
        # `gift_params` evaluates `params`, whose chargeable calls Stripe and would need a cassette.
        free_gift_params = {
          purchase: {
            email: "gifter@gumroad.com",
            quantity: 1,
            perceived_price_cents: 0,
            discount_code: free_download_code.code,
            ip_address: blocked_ip_address,
            session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
            is_mobile: false,
            browser_guid: SecureRandom.uuid,
          },
          is_gift: "true",
          gift: {
            gifter_email: "gifter@gumroad.com",
            giftee_email: "giftee@gumroad.com",
            gift_note: "Happy birthday!",
          },
          custom_fields: [
            { id: country_field.external_id, value: "Brazil" },
            { id: zip_field.external_id, value: "123456" }
          ]
        }

        purchase, error = Purchase::CreateService.new(product:, params: free_gift_params).perform

        expect(error).to eq "The transaction could not complete."
        expect(purchase.price_cents).to eq 0
        expect(purchase.error_code).to eq PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT
        expect(purchase.owner_sign_in_lifts_product_block?).to be false
        expect(purchase).not_to be_successful
        expect(purchase.gift_given.state).to eq "failed"
        expect(purchase.gift_given.giftee_purchase.purchase_state).to eq "gift_receiver_purchase_failed"
      end
    end
  end

  context "when purchase is a test purchase" do
    it "sets the correct purchase_state and succeeded_at" do
      expect do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params:,
          buyer: user,
        ).perform

        expect(purchase.purchase_state).to eq "test_successful"
        expect(purchase.succeeded_at).to be_present
      end.to change { Purchase.count }.by 1
    end
  end

  # The counting rule in #block_fraudulent_free_purchases! already exempts the seller's own signed-in
  # downloads, but enforcement used to hold them anyway once GUESTS on the same ip_address armed the
  # block — refusing a seller checking delivery of their own $0 product from a shared network.
  context "when guest free downloads have blocked the seller's free product on the seller's ip_address" do
    let(:free_product) { create(:product, user:, price_cents: 0) }
    let(:shared_ip_address) { "0.0.0.0" }

    def free_download_params(email:)
      {
        purchase: {
          email:,
          quantity: 1,
          perceived_price_cents: 0,
          ip_address: shared_ip_address,
          session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
          is_mobile: false,
          browser_guid: SecureRandom.uuid,
        }
      }
    end

    before do
      3.times do |index|
        purchase, error = Purchase::CreateService.new(product: free_product, params: free_download_params(email: "guest-#{index}@example.com")).perform

        expect(error).to be_nil
        expect(purchase).to be_successful
        expect(purchase.purchaser).to be_nil
      end

      expect(PlatformBlock.product_ip_address.active.find_by(object_value: "#{free_product.id}:#{shared_ip_address}")).to be_present
      expect(PlatformBlock.ip_address.active).to be_empty
      expect(PlatformBlock.product.active).to be_empty
    end

    it "still refuses a fourth guest free download from that ip_address" do
      purchase, error = Purchase::CreateService.new(product: free_product, params: free_download_params(email: "guest-3@example.com")).perform

      expect(error).to eq "The transaction could not complete."
      expect(purchase.error_code).to eq PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT
      expect(purchase.owner_sign_in_lifts_product_block?).to be true
      expect(purchase).not_to be_successful
    end

    it "still refuses a guest free download that types in the seller's own email" do
      purchase, error = Purchase::CreateService.new(product: free_product, params: free_download_params(email: user.email)).perform

      expect(error).to eq "The transaction could not complete."
      expect(purchase.purchaser).to be_nil
      expect(purchase.error_code).to eq PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT
      expect(purchase.owner_sign_in_lifts_product_block?).to be true
      expect(purchase).not_to be_successful
    end

    it "still refuses a guest free download that types in an existing non-seller account's email, and that account becomes the purchaser" do
      other_user = create(:user)

      purchase, error = Purchase::CreateService.new(product: free_product, params: free_download_params(email: other_user.email)).perform

      expect(error).to eq "The transaction could not complete."
      expect(purchase.purchaser).to eq other_user
      expect(purchase.error_code).to eq PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT
      expect(purchase.owner_sign_in_lifts_product_block?).to be true
      expect(purchase).not_to be_successful
    end

    it "lets the signed-in seller download their own free product from that ip_address" do
      purchase, error = Purchase::CreateService.new(product: free_product, params: free_download_params(email: user.email), buyer: user).perform

      expect(error).to be_nil
      expect(purchase.purchaser).to eq user
      expect(purchase.ip_address).to eq shared_ip_address
      expect(purchase.price_cents).to eq 0
      expect(purchase.error_code).to be_nil
      expect(purchase.purchase_state).to eq "test_successful"
    end

    it "does not refresh the block when letting the signed-in seller download" do
      block = PlatformBlock.product_ip_address.active.find_by!(object_value: "#{free_product.id}:#{shared_ip_address}")
      blocked_at = block.blocked_at

      purchase, error = Purchase::CreateService.new(product: free_product, params: free_download_params(email: user.email), buyer: user).perform

      expect(error).to be_nil
      expect(purchase.purchase_state).to eq "test_successful"
      expect(block.reload.blocked_at).to eq blocked_at
      expect(PlatformBlock.product_ip_address.active.count).to eq 1
    end
  end

  context "with offer code" do
    let(:discount_cents) { 200 }
    let(:discounted_price) { price - discount_cents }

    it "applies a valid offer code" do
      offer_code = create(:offer_code, products: [product], amount_cents: discount_cents)

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: discounted_price,
      )

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).to be_successful
      expect(purchase.price_cents).to eq discounted_price
      expect(purchase.total_transaction_cents).to eq discounted_price
      expect(purchase.offer_code).to eq offer_code
      discount = purchase.purchase_offer_code_discount
      expect(discount).to be
      expect(discount.offer_code_amount).to eq 200
      expect(discount.offer_code_is_percent).to eq false
      expect(discount.pre_discount_minimum_price_cents).to eq discounted_price + discount_cents
    end

    it "applies a valid universal offer code" do
      offer_code = create(:universal_offer_code, code: "uni", user:, amount_cents: discount_cents)

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: discounted_price,
      )

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).to be_successful
      expect(purchase.price_cents).to eq discounted_price
      expect(purchase.total_transaction_cents).to eq discounted_price
    end

    it "allows non-ascii offer codes" do
      offer_code = create(:offer_code, products: [product], amount_cents: discount_cents, code: "ÕËëæç")

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: discounted_price,
      )

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).to be_successful
      expect(purchase.price_cents).to eq discounted_price
      expect(purchase.total_transaction_cents).to eq discounted_price
    end

    it "allows non-integer offer code amounts" do
      product.update!(price_cents: 350)

      offer_code = create(:offer_code, products: [product], amount_cents: 151)

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: 350 - 151,
        price_range: 1.99
      )

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.purchase_state).to eq "successful"
      expect(purchase.price_cents).to eq 199
      expect(purchase.total_transaction_cents).to eq 199
      discount = purchase.purchase_offer_code_discount
      expect(discount).to be
      expect(discount.offer_code_amount).to eq 151
      expect(discount.offer_code_is_percent).to eq false
      expect(discount.pre_discount_minimum_price_cents).to eq 350
    end

    it "applies an existing-customer discount for an authenticated qualifying buyer" do
      ownership_product = create(:product, user:)
      create(:purchase, purchaser: buyer, link: ownership_product, seller: user, price_cents: ownership_product.price_cents)
      offer_code = create(:offer_code,
                          products: [product],
                          ownership_products: [ownership_product],
                          existing_customers_only: true,
                          amount_cents: nil,
                          amount_percentage: 100)
      free_params = base_params.deep_dup

      free_params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: 0,
      )

      purchase, _ = Purchase::CreateService.new(product:, params: free_params, buyer:).perform

      expect(purchase).to be_successful
      expect(purchase.price_cents).to eq 0
      expect(purchase.offer_code).to eq offer_code
      expect(purchase.purchase_offer_code_discount.offer_code_amount).to eq 100
      expect(purchase.purchase_offer_code_discount.offer_code_is_percent).to eq true
    end

    it "rejects an existing-customer discount for a guest using a qualifying customer's email" do
      ownership_product = create(:product, user:)
      create(:purchase, purchaser: buyer, link: ownership_product, seller: user, price_cents: ownership_product.price_cents)
      offer_code = create(:offer_code,
                          products: [product],
                          ownership_products: [ownership_product],
                          existing_customers_only: true,
                          amount_cents: nil,
                          amount_percentage: 100)
      free_params = base_params.deep_dup

      free_params[:purchase].merge!(
        email: buyer.email,
        discount_code: offer_code.code,
        perceived_price_cents: 0,
      )

      purchase, error = Purchase::CreateService.new(product:, params: free_params).perform

      expect(error).to eq "Sorry, this discount code is only for existing customers."
      expect(purchase.purchase_state).to eq "failed"
      expect(purchase.error_code).to eq "offer_code_invalid"
      expect(purchase.offer_code).to be_nil
      expect(purchase.purchase_offer_code_discount).to be_nil
    end

    describe "on a gift checkout" do
      let(:ownership_product) { create(:product, user:) }
      let(:free_gift_params) do
        gift_params = base_params.deep_dup
        gift_params[:is_gift] = "true"
        gift_params[:gift] = { gifter_email: email, giftee_email: "giftee@example.com" }
        gift_params[:purchase][:perceived_price_cents] = 0
        gift_params
      end

      before do
        create(:purchase, purchaser: buyer, link: ownership_product, seller: user, price_cents: ownership_product.price_cents).update_column(:created_at, 2.months.ago)
      end

      it "rejects an existing-customer discount even for a qualifying buyer" do
        offer_code = create(:offer_code, products: [product], ownership_products: [ownership_product],
                                         existing_customers_only: true, amount_cents: nil, amount_percentage: 100)
        free_gift_params[:purchase][:discount_code] = offer_code.code

        purchase, error = Purchase::CreateService.new(product:, params: free_gift_params, buyer:).perform

        expect(error).to eq "Sorry, this discount code is for existing customers and can't be used on a gift."
        expect(purchase.purchase_state).to eq "failed"
        expect(purchase.error_code).to eq "offer_code_invalid"
        expect(purchase.offer_code).to be_nil
        expect(purchase.purchase_offer_code_discount).to be_nil
        expect(Gift.where(link: product).successful).to be_empty
      end

      it "prices a tiered discount at its zero-month tier, not the buyer's ownership tier" do
        offer_code = create(:tiered_offer_code, products: [product], ownership_products: [ownership_product],
                                                ownership_duration_tiers: [{ "months" => 0, "amount_percentage" => 50 }, { "months" => 1, "amount_percentage" => 100 }])
        free_gift_params[:purchase][:discount_code] = offer_code.code

        purchase, error = Purchase::CreateService.new(product:, params: free_gift_params, buyer:).perform

        # The owner tier would make the gift free; the zero-month tier prices it at half, so the
        # free checkout the client asked for is refused as a price change.
        expect(error).to eq "The price just changed! Refresh the page for the updated price."
        expect(purchase.price_cents).to eq 300
        expect(purchase.purchase_offer_code_discount.offer_code_amount).to eq 50
      end

      it "still applies a code that is open to everyone" do
        offer_code = create(:offer_code, products: [product], amount_cents: nil, amount_percentage: 100)
        free_gift_params[:purchase][:discount_code] = offer_code.code

        purchase, error = Purchase::CreateService.new(product:, params: free_gift_params, buyer:).perform

        expect(error).to be_nil
        expect(purchase).to be_successful
        expect(purchase.is_gift_sender_purchase).to be true
        expect(purchase.price_cents).to eq 0
        expect(purchase.offer_code).to eq offer_code
      end
    end

    it "applies a new-customers-only discount for an authenticated buyer with no purchase history" do
      offer_code = create(:offer_code,
                          products: [product],
                          new_customers_only: true,
                          amount_cents: nil,
                          amount_percentage: 100)
      free_params = base_params.deep_dup

      free_params[:purchase].merge!(
        email: buyer.email,
        discount_code: offer_code.code,
        perceived_price_cents: 0,
      )

      purchase, _ = Purchase::CreateService.new(product:, params: free_params, buyer:).perform

      expect(purchase).to be_successful
      expect(purchase.price_cents).to eq 0
      expect(purchase.offer_code).to eq offer_code
      expect(purchase.purchase_offer_code_discount.offer_code_amount).to eq 100
      expect(purchase.purchase_offer_code_discount.offer_code_is_percent).to eq true
    end

    it "rejects a new-customers-only discount for an authenticated buyer who has already purchased" do
      prior_product = create(:product, user:, price_cents: 100)
      create(:purchase, purchaser: buyer, link: prior_product, seller: user, purchase_state: "not_charged",
                        price_cents: prior_product.price_cents)
      offer_code = create(:offer_code,
                          products: [product],
                          new_customers_only: true,
                          amount_cents: nil,
                          amount_percentage: 100)
      free_params = base_params.deep_dup

      free_params[:purchase].merge!(
        email: buyer.email,
        discount_code: offer_code.code,
        perceived_price_cents: 0,
      )

      purchase, error = Purchase::CreateService.new(product:, params: free_params, buyer:).perform

      expect(error).to eq "This code is only for new customers of this store. The account or email used for this order has a previous purchase."
      expect(purchase.purchase_state).to eq "failed"
      expect(purchase.error_code).to eq "offer_code_invalid"
      expect(purchase.offer_code).to be_nil
      expect(purchase.purchase_offer_code_discount).to be_nil
    end

    context "when the buyer checks out as a guest" do
      let(:email) { "first.time@example.com" }
      let(:offer_code) { create(:offer_code, :for_new_customers, products: [product], amount_cents: nil, amount_percentage: 100) }
      let(:free_params) do
        base_params.deep_dup.tap { _1[:purchase].merge!(discount_code: offer_code.code, perceived_price_cents: 0) }
      end

      it "applies a new-customers-only discount for an email that has never bought from the seller" do
        purchase, error = Purchase::CreateService.new(product:, params: free_params).perform

        expect(error).to be_nil
        expect(purchase).to be_successful
        expect(purchase.offer_code).to eq offer_code
        expect(purchase.price_cents).to eq 0
      end

      it "rejects an email that bought another product from the seller, whatever its case" do
        create(:purchase, link: create(:product, user:), purchaser: nil, email: "First.Time@Example.com")

        purchase, error = Purchase::CreateService.new(product:, params: free_params).perform

        expect(error).to eq "This code is only for new customers of this store. The account or email used for this order has a previous purchase."
        expect(purchase.purchase_state).to eq "failed"
        expect(purchase.error_code).to eq "offer_code_invalid"
      end

      it "does not count the seller's other customers or other sellers' sales" do
        create(:purchase, link: create(:product, user:), purchaser: nil, email: "someone.else@example.com")
        create(:purchase, link: create(:product), purchaser: nil, email:)

        purchase, error = Purchase::CreateService.new(product:, params: free_params).perform

        expect(error).to be_nil
        expect(purchase).to be_successful
      end
    end

    it "rejects a signed-in buyer whose account already bought from the seller under another checkout email" do
      signed_in_buyer = create(:user, email: "account.holder@example.com")
      create(:purchase, link: create(:product, user:), purchaser: signed_in_buyer, email: "old.inbox@example.com")
      offer_code = create(:offer_code, :for_new_customers, products: [product], amount_cents: nil, amount_percentage: 100)
      free_params = base_params.deep_dup
      free_params[:purchase].merge!(email: "fresh.inbox@example.com", discount_code: offer_code.code, perceived_price_cents: 0)

      _purchase, error = Purchase::CreateService.new(product:, params: free_params, buyer: signed_in_buyer).perform

      expect(error).to eq "This code is only for new customers of this store. The account or email used for this order has a previous purchase."
    end

    it "rejects a signed-in buyer whose checkout email already bought from the seller as a guest" do
      signed_in_buyer = create(:user, email: "account.holder@example.com")
      create(:purchase, link: create(:product, user:), purchaser: nil, email: "Guest.Inbox@Example.com")
      offer_code = create(:offer_code, :for_new_customers, products: [product], amount_cents: nil, amount_percentage: 100)
      free_params = base_params.deep_dup
      free_params[:purchase].merge!(email: "guest.inbox@example.com", discount_code: offer_code.code, perceived_price_cents: 0)

      _purchase, error = Purchase::CreateService.new(product:, params: free_params, buyer: signed_in_buyer).perform

      expect(error).to eq "This code is only for new customers of this store. The account or email used for this order has a previous purchase."
    end

    it "allows purchases with offer codes in different currencies" do
      %i[eur gbp aud inr cad hkd sgd twd nzd].each do |currency|
        product.update!(price_currency_type: currency, price_cents: 15_000)
        offer_code = create(:offer_code, code: currency, currency_type: currency, products: [product], amount_cents: 3_000)
        params[:purchase].merge!(
          discount_code: offer_code.code,
          perceived_price_cents: 12_000,
          price_range: 120,
          ip_address: Faker::Internet.ip_v4_address,
          browser_guid: SecureRandom.uuid, # don't make Stripe think these are duplicate purchases
          chargeable: CardParamsHelper.build_chargeable(
            StripePaymentMethodHelper.success.to_stripejs_params,
            browser_guid
          )
        )

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(purchase.price_cents).to eq get_usd_cents(currency.to_s, 12_000)
        expect(purchase.total_transaction_cents).to eq get_usd_cents(currency.to_s, 12_000)
      end
    end

    context "with default discount code" do
      let(:default_offer_code) { create(:offer_code, products: [product], code: "DEFAULT10", amount_cents: discount_cents) }

      before do
        create(:merchant_account, user: product.user)
        product.update!(default_offer_code: default_offer_code)
      end

      it "tracks default_offer_code_id when the product's default offer code is used" do
        params[:purchase].merge!(
          discount_code: default_offer_code.code,
          perceived_price_cents: discounted_price,
        )

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase).to be_successful
        expect(purchase.offer_code).to eq(default_offer_code)
        expect(purchase.default_offer_code_id).to eq(default_offer_code.id)
      end

      it "does not track default_offer_code_id when a non-default offer code is used" do
        url_offer_code = create(:offer_code, products: [product], code: "URL20", amount_cents: discount_cents)

        params[:purchase].merge!(
          discount_code: url_offer_code.code,
          perceived_price_cents: discounted_price,
        )

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase).to be_successful
        expect(purchase.offer_code).to eq(url_offer_code)
        expect(purchase.default_offer_code_id).to be_nil
      end

      it "does not track default_offer_code_id when no discount code is used" do
        params[:purchase].merge!(
          discount_code: nil,
          perceived_price_cents: price,
        )

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase).to be_successful
        expect(purchase.offer_code).to be_nil
        expect(purchase.default_offer_code_id).to be_nil
      end
    end

    it "updates the used_count value for the offer code" do
      offer_code = create(:offer_code, products: [product], amount_cents: discount_cents)

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: discounted_price
      )

      Purchase::CreateService.new(product:, params:).perform

      expect(offer_code.reload.times_used).to eq 1
    end

    it "fails if the offer code is deleted" do
      offer_code = create(:offer_code, products: [product], amount_cents: discount_cents, deleted_at: Time.current)

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: discounted_price
      )

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(error).to eq "Sorry, the discount code you wish to use is invalid."
      expect(purchase.purchase_state).to eq "failed"
      expect(purchase.error_code).to eq "offer_code_invalid"
    end

    it "fails if the amount paid is less than it should be" do
      offer_code = create(:offer_code, products: [product], amount_cents: discount_cents)

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: discounted_price
      )

      [0, 0.9].each do |price_range|
        params[:purchase].merge!(price_range:)

        purchase, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq "Please enter an amount greater than or equal to the minimum."
        expect(purchase.error_code).to eq "price_cents_too_low"
        expect(purchase.purchase_state).to eq "failed"
      end
    end

    it "fails if the amount paid is less than it should be in any currency" do
      %i[eur gbp aud inr cad hkd sgd twd nzd].each do |currency|
        product.update!(price_currency_type: currency, price_cents: 15_000)
        offer_code = create(:offer_code, code: currency, currency_type: currency, products: [product], amount_cents: 3_000)
        params[:purchase].merge!(
          discount_code: offer_code.code,
          perceived_price_cents: 12_000,
          price_range: 119.99
        )

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "failed"
        expect(purchase.error_code).to eq "price_cents_too_low"
      end
    end

    it "fails if offer code has reached max purchase count" do
      offer_code = create(:offer_code, products: [product], amount_cents: discount_cents, max_purchase_count: 2)
      create(:purchase, offer_code:, quantity: 2)

      params[:purchase].merge!(
        discount_code: offer_code.code,
        perceived_price_cents: discounted_price,
        price_range: 1,
        quantity: 3
      )

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase.purchase_state).to eq "failed"
      expect(purchase.error_code).to eq "offer_code_sold_out"
    end

    describe "multi-quantity" do
      let(:offer_code) { create(:offer_code, products: [product], amount_cents: 100, max_purchase_count: 2) }

      it "allows multi-quantity purchases" do
        total_price = (price - 100) * 2
        params[:purchase].merge!(
          discount_code: offer_code.code,
          perceived_price_cents: total_price,
          quantity: 2
        )

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(purchase.price_cents).to eq total_price
        expect(purchase.total_transaction_cents).to eq total_price

        discount = purchase.purchase_offer_code_discount
        expect(discount).to be
        expect(discount.offer_code_amount).to eq 100
        expect(discount.offer_code_is_percent).to eq false
        expect(discount.pre_discount_minimum_price_cents).to eq price
      end

      it "fails when quantity exceeds offer code availability" do
        total_price = (price - 100) * 3
        params[:purchase].merge!(
          discount_code: offer_code.code,
          perceived_price_cents: total_price,
          price_range: 1,
          quantity: 3
        )

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "failed"
        expect(purchase.error_code).to eq "exceeding_offer_code_quantity"
      end
    end
  end

  context "with customizable price" do
    before :each do
      product.update!(customizable_price: true, price_cents: 0)
      params[:purchase].delete(:perceived_price_cents)
    end

    it "allows a free purchase" do
      params[:purchase].merge!(price_range: 0)

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).to be_successful
    end

    it "allows a purchase above minimum for the currency" do
      params[:purchase].merge!(price_range: 1_00) # USD minimum is $0.99

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).to be_successful
    end

    it "does not allow a purchase below minimum for the currency" do
      params[:purchase][:price_range] = 0.98 # USD minimum is $0.99

      purchase, _ = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).not_to be_successful
    end
  end

  describe "repeat purchases" do
    it "does not allow a repeat purchase from the same user" do
      Purchase::CreateService.new(product:, params:, buyer:).perform

      expect do
        _, error = Purchase::CreateService.new(product:, params:, buyer:).perform

        expect(error).to eq "You have already paid for this product. It has been emailed to you. Do you want to buy it again?"
      end.not_to change { Purchase.count }
    end

    context "when an earlier attempt is unfinished with no processor status" do
      def create_prior(purchase_state:, created_at:)
        create(:purchase, link: product, email:, ip_address: "0.0.0.0", purchase_state:, stripe_status: nil, created_at:)
      end

      it "blocks a retry past the 3-minute window" do
        create_prior(purchase_state: "in_progress", created_at: 5.minutes.ago)

        expect do
          _, error = Purchase::CreateService.new(product:, params:).perform

          expect(error).to eq "You have already attempted to purchase this product. We will email you shortly if the purchase is successful."
        end.not_to change { Purchase.successful.count }
      end

      it "still blocks it when the buyer confirms a repeat purchase" do
        create_prior(purchase_state: "in_progress", created_at: 14.minutes.ago)
        params[:purchase][:confirmed_duplicate_purchase] = true

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq "You have already attempted to purchase this product. We will email you shortly if the purchase is successful."
      end

      it "allows the purchase once #{"15 minutes"} have passed" do
        create_prior(purchase_state: "in_progress", created_at: 16.minutes.ago)

        expect do
          _, error = Purchase::CreateService.new(product:, params:).perform

          expect(error).to be_nil
        end.to change { Purchase.successful.count }.by(1)
      end

      it "keeps the 3-minute window for a successful prior" do
        create_prior(purchase_state: "successful", created_at: 5.minutes.ago)

        expect do
          _, error = Purchase::CreateService.new(product:, params:).perform

          expect(error).to be_nil
        end.to change { Purchase.successful.count }.by(1)
      end
    end

    context "when an unfinished earlier attempt has a payment intent" do
      let(:in_progress_error) { "You have already attempted to purchase this product. We will email you shortly if the purchase is successful." }
      let!(:prior) do
        purchase = create(:purchase, link: product, email:, ip_address: "0.0.0.0", purchase_state: "in_progress",
                                     stripe_transaction_id: nil, merchant_account: MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id),
                                     charge_processor_id: StripeChargeProcessor.charge_processor_id, created_at: 5.minutes.ago)
        purchase.create_processor_payment_intent!(intent_id: "pi_prior")
        purchase
      end

      def stub_intent(status:, last_payment_error: nil, next_action: nil)
        payment_intent = Stripe::PaymentIntent.construct_from(id: "pi_prior", status:, last_payment_error:, next_action:)
        allow(ChargeProcessor).to receive(:get_charge_intent).and_call_original
        allow(ChargeProcessor).to receive(:get_charge_intent).with(anything, "pi_prior")
                                                             .and_return(instance_double(StripeChargeIntent, payment_intent:))
      end

      it "fails a prior whose intent was declined, records the decline, cancels the intent, and lets the retry through" do
        stub_intent(status: "requires_payment_method", last_payment_error: { type: "invalid_request_error", code: "payment_intent_authentication_failure" })
        expect(ChargeProcessor).to receive(:cancel_payment_intent!).with(prior.merchant_account, "pi_prior")

        expect do
          _, error = Purchase::CreateService.new(product:, params:).perform

          expect(error).to be_nil
        end.to change { Purchase.successful.count }.by(1)

        expect(prior.reload).to be_failed
        expect(prior.stripe_error_code).to eq "payment_intent_authentication_failure"
      end

      it "fails the other purchases funded by the same declined cart intent" do
        sibling = create(:purchase, email:, purchase_state: "in_progress", stripe_transaction_id: nil,
                                    merchant_account: prior.merchant_account, charge_processor_id: StripeChargeProcessor.charge_processor_id)
        sibling.create_processor_payment_intent!(intent_id: "pi_prior")
        charge = create(:charge, merchant_account: prior.merchant_account, stripe_payment_intent_id: "pi_prior", client_confirmed: true)
        charge.purchases << prior << sibling
        stub_intent(status: "requires_payment_method", last_payment_error: { type: "card_error", code: "card_declined", decline_code: "generic_decline" })
        allow(ChargeProcessor).to receive(:cancel_payment_intent!)

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to be_nil
        expect(prior.reload).to be_failed
        expect(sibling.reload).to be_failed
        expect(sibling.stripe_error_code).to eq "card_declined_generic_decline"
      end

      it "keeps blocking while the intent awaits authentication" do
        stub_intent(status: "requires_action", next_action: { type: "use_stripe_sdk" }, last_payment_error: { type: "card_error", code: "card_declined" })
        expect(ChargeProcessor).not_to receive(:cancel_payment_intent!)

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq in_progress_error
        expect(prior.reload).to be_in_progress
      end

      it "keeps blocking while the intent is processing" do
        stub_intent(status: "processing", last_payment_error: { type: "card_error", code: "card_declined" })
        expect(ChargeProcessor).not_to receive(:cancel_payment_intent!)

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq in_progress_error
        expect(prior.reload).to be_in_progress
      end

      it "keeps blocking a requires_payment_method intent that was never attempted" do
        stub_intent(status: "requires_payment_method")
        expect(ChargeProcessor).not_to receive(:cancel_payment_intent!)

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq in_progress_error
        expect(prior.reload).to be_in_progress
      end

      it "keeps blocking when the intent cannot be read" do
        allow(ChargeProcessor).to receive(:get_charge_intent).and_call_original
        allow(ChargeProcessor).to receive(:get_charge_intent).with(anything, "pi_prior")
                                                             .and_raise(ChargeProcessorUnavailableError)

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq in_progress_error
        expect(prior.reload).to be_in_progress
      end

      it "keeps blocking when the declined intent cannot be canceled" do
        stub_intent(status: "requires_payment_method", last_payment_error: { type: "card_error", code: "card_declined" })
        allow(ChargeProcessor).to receive(:cancel_payment_intent!).and_raise(ChargeProcessorInvalidRequestError)

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq in_progress_error
        expect(prior.reload).to be_in_progress
        expect(prior.stripe_error_code).to be_nil
      end
    end
  end

  it "allows a purchase above $5,000 in a non-USD currency from an unverified seller",
     vcr: { cassette_name: "Purchase_CreateService/when_max_price_in_non-USD/allows_verified_purchase_over_1000" } do
    price_cents = (get_rate("gbp").to_f * 6_000_00).floor
    user.update!(verified: false)
    product.update!(price_currency_type: "gbp", price_cents:)
    params[:purchase].merge!(perceived_price_cents: price_cents)

    expect do
      Purchase::CreateService.new(product:, params:).perform
    end.to change { Purchase.successful.count }.by(1)
  end

  describe "payment methods" do
    context "using paypal order api" do
      it "sets paypal_order_id, purchase state successful and sets save_card attribute" do
        paypal_charge_double = double
        allow(paypal_charge_double).to receive(:flow_of_funds).and_return({})
        paypal_charge_intent_double = double
        allow(paypal_charge_intent_double).to receive(:succeeded?).and_return(true)
        allow(paypal_charge_intent_double).to receive(:requires_action?).and_return(false)
        allow(paypal_charge_intent_double).to receive(:charge).and_return(paypal_charge_double)
        allow_any_instance_of(Purchase).to receive(:create_charge_intent).and_return(paypal_charge_intent_double)
        allow_any_instance_of(Purchase).to receive(:save_charge_data)
        allow_any_instance_of(Purchase).to receive(:increment_sellers_balance!).and_return(true)
        allow_any_instance_of(Purchase).to receive(:financial_transaction_validation).and_return(true)
        paypal_order_id = "94X4WXHSGMSA2"
        base_params[:purchase][:paypal_order_id] = paypal_order_id
        base_params[:purchase][:chargeable] = CardParamsHelper.build_chargeable(
          { billing_agreement_id: "B-12345678910" },
          browser_guid
        )
        base_params[:purchase][:save_card] = true

        purchase, _ = Purchase::CreateService.new(
          product:,
          params: base_params
        ).perform

        expect(purchase.paypal_order_id).to eq paypal_order_id
        expect(purchase.successful?).to be true
        expect(purchase.save_card).to eq(true)
      end
    end

    context "using stripejs" do
      it "sets the card data handling mode" do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.card_data_handling_mode).to eq CardDataHandlingMode::TOKENIZE_VIA_STRIPEJS
      end

      it "sets the chargeable" do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.chargeable).to eq successful_card_chargeable
      end

      context "when purchase fails" do
        it "sets the proper state on the purchase" do
          base_params[:purchase][:chargeable] = failed_chargeable

          purchase, _ = Purchase::CreateService.new(product:, params: base_params).perform

          expect(purchase.purchase_state).to eq "failed"
          expect(purchase.card_country).to be_present
          expect(purchase.stripe_fingerprint).to be_present
        end

        it "sets the proper state on the purchase for a multi-quantity purchase" do
          base_params[:purchase].merge!(
            chargeable: failed_chargeable,
            perceived_price_cents: product.price_cents * 5,
            quantity: 5
          )

          purchase, _ = Purchase::CreateService.new(product:, params: base_params).perform

          expect(purchase.purchase_state).to eq "failed"
          expect(purchase.quantity).to eq 5
          expect(purchase.card_country).to be_present
          expect(purchase.stripe_fingerprint).to be_present
        end
      end

      context "when purchase succeeds" do
        it "sets the proper state on the purchase" do
          purchase, _ = Purchase::CreateService.new(product:, params:).perform

          expect(purchase.purchase_state).to eq "successful"
          expect(purchase.card_country).to be_present
          expect(purchase.stripe_fingerprint).to be_present
          expect(purchase.succeeded_at).to be_present
        end

        it "sets the proper state on the purchase for a multi-quantity purchase" do
          params[:purchase].merge!(perceived_price_cents: product.price_cents * 5, quantity: 5)

          purchase, _ = Purchase::CreateService.new(product:, params:).perform

          expect(purchase.purchase_state).to eq "successful"
          expect(purchase.quantity).to eq 5
          expect(purchase.card_country).to be_present
          expect(purchase.stripe_fingerprint).to be_present
          expect(purchase.succeeded_at).to be_present
        end
      end
    end
  end

  describe "API notifications" do
    context "digital product" do
      it "enqueues the post to ping job for 'sale' resource" do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, nil)
      end
    end

    context "membership product" do
      let(:product) { create(:membership_product, price_cents: price) }
      let(:tiered_membership_params) do
        subscription_params[:purchase][:is_original_subscription_purchase] = true
        subscription_params[:price_id] = product.default_price.external_id
        subscription_params[:variants] = [product.tiers.first.external_id]
        subscription_params
      end

      it "enqueues the post to ping job for 'sale' resource" do
        purchase, _ = Purchase::CreateService.new(
          product:,
          params: tiered_membership_params
        ).perform

        expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, nil)
      end

      context "with free trial enabled" do
        it "enqueues the post to ping job for 'sale' resource" do
          product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
          tiered_membership_params[:purchase][:is_free_trial_purchase] = true
          tiered_membership_params[:perceived_free_trial_duration] = { amount: product.free_trial_duration_amount, unit: product.free_trial_duration_unit }

          purchase, _ = Purchase::CreateService.new(
            product:,
            params: tiered_membership_params
          ).perform

          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, nil)
        end
      end
    end
  end

  context "with invalid params" do
    context "such as an invalid purchase price" do
      it "returns an error message" do
        params[:purchase].merge!(perceived_price_cents: Purchase::MAX_PRICE_RANGE.last + 1)

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq "Purchase price is invalid. Please check the price."
      end
    end

    context "such as invalid U.S. zip code when eligible for U.S. sales tax" do
      it "returns an error" do
        user = create(:user)
        product = create(:physical_product, user:)

        params[:purchase].merge!(
          country: Compliance::Countries::USA.alpha2,
          zip_code: "00000"
        )

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq "You entered a ZIP Code that doesn't exist within your country."
      end
    end

    context "such as invalid variants" do
      it "returns an error message" do
        variant_for_other_product = create(:variant, name: "Small")

        params[:variants] = [variant_for_other_product.external_id]

        _, error = Purchase::CreateService.new(product:, params:).perform

        expect(error).to eq "The product's variants have changed, please refresh the page!"
      end
    end
  end

  describe "coffee products" do
    context "no variants selected" do
      it "doesn't return an error message" do
        product.update!(native_type: Link::NATIVE_TYPE_COFFEE)
        create(:variant, variant_category: create(:variant_category, link: product), price_difference_cents: 100)

        params[:variants] = []

        purchase, error = Purchase::CreateService.new(product:, params:).perform

        expect(purchase).to be_successful
        expect(error).to be_nil
      end
    end
  end

  describe "call products", :freeze_time do
    before { travel_to(DateTime.parse("May 1 2024 UTC")) }

    let!(:call_product) { create(:call_product, :available_for_a_year, price_cents: price) }
    let!(:call_duration) { 30.minutes }
    let!(:call_option_30_minute) { create(:variant, name: "30 minute", duration_in_minutes: call_duration.in_minutes, variant_category: call_product.variant_categories.first) }
    let!(:call_start_time) { DateTime.parse("May 1 2024 10:28:30.123456 UTC") }
    let!(:normalized_call_start_time) { DateTime.parse("May 1 2024 10:28:00 UTC") }

    it "create a call with the correct start and end time" do
      params[:variants] = [call_option_30_minute.external_id]
      params[:call_start_time] = call_start_time.iso8601

      purchase, error = Purchase::CreateService.new(product: call_product, params:).perform

      expect(error).to be_nil
      expect(purchase.call.start_time).to eq(normalized_call_start_time)
      expect(purchase.call.end_time).to eq(normalized_call_start_time + call_duration)
    end

    it "allows gifting a call" do
      params[:is_gift] = true
      params[:gift] = {
        gifter_email: "gifter@gumroad.com",
        giftee_email: "giftee@gumroad.com",
        gift_note: "Happy birthday!",
      }
      params[:variants] = [call_option_30_minute.external_id]
      params[:call_start_time] = call_start_time.iso8601

      purchase, error = Purchase::CreateService.new(product: call_product, params:).perform

      expect(error).to be_nil
      expect(purchase.call.start_time).to eq(normalized_call_start_time)
      expect(purchase.call.end_time).to eq(normalized_call_start_time + call_duration)

      expect(purchase.gift_given).to be_successful
      giftee_purchase = purchase.gift_given.giftee_purchase
      expect(giftee_purchase.call.start_time).to eq(normalized_call_start_time)
      expect(giftee_purchase.call.end_time).to eq(normalized_call_start_time + call_duration)
    end

    context "missing variant selection" do
      it "returns an error" do
        params[:variants] = []
        params[:call_start_time] = call_start_time.iso8601

        _, error = Purchase::CreateService.new(product: call_product, params:).perform

        expect(error).to eq("Please select a start time.")
      end
    end

    context "missing call start time" do
      it "returns an error" do
        params[:variants] = [call_option_30_minute.external_id]
        params[:call_start_time] = nil

        _, error = Purchase::CreateService.new(product: call_product, params:).perform

        expect(error).to eq("Please select a start time.")
      end
    end

    context "invalid start time" do
      it "returns an error" do
        params[:variants] = [call_option_30_minute.external_id]
        params[:call_start_time] = "invalid"

        _, error = Purchase::CreateService.new(product: call_product, params:).perform

        expect(error).to eq("Please select a start time.")
      end
    end
  end

  describe "inventory protection" do
    let(:price) { 0 }
    let(:max_purchase_count) { 1 }

    it "prevents several parallel purchases to take more than the available inventory" do
      purchase_1, error_1, purchase_2, error_2 = Array.new(4)
      params_1 = base_params.deep_merge(purchase: { email: "purchaser_1@gumroad.com", browser_guid: SecureRandom.uuid })
      params_2 = base_params.deep_merge(purchase: { email: "purchaser_2@gumroad.com", browser_guid: SecureRandom.uuid })

      [
        Thread.new { purchase_1, error_1 = Purchase::CreateService.new(product:, params: params_1).perform },
        Thread.new { purchase_2, error_2 = Purchase::CreateService.new(product:, params: params_2).perform }
      ].each(&:join)

      expect(purchase_1.purchase_state).to eq("successful")
      expect(error_1).to eq(nil)
      # The following also tests that the semaphore was unlocked after processing purchase_1
      expect(purchase_2.purchase_state).to eq("failed")
      expect(error_2).to match(/sold out/i)
    end

    context "when an unexpected error is raised" do
      # Tests the `ensure` part of `#perform`
      it "automatically unlocks semaphore" do
        service = Purchase::CreateService.new(product:, params: base_params)
        expect(service).to receive(:build_purchase).and_raise(StandardError.new)
        expect { service.perform }.to raise_error(StandardError)

        # Another purchase can be made normally
        purchase, error = Purchase::CreateService.new(product:, params: base_params).perform
        expect(purchase.purchase_state).to eq("successful")
        expect(error).to eq(nil)
      end
    end

    context "when a lock can't be acquired before timeout" do
      let(:max_purchase_count) { 2 }

      # Tests a situation where too many people try to buy the same product at the same time.
      it "returns generic error" do
        Thread.new do # use new ActiveRecord connections
          timeout = 1.second
          stub_const("Purchase::CreateService::INVENTORY_LOCK_ACQUISITION_TIMEOUT", timeout)
          purchase_1, error_2 = Array.new(2)
          params_1 = base_params.deep_merge(purchase: { email: "purchaser_1@gumroad.com", browser_guid: SecureRandom.uuid })
          params_2 = base_params.deep_merge(purchase: { email: "purchaser_2@gumroad.com", browser_guid: SecureRandom.uuid })

          threads = []
          threads << Thread.new do
            service_1 = Purchase::CreateService.new(product:, params: params_1)
            # Simulate a situation where processing a purchase takes more than the allowed time
            allow(service_1).to receive(:build_purchase).with(any_args).and_wrap_original do |m, *args|
              $first_purchase_is_processing = true
              sleep timeout + 0.5 # => longer than the acquisition timeout, so the other purchase's lock acquisition will timeout
              m.call(*args)
            end
            purchase_1, _ = service_1.perform
          end
          threads << Thread.new do
            sleep(0.1) while $first_purchase_is_processing.nil? # waits until first thread is locking the product inventory
            _, error_2 = Purchase::CreateService.new(product:, params: params_2).perform
          end

          sleep(0.1) while threads.any?(&:alive?)
          expect(purchase_1.purchase_state).to eq("successful")
          expect(error_2).to match(/try again/i)

          # Test that the second purchaser can indeed try again successfully afterwards
          purchase_2, error_2 = Purchase::CreateService.new(product:, params: params_2).perform
          expect(purchase_2.purchase_state).to eq("successful")
          expect(error_2).to eq(nil)
        end.join
      end
    end
  end

  describe "custom fields" do
    let(:text_field) { create(:custom_field, products: [product], name: "Country", field_type: CustomField::TYPE_TEXT) }
    let(:checkbox_field) { create(:custom_field, products: [product], name: "Is that your real country?", field_type: CustomField::TYPE_CHECKBOX, required: true) }
    let(:terms_field) { create(:custom_field, products: [product], name: "https://example.com/terms", field_type: CustomField::TYPE_TERMS) }

    it "creates a purchase with custom fields" do
      params[:custom_fields] = [
        { id: text_field.external_id, value: "NZ" },
        { id: checkbox_field.external_id, value: true },
        { id: terms_field.external_id, value: true }
      ]

      expect do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq("successful")
        expect(purchase.purchase_custom_fields.count).to eq(3)
        expect(purchase.custom_fields).to eq(
          [
            { name: "Country", value: "NZ", type: CustomField::TYPE_TEXT },
            { name: "Is that your real country?", value: true, type: CustomField::TYPE_CHECKBOX },
            { name: "https://example.com/terms", value: true, type: CustomField::TYPE_TERMS },
          ]
        )
      end.to change { Purchase.count }.by 1
    end

    it "raises an error when a custom field is invalid" do
      params[:custom_fields] = [
        { id: text_field.external_id, value: "NZ" },
        { id: checkbox_field.external_id, value: false },
        { id: terms_field.external_id, value: true }
      ]

      purchase, error_message = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).not_to be_persisted
      expect(error_message).to eq("Purchase custom fields is invalid")
    end

    context "with bundle purchases" do
      let(:product) { create(:product, :bundle) }
      let(:bundle_terms_field) { create(:custom_field, products: [product.bundle_products.second.product], name: "https://example.com/terms2", field_type: CustomField::TYPE_TERMS) }

      before do
        text_field.products << product.bundle_products.first.product

        params[:bundle_products] = [
          {
            product_id: product.bundle_products.first.product.external_id,
            variant_id: nil,
            quantity: 1,
            custom_fields: [{ id: text_field.external_id, value: "NZ" }],
          },
          {
            product_id: product.bundle_products.second.product.external_id,
            variant_id: nil,
            quantity: 1,
            custom_fields: [{ id: bundle_terms_field.external_id, value: true }],
          }
        ]
        params[:purchase][:perceived_price_cents] = 100
        params[:custom_fields] = [
          { id: checkbox_field.external_id, value: true },
          { id: terms_field.external_id, value: true },
        ]
      end

      it "creates a purchase with bundle product custom fields" do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq("successful")
        expect(purchase.purchase_custom_fields.count).to eq(2)
        expect(purchase.custom_fields).to eq(
          [
            { name: "Is that your real country?", value: true, type: CustomField::TYPE_CHECKBOX },
            { name: "https://example.com/terms", value: true, type: CustomField::TYPE_TERMS },
          ]
        )
        expect(purchase.product_purchases.count).to eq(2)
        expect(purchase.product_purchases.first.custom_fields).to eq(
          [
            { name: "Country", value: "NZ", type: CustomField::TYPE_TEXT }
          ]
        )
        expect(purchase.product_purchases.second.custom_fields).to eq(
          [
            { name: "https://example.com/terms2", value: true, type: CustomField::TYPE_TERMS }
          ]
        )
      end

      it "saves custom fields on the original purchase when SCA is required" do
        allow_any_instance_of(StripeChargeIntent).to receive(:requires_action?).and_return(true)

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "in_progress"
        expect(purchase.purchase_custom_fields.count).to eq 4
        expect(purchase.purchase_custom_fields.first).to have_attributes(name: "Is that your real country?", value: true, bundle_product: nil)
        expect(purchase.purchase_custom_fields.second).to have_attributes(name: "https://example.com/terms", value: true, bundle_product: nil)
        expect(purchase.purchase_custom_fields.third).to have_attributes(name: "Country", value: "NZ", bundle_product: product.bundle_products.first)
        expect(purchase.purchase_custom_fields.fourth).to have_attributes(name: "https://example.com/terms2", value: true, bundle_product: product.bundle_products.second)
      end

      it "raises an error when a bundle product custom field is invalid" do
        params[:bundle_products].second[:custom_fields] = [
          { id: bundle_terms_field.external_id, value: false }
        ]

        purchase, error_message = Purchase::CreateService.new(product:, params:).perform

        expect(purchase).not_to be_persisted
        expect(error_message).to eq("Purchase custom fields is invalid")
      end
    end
  end

  describe "purchase on a Brazilian Stripe Connect account" do
    before do
      product.user.update!(check_merchant_account_is_linked: true)
      create(:merchant_account_stripe_connect, charge_processor_merchant_id: "acct_1QADdCGy0w4tFIUe", country: "BR", user: product.user)
      params[:purchase][:chargeable] = CardParamsHelper.build_chargeable(
        StripePaymentMethodHelper.success.with_zip_code(zip_code).to_stripejs_params.merge(product_permalink: product.unique_permalink),
        browser_guid
      )
      params[:purchase][:chargeable].prepare!
    end

    it "creates a purchase and sets Gumroad fees and taxes as 0" do
      expect do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(purchase.card_country).to be_present
        expect(purchase.stripe_fingerprint).to be_present
        expect(purchase.fee_cents).to eq 0
        expect(purchase.gumroad_tax_cents).to eq 0
        expect(purchase.tax_cents).to eq 0
      end.to change { Purchase.count }.by 1
    end

    it "creates a purchase with error if it has an affiliate" do
      expect do
        direct_affiliate = build(:direct_affiliate, seller: product.user)
        direct_affiliate.save(validate: false)
        params[:purchase][:affiliate_id] = direct_affiliate.id

        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.reload.purchase_state).to eq "failed"
        expect(purchase.error_code).to eq PurchaseErrorCode::BRAZILIAN_MERCHANT_ACCOUNT_WITH_AFFILIATE
      end.to change { Purchase.count }.by 1
    end
  end

  describe "seller has custom fee set" do
    before do
      product.user.update!(custom_fee_per_thousand: 50)
      params[:purchase][:chargeable] = CardParamsHelper.build_chargeable(
        StripePaymentMethodHelper.success.with_zip_code(zip_code).to_stripejs_params.merge(product_permalink: product.unique_permalink),
        browser_guid
      )
      params[:purchase][:chargeable].prepare!
    end

    it "creates a purchase and sets Gumroad fee as per the custom fee applicable to the seller" do
      expect do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform

        expect(purchase.purchase_state).to eq "successful"
        expect(purchase.card_country).to be_present
        expect(purchase.stripe_fingerprint).to be_present
        expect(purchase.fee_cents).to eq 127 # 5% of $6 + 50c + 2.9% of $6 + 30c
        expect(purchase.gumroad_tax_cents).to eq 0
        expect(purchase.tax_cents).to eq 0
      end.to change { Purchase.count }.by 1
    end
  end

  describe "commission deposit purchase" do
    let(:commission_product) { create(:commission_product) }

    it "sets is_commission_deposit_purchase to true" do
      purchase, _ = Purchase::CreateService.new(product: commission_product, params:).perform

      expect(purchase.is_commission_deposit_purchase).to be true
    end
  end

  describe "tipping" do
    before do
      params[:tip_cents] = 100
      params[:purchase][:perceived_price_cents] = 700
      params[:purchase][:price_cents] = 700
    end

    context "when tipping is enabled" do
      before { user.update!(tipping_enabled: true) }

      it "creates a purchase with a tip" do
        purchase, _ = Purchase::CreateService.new(product:, params:).perform


        expect(purchase).to be_successful
        expect(purchase.price_cents).to eq 700
        expect(purchase.tip.value_cents).to eq 100
      end

      context "when tip is too large" do
        before do
          params[:tip_cents] = 100
          params[:purchase][:perceived_price_cents] = 600
          params[:purchase][:price_cents] = 600
        end

        it "raises an error" do
          purchase, error = Purchase::CreateService.new(product:, params:).perform

          expect(purchase).to_not be_successful
          expect(error).to eq("Tip is too large for this purchase")
        end
      end

      context "when product is a membership" do
        let(:product) { create(:membership_product) }

        it "raises an error" do
          purchase, error = Purchase::CreateService.new(product:, params:).perform

          expect(purchase).to_not be_successful
          expect(error).to eq("Tip is not allowed for this product")
        end
      end

      context "when tip value is 0" do
        before do
          params[:tip_cents] = 0
          params[:purchase][:perceived_price_cents] = 600
          params[:purchase][:price_cents] = 600
        end

        it "creates a purchase without a tip" do
          purchase, _ = Purchase::CreateService.new(product:, params:).perform

          expect(purchase).to be_successful
          expect(purchase.price_cents).to eq 600
          expect(purchase.tip).to be_nil
        end
      end
    end

    context "when tipping is not enabled" do
      it "raises an error when attempting to add a tip" do
        purchase, error = Purchase::CreateService.new(product:, params:).perform

        expect(purchase).to_not be_successful
        expect(error).to eq("Tip is not allowed for this product")
      end
    end
  end

  describe "paying in installments" do
    let!(:installment_plan) { create(:product_installment_plan, link: product, number_of_installments: 3, recurrence: "monthly") }

    it "creates a purchase with installment plan" do
      params[:purchase][:perceived_price_cents] = 200
      params[:pay_in_installments] = true

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(error).to be_nil
      expect(purchase).to have_attributes(
        purchase_state: "successful",
        is_installment_payment: true,
        is_original_subscription_purchase: true
      )
      expect(purchase.subscription).to have_attributes(
        is_installment_plan: true,
        charge_occurrence_count: 3,
        recurrence: "monthly",
      )
      expect(purchase.subscription.credit_card).to be_present
      expect(purchase.subscription.last_payment_option.installment_plan).to eq(installment_plan)
    end

    it "fails when without an installment plan" do
      params[:purchase][:perceived_price_cents] = 200
      params[:pay_in_installments] = true
      product.installment_plan.mark_deleted!
      product.reload

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      # This error string is returned to the checkout page as-is, so assert the exact
      # buyer-facing message (no "Price cents" attribute prefix from full_messages).
      expect(error).to eq("The price just changed! Refresh the page for the updated price.")
      expect(purchase).to have_attributes(
        purchase_state: "failed",
        is_installment_payment: false,
        is_original_subscription_purchase: false
      )
      expect(purchase.subscription).to be_nil
    end

    it "does not allow gifting an installment plan" do
      params[:purchase][:perceived_price_cents] = 200
      params[:pay_in_installments] = true
      params[:is_gift] = "true"
      params[:gift] = {
        gifter_email: "gifter@gumroad.com",
        giftee_email: "giftee@gumroad.com",
        gift_note: "Happy birthday!",
      }

      purchase, error = Purchase::CreateService.new(product:, params:).perform

      expect(purchase).to be_nil
      expect(error).to eq("Gift purchases cannot be on installment plans.")
    end
  end

  describe "existing subscription handling" do
    # Cassettes recorded by existing examples in this block. Examples that make the same requests replay
    # them rather than carrying their own copy: a lone payment-method request, or a new membership charge.
    setup_cassette = "Purchase_CreateService/existing_subscription_handling/when_buyer_has_a_restartable_subscription/restarts_the_subscription_and_returns_the_original_purchase"
    new_purchase_cassette = "Purchase_CreateService/existing_subscription_handling/when_buyer_has_an_abandoned_in-progress_membership_purchase/allows_the_purchase"

    let(:membership_product) { create(:membership_product, user:, price_cents: price) }
    let(:membership_params) do
      bp = base_params.deep_dup
      bp[:purchase].delete(:perceived_price_cents)
      bp[:price_id] = membership_product.prices.alive.first.external_id
      bp[:purchase].merge!(
        card_data_handling_mode: "stripejs.0",
        credit_card_zipcode: zip_code,
        chargeable: successful_card_chargeable
      )
      bp
    end

    def create_subscription_for(product:, purchaser:, email:, **attrs)
      subscription = create(:subscription, link: product, user: purchaser)
      create(:purchase,
             link: product,
             purchaser: purchaser,
             email: email,
             subscription: subscription,
             is_original_subscription_purchase: true,
             price_cents: product.price_cents,
             variant_attributes: product.tiers.to_a
      )
      subscription.update!(attrs) if attrs.present?
      subscription
    end

    context "when buyer has an active subscription" do
      before do
        create_subscription_for(product: membership_product, purchaser: buyer, email: email)
      end

      it "returns an error and does not create a new purchase" do
        expect do
          purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:).perform

          expect(purchase).to be_nil
          expect(error).to eq("You already have an active subscription to this membership. Visit your Library to manage it.")
        end.not_to change(Purchase, :count)
      end
    end

    context "when buyer has a membership purchase whose payment is still settling" do
      # A slow payment method (like an ACH bank debit) leaves the original membership
      # purchase in_progress for days before the subscription becomes active, so the
      # active-subscription check can't catch a second attempt on its own.
      before do
        create(:membership_purchase,
               link: membership_product,
               purchaser: buyer,
               email: "other-email@example.com", # a different checkout email must not bypass the block
               purchase_state: "in_progress",
               stripe_status: "processing",
               created_at: 2.days.ago)
      end

      it "returns an error and does not create a new purchase" do
        expect do
          purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:).perform

          expect(purchase).to be_nil
          expect(error).to eq("Your payment for this membership is still processing. We will email you a receipt as soon as it completes — please do not pay again.")
        end.not_to change(Purchase, :count)
      end
    end

    context "when buyer has an abandoned in-progress membership purchase" do
      before do
        create(:membership_purchase,
               link: membership_product,
               purchaser: buyer,
               email: email,
               purchase_state: "in_progress",
               stripe_status: nil,
               created_at: 2.days.ago)
      end

      it "allows the purchase" do
        purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:).perform

        expect(error).to be_nil
        expect(purchase).to be_present
      end
    end

    context "when the seller lets buyers choose the membership length" do
      before do
        membership_product.update!(duration_in_months: 6, membership_length_choice_enabled: true)
        Feature.activate_user(:membership_length_choice, user)
      end

      def renews_for(choice)
        params = choice.nil? ? membership_params : membership_params.merge(renews_after_duration: choice)
        purchase, error = described_class.new(product: membership_product, params:, buyer:).perform
        expect(error).to be_nil
        purchase.renews_after_duration?
      end

      { true => true, "true" => true, false => false, "false" => false, nil => false }.each do |choice, renews|
        it "records #{renews ? "renewing" : "ending"} for a choice of #{choice.inspect}", vcr: { cassette_name: new_purchase_cassette } do
          expect(renews_for(choice)).to be(renews)
        end
      end

      it "does not opt a buyer into renewing from the seller's default alone", vcr: { cassette_name: new_purchase_cassette } do
        membership_product.update!(membership_renews_by_default: true)

        expect(renews_for(nil)).to be(false)
      end

      it "ignores a request to renew when the seller does not offer it", vcr: { cassette_name: new_purchase_cassette } do
        membership_product.update!(membership_length_choice_enabled: false)

        expect(renews_for(true)).to be(false)
      end

      it "ignores a request to renew a gift for both the sender and recipient", vcr: { cassette_name: new_purchase_cassette } do
        params = membership_params.merge(is_gift: true, gift: { giftee_email: "recipient@example.com" }, renews_after_duration: true)
        purchase, error = described_class.new(product: membership_product, params:, buyer:).perform

        expect(error).to be_nil
        expect(purchase.renews_after_duration?).to be(false)
        expect(purchase.gift_given.giftee_purchase.renews_after_duration?).to be(false)
      end

      it "ignores a request to renew while the feature is off", vcr: { cassette_name: new_purchase_cassette } do
        Feature.deactivate_user(:membership_length_choice, user)

        expect(renews_for(true)).to be(false)
      end
    end

    context "when buyer has a restartable subscription" do
      let!(:subscription) do
        create_subscription_for(
          product: membership_product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      let(:restart_params) { membership_params.merge(restart_intent: Checkout::RestartIntentToken.issue(product: membership_product, buyer:)) }

      %i[signed_in guest].each do |mode|
        it "stops a free trial checkout before a paid restart (#{mode})", vcr: { cassette_name: setup_cassette } do
          travel 2.months
          expect(subscription).to be_overdue_for_charge
          membership_product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
          customer = buyer if mode == :signed_in
          params = membership_params.merge(
            restart_intent: Checkout::RestartIntentToken.issue(product: membership_product, buyer: customer),
            perceived_free_trial_duration: { amount: 1, unit: "week" }
          )
          expect(Subscription::RestartAtCheckoutService).not_to receive(:new)

          if mode == :guest
            buyer.update_column(:email, "other@example.com")
            mail = instance_double(ActionMailer::MessageDelivery)
            expect(CustomerMailer).to receive(:subscription_magic_link).with(subscription.id, subscription.original_purchase.email).and_return(mail)
            expect(mail).to receive(:deliver_later).with(queue: "critical")
          else
            expect(CustomerMailer).not_to receive(:subscription_magic_link)
          end

          purchase, error = described_class.new(product: membership_product, params:, buyer: customer).perform

          expect(purchase).to be_nil
          expect(error).to include("You weren't charged for this membership.")
          expect(error).to include("Check your email to review the price and restart.") if mode == :guest
          expect(error).not_to include(subscription.external_id)
          expect(subscription.reload.token_expires_at).to be_future if mode == :guest
          expect(subscription.reload).not_to be_alive
        end
      end

      it "refuses a payment that the browser still has to confirm, because the restart would charge the saved card", vcr: { cassette_name: setup_cassette } do
        travel 2.months
        expect(Subscription::RestartAtCheckoutService).not_to receive(:new)

        purchase, error = described_class.new(product: membership_product, params: restart_params.merge(confirmation_token: "ctoken_123"), buyer:).perform

        expect(purchase).to be_nil
        expect(error).to eq("You weren't charged for this membership. To restart it, open an earlier receipt for it and select Manage membership.")
        expect(subscription.reload).not_to be_alive
      end

      it "restarts the subscription and returns the original purchase" do
        updater_service = instance_double(Subscription::UpdaterService)
        allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
        allow(updater_service).to receive(:perform).and_return({ success: true, success_message: "Membership restarted" })

        purchase, error = Purchase::CreateService.new(product: membership_product, params: restart_params, buyer:).perform

        expect(error).to be_nil
        expect(purchase).to eq(subscription.original_purchase)
      end

      context "when the seller lets buyers choose the membership length" do
        before do
          membership_product.update!(duration_in_months: 6, membership_length_choice_enabled: true)
          Feature.activate_user(:membership_length_choice, user)
        end

        def restart_with(choice)
          described_class.new(product: membership_product, params: restart_params.merge(renews_after_duration: choice), buyer:).perform
        end

        [
          [6, true, 'You weren\'t charged for this membership. To restart your earlier membership, change Length to "Ends after 6 months".'],
          [nil, false, 'You weren\'t charged for this membership. To restart your earlier membership, change Length to "Renews automatically".'],
        ].each do |charge_occurrence_count, choice, message|
          it "refuses a restart when the buyer picked #{choice ? "renewing" : "ending"} and the earlier membership differs" do
            subscription.update!(charge_occurrence_count:)
            expect(Subscription::RestartAtCheckoutService).not_to receive(:new)

            expect do
              purchase, error = restart_with(choice)

              expect(purchase).to be_nil
              expect(error).to eq(message)
            end.not_to change(Purchase, :count)
          end

          it "restarts when the buyer picked #{choice ? "ending" : "renewing"} and the earlier membership matches" do
            subscription.update!(charge_occurrence_count:)
            updater_service = instance_double(Subscription::UpdaterService, perform: { success: true, success_message: "Membership restarted" })
            allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)

            purchase, error = restart_with(!choice)

            expect(error).to be_nil
            expect(purchase).to eq(subscription.original_purchase)
          end

          it "refuses a restart when the buyer picked #{choice ? "renewing" : "ending"} and the seller changed the length since", vcr: { cassette_name: setup_cassette } do
            subscription.update!(charge_occurrence_count: 12)
            expect(Subscription::RestartAtCheckoutService).not_to receive(:new)

            expect do
              purchase, error = restart_with(choice)

              expect(purchase).to be_nil
              expect(error).to eq("You weren't charged for this membership. Your earlier membership was for 12 months. To restart it, select Manage membership in your receipt.")
            end.not_to change(Purchase, :count)
          end
        end

        it "compares lengths in months, not in charges", vcr: { cassette_name: setup_cassette } do
          membership_product.update!(duration_in_months: 12)
          subscription.price.update!(recurrence: BasePrice::Recurrence::QUARTERLY)
          subscription.update!(charge_occurrence_count: 4)
          updater_service = instance_double(Subscription::UpdaterService, perform: { success: true, success_message: "Membership restarted" })
          allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)

          _purchase, error = restart_with(false)

          expect(error).to be_nil
        end

        context "when checkout offers no choice" do
          def restart_without_choice
            described_class.new(product: membership_product, params: restart_params, buyer:).perform
          end

          def expect_restart_refused
            expect(Subscription::RestartAtCheckoutService).not_to receive(:new)

            expect do
              purchase, error = restart_without_choice

              expect(purchase).to be_nil
              expect(error).to eq("You weren't charged for this membership. Your earlier membership had no end date. To restart it, select Manage membership in your receipt.")
            end.not_to change(Purchase, :count)
          end

          def expect_restarted
            updater_service = instance_double(Subscription::UpdaterService, perform: { success: true, success_message: "Membership restarted" })
            allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)

            purchase, error = restart_without_choice

            expect(error).to be_nil
            expect(purchase).to eq(subscription.original_purchase)
          end

          context "and the buyer picked renewing earlier" do
            before { subscription.original_purchase.update!(renews_after_duration: true) }

            it "refuses the restart when the seller turned the option off", vcr: { cassette_name: setup_cassette } do
              membership_product.update!(membership_length_choice_enabled: false)

              expect_restart_refused
            end

            it "refuses the restart while the feature is off", vcr: { cassette_name: setup_cassette } do
              Feature.deactivate_user(:membership_length_choice, user)

              expect_restart_refused
            end

            it "refuses the restart from a checkout page opened before the seller offered the choice", vcr: { cassette_name: setup_cassette } do
              expect_restart_refused
            end

            it "refuses the restart after a plan change", vcr: { cassette_name: setup_cassette } do
              membership_product.update!(membership_length_choice_enabled: false)
              first_purchase = subscription.original_purchase
              create(:membership_purchase, link: membership_product, subscription:, purchaser: buyer, email:, purchase_state: "not_charged")
              first_purchase.update!(is_archived_original_subscription_purchase: true)
              subscription.reload
              expect(subscription.original_purchase).not_to eq(first_purchase)

              expect_restart_refused
            end

            it "restarts when the seller removed the length", vcr: { cassette_name: setup_cassette } do
              membership_product.update!(duration_in_months: nil)

              expect_restarted
            end
          end

          it "restarts a membership from before the seller set a length", vcr: { cassette_name: setup_cassette } do
            membership_product.update!(membership_length_choice_enabled: false)

            expect_restarted
          end

          it "restarts a membership that ends", vcr: { cassette_name: setup_cassette } do
            membership_product.update!(membership_length_choice_enabled: false)
            subscription.update!(charge_occurrence_count: 6)

            expect_restarted
          end
        end
      end

      context "without a restart intent" do
        it "refuses the line before restarting or creating a new subscription", vcr: { cassette_name: setup_cassette } do
          expect(Subscription::UpdaterService).not_to receive(:new)

          expect do
            purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:).perform

            expect(purchase).to be_nil
            expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
          end.not_to change { [Purchase.count, Subscription.count] }

          expect(subscription.reload.deactivated_at).to be_present
        end

        it "logs the refusal without reporting to Sentry", vcr: { cassette_name: setup_cassette } do
          expect(ErrorNotifier).not_to receive(:notify)
          allow(Rails.logger).to receive(:info).and_call_original

          Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:).perform

          expect(Rails.logger).to have_received(:info).with(/Refused cart checkout of lapsed membership: subscription_id=#{subscription.id} product_id=#{membership_product.id}/)
        end

        it "still buys a new subscription when the buyer explicitly asks for one", vcr: { cassette_name: new_purchase_cassette } do
          expect(Subscription::UpdaterService).not_to receive(:new)

          purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(force_new_subscription: true), buyer:).perform

          expect(error).to be_nil
          expect(purchase).to be_present
          expect(purchase.subscription).not_to eq(subscription)
        end
      end

      it "refuses an intent from before the subscription was cancelled", vcr: { cassette_name: setup_cassette } do
        stale_intent = travel_to(3.days.ago) { Checkout::RestartIntentToken.issue(product: membership_product, buyer:) }
        expect(Subscription::UpdaterService).not_to receive(:new)

        purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(restart_intent: stale_intent), buyer:).perform

        expect(purchase).to be_nil
        expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
      end

      it "refuses an intent issued to a different buyer", vcr: { cassette_name: setup_cassette } do
        other_buyers_intent = Checkout::RestartIntentToken.issue(product: membership_product, buyer: create(:user))
        expect(Subscription::UpdaterService).not_to receive(:new)

        _, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(restart_intent: other_buyers_intent), buyer:).perform

        expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
      end

      it "returns SCA data when the restart requires card action" do
        updater_service = instance_double(Subscription::UpdaterService)
        allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
        allow(updater_service).to receive(:perform).and_return({
                                                                 success: true,
                                                                 requires_card_action: true,
                                                                 client_secret: "pi_123_secret_456",
                                                                 purchase: { id: "ext_id", stripe_connect_account_id: "acct_123" }
                                                               })

        purchase, error, sca_response = Purchase::CreateService.new(product: membership_product, params: restart_params, buyer:).perform

        expect(purchase).to be_nil
        expect(error).to be_nil
        expect(sca_response).to include(
          requires_card_action: true,
          client_secret: "pi_123_secret_456",
          purchase: { id: "ext_id", stripe_connect_account_id: "acct_123" }
        )
      end

      context "when the product has a free trial" do
        let(:trial_params) { { perceived_free_trial_duration: { unit: "week", amount: 1 } } }

        before { membership_product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week) }

        it "rejects a quote without a trial when the buyer still has paid time", vcr: { cassette_name: setup_cassette } do
          expect(subscription).not_to be_overdue_for_charge
          expect(Subscription::UpdaterService).not_to receive(:new)

          _, error = Purchase::CreateService.new(product: membership_product, params: restart_params, buyer:).perform

          expect(error).to eq("Invalid free trial information provided. Please try again.")
        end

        it "restarts at once from a checkout that quoted the restart without the trial", vcr: { cassette_name: setup_cassette } do
          travel 2.months
          expect(subscription).to be_overdue_for_charge
          updater_service = instance_double(Subscription::UpdaterService)
          allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
          allow(updater_service).to receive(:perform).and_return({ success: true, success_message: "Membership restarted" })

          purchase, error = Purchase::CreateService.new(product: membership_product, params: restart_params, buyer:).perform

          expect(error).to be_nil
          expect(purchase).to eq(subscription.original_purchase)
        end

        it "still requires the trial quote from a buyer whose lapsed membership cannot be restarted", vcr: { cassette_name: setup_cassette } do
          subscription.update!(cancelled_by_admin: true)

          _, error = Purchase::CreateService.new(product: membership_product, params: restart_params, buyer:).perform

          expect(error).to eq("Invalid free trial information provided. Please try again.")
        end
      end
    end

    context "when the only subscription is not restartable" do
      def refused_and_nothing_charged(params)
        expect(Subscription::UpdaterService).not_to receive(:new)

        expect do
          purchase, error = Purchase::CreateService.new(product: membership_product, params:, buyer:).perform

          expect(purchase).to be_nil
          expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
        end.not_to change { [Purchase.count, Subscription.count] }
      end

      context "because it ended" do
        let!(:subscription) { create_subscription_for(product: membership_product, purchaser: buyer, email: email, ended_at: 1.day.ago, deactivated_at: 1.day.ago) }

        it "refuses a stale line instead of buying a new subscription", vcr: { cassette_name: setup_cassette } do
          refused_and_nothing_charged(membership_params)
        end

        it "lets the buyer start a new subscription from the product page", vcr: { cassette_name: new_purchase_cassette } do
          intent = Checkout::RestartIntentToken.issue(product: membership_product, buyer:)

          purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(restart_intent: intent), buyer:).perform

          expect(error).to be_nil
          expect(purchase.subscription).not_to eq(subscription)
        end

        it "lets a signed-in buyer pick a new subscription explicitly with force_new_subscription", vcr: { cassette_name: new_purchase_cassette } do
          purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(force_new_subscription: true), buyer:).perform

          expect(error).to be_nil
          expect(purchase.subscription).not_to eq(subscription)
        end

        it "refuses an intent issued before the subscription ended", vcr: { cassette_name: setup_cassette } do
          subscription.update!(ended_at: 1.minute.ago, deactivated_at: 1.minute.ago)
          intent = travel_to(1.hour.ago) { Checkout::RestartIntentToken.issue(product: membership_product, buyer:) }

          refused_and_nothing_charged(membership_params.merge(restart_intent: intent))
        end
      end

      context "because an admin cancelled it" do
        let!(:subscription) { create_subscription_for(product: membership_product, purchaser: buyer, email: email, cancelled_at: 1.day.ago, cancelled_by_admin: true, deactivated_at: 1.day.ago) }

        it "refuses a stale line instead of buying a new subscription", vcr: { cassette_name: setup_cassette } do
          refused_and_nothing_charged(membership_params)
        end

        it "never restarts the barred subscription even with a fresh intent", vcr: { cassette_name: new_purchase_cassette } do
          expect(Subscription::UpdaterService).not_to receive(:new)
          intent = Checkout::RestartIntentToken.issue(product: membership_product, buyer:)

          Purchase::CreateService.new(product: membership_product, params: membership_params.merge(restart_intent: intent), buyer:).perform

          expect(subscription.reload.deactivated_at).to be_present
          expect(subscription.cancelled_by_admin?).to be true
        end
      end

      context "for a logged-out email" do
        let!(:subscription) { create_subscription_for(product: membership_product, purchaser: create(:user), email: email, ended_at: 1.day.ago, deactivated_at: 1.day.ago) }

        it "refuses a stale line, even with force_new_subscription", vcr: { cassette_name: setup_cassette } do
          expect(Subscription::UpdaterService).not_to receive(:new)

          purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(force_new_subscription: true)).perform

          expect(purchase).to be_nil
          expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
        end
      end
    end

    context "when a newer subscription is active and an older one is deactivated" do
      let!(:old_subscription) { create_subscription_for(product: membership_product, purchaser: buyer, email: email, cancelled_at: 3.days.ago, deactivated_at: 3.days.ago) }
      let!(:active_subscription) { create_subscription_for(product: membership_product, purchaser: buyer, email: email) }

      it "returns the already-subscribed error, not the stale-line refusal, and never restarts the old one", vcr: { cassette_name: setup_cassette } do
        expect(Subscription::UpdaterService).not_to receive(:new)

        purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:).perform

        expect(purchase).to be_nil
        expect(error).to eq("You already have an active subscription to this membership. Visit your Library to manage it.")
      end
    end

    context "when an older subscription is restartable and a newer one ended after the buyer arrived" do
      let!(:restartable) { create_subscription_for(product: membership_product, purchaser: buyer, email: email, cancelled_at: 5.days.ago, deactivated_at: 5.days.ago) }

      it "refuses the restart because the intent predates the latest deactivation", vcr: { cassette_name: setup_cassette } do
        intent = Checkout::RestartIntentToken.issue(product: membership_product, buyer:)
        travel_to(1.minute.from_now) do
          create_subscription_for(product: membership_product, purchaser: buyer, email: email, ended_at: Time.current, deactivated_at: Time.current)
          expect(Subscription::UpdaterService).not_to receive(:new)

          _, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(restart_intent: intent), buyer:).perform

          expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
        end
      end
    end

    context "when purchase is a gift" do
      let!(:subscription) do
        create_subscription_for(
          product: membership_product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      it "skips subscription check" do
        membership_params[:is_gift] = "true"
        membership_params[:gift] = {
          giftee_email: "giftee@gumroad.com",
          gift_note: "Happy birthday!",
        }

        service = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:)
        expect(service.send(:should_check_for_restartable_subscription?)).to be false
      end
    end

    context "when logged-out user with email matching an active subscription" do
      before do
        create_subscription_for(product: membership_product, purchaser: create(:user), email: email)
      end

      it "returns an explicit already-subscribed error" do
        purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params).perform

        expect(purchase).to be_nil
        expect(error).to eq("This email address already has an active subscription to this membership. We've emailed it a link to manage the subscription — check your inbox.")
      end

      it "logs the attempt without reporting to Sentry" do
        expect(ErrorNotifier).not_to receive(:notify)
        allow(Rails.logger).to receive(:info).and_call_original

        Purchase::CreateService.new(product: membership_product, params: membership_params).perform

        expect(Rails.logger).to have_received(:info).with(/Existing subscription checkout attempt: subscription_id=\d+ product_id=#{membership_product.id}/)
      end
    end

    context "when logged-out user with email matching a restartable subscription" do
      let!(:subscription) do
        sub = create_subscription_for(
          product: membership_product,
          purchaser: create(:user),
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
        sub
      end

      it "restarts the subscription" do
        updater_service = instance_double(Subscription::UpdaterService)
        allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
        allow(updater_service).to receive(:perform).and_return({ success: true, success_message: "Membership restarted" })
        restart_intent = Checkout::RestartIntentToken.issue(product: membership_product, buyer: nil)

        purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(restart_intent:)).perform

        expect(error).to be_nil
        expect(purchase).to eq(subscription.original_purchase)
      end

      it "refuses the restart without a restart intent", vcr: { cassette_name: setup_cassette } do
        expect(Subscription::UpdaterService).not_to receive(:new)

        purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params).perform

        expect(purchase).to be_nil
        expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
      end

      it "refuses the restart even when force_new_subscription is sent, because only a signed-in buyer can skip the check", vcr: { cassette_name: setup_cassette } do
        expect(Subscription::UpdaterService).not_to receive(:new)

        purchase, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(force_new_subscription: true)).perform

        expect(purchase).to be_nil
        expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
      end

      it "refuses a signed-in buyer's intent when the checkout is a guest checkout", vcr: { cassette_name: setup_cassette } do
        expect(Subscription::UpdaterService).not_to receive(:new)
        signed_in_intent = Checkout::RestartIntentToken.issue(product: membership_product, buyer: create(:user))

        _, error = Purchase::CreateService.new(product: membership_product, params: membership_params.merge(restart_intent: signed_in_intent)).perform

        expect(error).to eq(Purchase::CreateService.restart_not_requested_message(membership_product))
      end

      context "when the product has a free trial" do
        let(:guest_trial_params) do
          membership_params.merge(
            restart_intent: Checkout::RestartIntentToken.issue(product: membership_product, buyer: nil),
            perceived_free_trial_duration: { unit: "week", amount: 1 }
          )
        end

        before { membership_product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week) }

        it "refuses a guest checkout that left out the trial quote", vcr: { cassette_name: setup_cassette } do
          expect(Subscription::UpdaterService).not_to receive(:new)

          _, error = Purchase::CreateService.new(product: membership_product, params: guest_trial_params.except(:perceived_free_trial_duration)).perform

          expect(error).to eq("Invalid free trial information provided. Please try again.")
        end
      end
    end

    context "when a guest asks for a new subscription in a checkout in a frame on the seller's site" do
      let(:framed_params) { membership_params.merge(force_new_subscription: true, embedded: true) }

      before { Feature.activate_user(:embedded_checkout, user) }

      { "an active" => {}, "a lapsed" => { cancelled_at: 1.day.ago, cancelled_by_buyer: true, deactivated_at: 1.day.ago } }.each do |state, attrs|
        context "and the email has #{state} subscription" do
          let!(:subscription) { create_subscription_for(product: membership_product, purchaser: create(:user), email:, **attrs) }

          it "buys a new one and leaves the old one as it is", vcr: { cassette_name: new_purchase_cassette } do
            expect(Subscription::UpdaterService).not_to receive(:new)

            purchase, error = Purchase::CreateService.new(product: membership_product, params: framed_params).perform

            expect(error).to be_nil
            expect(purchase.subscription).not_to eq(subscription)
            expect(subscription.reload.alive?).to be(attrs.empty?)
          end

          it "refuses it without the request, outside a frame, and for a seller without the feature", vcr: { cassette_name: setup_cassette } do
            refuses = lambda do |params|
              purchase, error = Purchase::CreateService.new(product: membership_product, params:).perform
              expect(purchase).to be_nil
              expect(error).to be_present
            end

            expect do
              refuses.call(framed_params.merge(force_new_subscription: false))
              refuses.call(framed_params.merge(embedded: false))
              Feature.deactivate_user(:embedded_checkout, user)
              refuses.call(framed_params)
            end.not_to change { [Purchase.count, Subscription.count] }
          end
        end
      end
    end

    context "when subscription was cancelled by seller" do
      before do
        create_subscription_for(
          product: membership_product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_admin: true,
          deactivated_at: 1.day.ago
        )
      end

      it "does not find a restartable subscription" do
        restartable = Subscription.restartable_for_product_and_buyer(product: membership_product, buyer:)
        expect(restartable).to be_nil
      end
    end

    context "when buyer has a test subscription" do
      before do
        create_subscription_for(product: membership_product, purchaser: buyer, email: email, is_test_subscription: true)
      end

      it "does not treat it as an active subscription" do
        service = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:)
        _, error = service.send(:handle_existing_subscription)

        expect(error).to be_nil
      end
    end

    context "when buyer has a deactivated test subscription" do
      before do
        create_subscription_for(
          product: membership_product,
          purchaser: buyer,
          email: email,
          is_test_subscription: true,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      it "does not treat it as a restartable subscription" do
        service = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:)
        purchase, error = service.send(:handle_existing_subscription)

        expect(purchase).to be_nil
        expect(error).to be_nil
      end
    end

    context "when force_new_subscription is true" do
      before do
        membership_params[:force_new_subscription] = true
      end

      context "when buyer has an active subscription" do
        before do
          create_subscription_for(product: membership_product, purchaser: buyer, email: email)
        end

        it "skips the subscription check" do
          service = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:)

          expect(service.send(:should_check_for_restartable_subscription?)).to be false
        end
      end

      context "when buyer has a restartable subscription" do
        before do
          create_subscription_for(
            product: membership_product,
            purchaser: buyer,
            email: email,
            cancelled_at: 1.day.ago,
            cancelled_by_buyer: true,
            deactivated_at: 1.day.ago
          )
        end

        it "skips the subscription check" do
          service = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer:)

          expect(service.send(:should_check_for_restartable_subscription?)).to be false
        end
      end

      context "when buyer is not logged in" do
        it "still checks for existing subscriptions" do
          service = Purchase::CreateService.new(product: membership_product, params: membership_params, buyer: nil)

          expect(service.send(:should_check_for_restartable_subscription?)).to be true
        end
      end
    end
  end

  # A $0-base product with a priced version can carry pay-what-you-want: the amount box floor
  # is the SELECTED version's total (`minimum_paid_price_cents` = base + that variant's
  # price_difference_cents), so a $0 name cannot buy the priced version.
  describe "pay what you want on a $0-base product with a priced version" do
    let(:pwyw_product) do
      product = create(:product, price_cents: 0)
      category = create(:variant_category, title: "versions", link: product)
      category.variants.create!(name: "Free Version", price_difference_cents: 0)
      category.variants.create!(name: "Full Version", price_difference_cents: 10_00)
      # What the editor saves when the seller flips the switch: nothing rewrites the column
      # on save any more, so the seller's word is what checkout sees.
      product.update_column(:customizable_price, true)
      product.reload
    end
    let(:free_version) { pwyw_product.alive_variants.find_by!(name: "Free Version") }
    let(:priced_version) { pwyw_product.alive_variants.find_by!(name: "Full Version") }

    def name_a_price(product, variant, named_price_cents)
      params = {
        purchase: {
          email: "buyer@gumroad.com",
          quantity: 1,
          perceived_price_cents: named_price_cents,
          price_range: format("%.2f", named_price_cents / 100.0),
          ip_address: "0.0.0.0",
          session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
          is_mobile: false,
        },
        variants: [variant.external_id],
      }
      Purchase::CreateService.new(product:, params:).perform
    end

    it "floors the named price at the selected version's total" do
      purchase = build(:purchase, link: pwyw_product, seller: pwyw_product.user)
      purchase.variant_attributes = [priced_version]
      expect(purchase.minimum_paid_price_cents).to eq 10_00

      purchase = build(:purchase, link: pwyw_product, seller: pwyw_product.user)
      purchase.variant_attributes = [free_version]
      expect(purchase.minimum_paid_price_cents).to eq 0
    end

    it "rejects a $0 name on the priced version" do
      purchase, error = name_a_price(pwyw_product, priced_version, 0)

      expect(error).to eq "Please enter an amount greater than or equal to the minimum."
      expect(purchase.error_code).to eq PurchaseErrorCode::PRICE_CENTS_TOO_LOW
      expect(purchase.purchase_state).to eq "failed"
    end

    it "rejects a name below the priced version's total" do
      purchase, _error = name_a_price(pwyw_product, priced_version, 5_00)

      expect(purchase.error_code).to eq PurchaseErrorCode::PRICE_CENTS_TOO_LOW
    end

    it "lets a name at the priced version's total through the floor" do
      purchase, _error = name_a_price(pwyw_product, priced_version, 10_00)

      expect(purchase.displayed_price_cents).to eq 10_00
      # Only the missing card stops it, which is the proof the floor admitted the amount.
      expect(purchase.error_code).to eq PurchaseErrorCode::CREDIT_CARD_NOT_PROVIDED
    end

    it "still takes a $0 name on the free version" do
      purchase, error = name_a_price(pwyw_product, free_version, 0)

      expect(error).to be_nil
      expect(purchase.purchase_state).to eq "successful"
      expect(purchase.price_cents).to eq 0
    end
  end

  describe "payment flow analytics recording" do
    let(:payment_flow_params) do
      # `payment_details_source` + a Stripe payment param make
      # PurchasePaymentFlow.attributes_for_checkout_params return attributes,
      # which triggers the analytics-recording branch in the service.
      # `is_part_of_combined_charge` mirrors how OrdersController#prepare invokes
      # this service (charging happens later, in Charge::CreateService).
      params.merge(
        payment_details_source: "payment_element",
        stripe_payment_method_id: "pm_123",
        is_part_of_combined_charge: true,
      )
    end

    it "records a payment flow for a successfully built purchase" do
      purchase, error = Purchase::CreateService.new(product:, params: payment_flow_params).perform

      expect(error).to be_nil
      expect(purchase.purchase_payment_flow).to be_present
    end

    context "when the purchase fails validation and is never saved" do
      before do
        # An invalid email fails the `must_have_valid_email` validation, so the
        # save inside `prepare_for_charge!` leaves the purchase unpersisted.
        payment_flow_params[:purchase][:email] = "not-an-email"
      end

      it "skips payment flow recording instead of reporting ActiveRecord::RecordNotSaved" do
        # Attempting to create the dependent row on an unsaved purchase raises
        # ActiveRecord::RecordNotSaved, which the rescue below reports to Sentry.
        # Nothing should be reported: a purchase that never saved has no
        # analytics row to record.
        expect(ErrorNotifier).not_to receive(:notify)

        purchase, error = Purchase::CreateService.new(product:, params: payment_flow_params).perform

        expect(purchase).not_to be_persisted
        expect(purchase.purchase_payment_flow).to be_nil
        expect(error).to be_present
      end
    end
  end

  describe ".restart_not_requested_message" do
    let(:membership_product) { create(:membership_product, user:) }

    def anchors_in(message) = Nokogiri::HTML.fragment(message).css("a")

    it "leads with the money result and links this product's canonical page" do
      message = described_class.restart_not_requested_message(membership_product)

      expect(Nokogiri::HTML.fragment(message).text).to eq("You weren't charged for this membership. To rejoin, visit its product page.")
      expect(anchors_in(message).map { [_1.text, _1["href"], _1["target"], _1["rel"]] })
        .to eq([["product page", membership_product.long_url, "_blank", "noopener noreferrer"]])
    end

    it "escapes the URL so it cannot add markup" do
      hostile_url = %(https://seller.example.com/l/x?q="><script>alert(1)</script>&a=b)
      allow(membership_product).to receive(:long_url).and_return(hostile_url)

      message = described_class.restart_not_requested_message(membership_product)

      expect(message).not_to include("<script")
      expect(message).not_to include('"><')
      expect(anchors_in(message).sole["href"]).to eq(hostile_url)
      expect(Nokogiri::HTML.fragment(message).css("script")).to be_empty
    end
  end
end
