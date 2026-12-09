# frozen_string_literal: true

require "spec_helper"

# gumroad-private#5481: a seller with a Gumroad-managed Custom account (destination charges) is
# charged native EUR on the platform account, so their earnings stay in USD and Gumroad's EUR
# balance carries the FX spread. Behind EUR_NATIVE_USD_TRANSFER_FEATURE_NAME, default off.
describe "native EUR charging for destination-charge sellers" do
  def platform_account
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)&.tap do |account|
      account.update!(charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
    end || create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
  end

  def line_items(products = [product])
    products.map.with_index do |item, line_index|
      Checkout::BuyerCurrencyQuote::LineItem.new(
        permalink: item.unique_permalink,
        uid: "unique-id-#{line_index}",
        line_index:,
        product: item,
        price_cents: item.price_cents,
        tip_cents: 0,
        seller_tax_cents: 0,
        gumroad_tax_cents: 0,
        shipping_cents: 0
      )
    end
  end

  def mint_quote(products = [product])
    Checkout::BuyerCurrencyQuote.create(
      line_items: line_items(products),
      canonical_total_cents: products.sum(&:price_cents),
      ip: "203.0.113.1",
      currency: Currency::EUR
    )
  end

  def signed_payload(token)
    Rails.application.message_verifier(:buyer_currency_quote).verify(token)
  end

  let(:seller) { create(:user, disable_buyer_local_currency: false, disable_buyer_currency_rounding: true) }
  let(:product) { create(:product, user: seller, price_cents: 10_00, price_currency_type: Currency::USD) }
  let!(:gumroad_account) { platform_account }
  let!(:custom_account) { create(:merchant_account, user: seller, currency: Currency::USD) }
  let(:fx_rate) { BigDecimal("1.1") }
  let(:flags) do
    [
      :buyer_local_currency,
      Checkout::BuyerCurrencyEligibility::FEATURE_NAME,
      Checkout::BuyerCurrencyEligibility::EUR_NATIVE_CHARGING_FEATURE_NAME,
    ]
  end

  before do
    flags.each { Feature.activate_user(_1, seller) }
    allow(Stripe).to receive(:api_key).and_return("sk_test_eur_native_usd_transfer")
    allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_local_currency_rate).and_return(fx_rate)
    allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::EUR)
    allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::EUR)
  end

  after do
    (flags + [Checkout::BuyerCurrencyEligibility::EUR_NATIVE_USD_TRANSFER_FEATURE_NAME]).each { Feature.deactivate_user(_1, seller) }
  end

  it "keeps the seller on their own account when the flag is off" do
    expect(seller.merchant_account(StripeChargeProcessor.charge_processor_id)).to eq(custom_account)
    expect(
      Checkout::BuyerCurrencyEligibility.eur_native_charging_merchant_account(
        seller:, merchant_account: custom_account, buyer_currency: Currency::EUR, products: [product]
      )
    ).to eq(custom_account)

    quote = mint_quote
    if quote.present?
      expect(signed_payload(quote.token).to_json).not_to include("\"merchant_account_id\":#{gumroad_account.id}")
    end
  end

  context "with the flag on" do
    before { Feature.activate_user(Checkout::BuyerCurrencyEligibility::EUR_NATIVE_USD_TRANSFER_FEATURE_NAME, seller) }

    it "quotes native EUR on the platform account with no Stripe FX quote" do
      expect(StripeFxQuote).not_to receive(:create)

      quote = mint_quote

      expect(quote).to have_attributes(currency: Currency::EUR, canonical_total_cents: 10_00, presentment_total_cents: 909)
      expect(Checkout::BuyerCurrencyQuote.signed_merchant_account_id(quote.token, seller:)).to eq(gumroad_account.id)
      expect(signed_payload(quote.token)["stripe_fx_quote_id"]).to be_nil
    end

    it "shows EUR on the product page, and not with the flag off" do
      helper = Object.new.extend(CurrencyHelper)
      helper.define_singleton_method(:buyer_local_currency_rate) { |**| BigDecimal("0.9") }
      settleable = -> { helper.buyer_currency_settleable?(seller:, buyer_currency: Currency::EUR, product:, product_currency: Currency::USD) }
      custom_account.record_settlement_currency_mismatch!(Currency::EUR)

      expect(settleable.call).to eq(true)

      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::EUR_NATIVE_USD_TRANSFER_FEATURE_NAME, seller)
      Current.buyer_currency_merchant_accounts = nil
      expect(settleable.call).to eq(false)
    end

    it "does not reroute a Stripe Connect seller" do
      connect_account = create(:merchant_account_stripe_connect, user: seller, currency: Currency::USD)

      expect(Checkout::BuyerCurrencyEligibility.destination_charge_merchant_account?(connect_account)).to eq(false)
      expect(
        Checkout::BuyerCurrencyEligibility.eur_native_charging_merchant_account(
          seller:, merchant_account: connect_account, buyer_currency: Currency::EUR, products: [product]
        )
      ).to eq(connect_account)
    end

    it "does not reroute a cart with a line the native lane does not take" do
      membership = create(:membership_product, user: seller)

      expect(
        Checkout::BuyerCurrencyEligibility.eur_native_charging_merchant_account(
          seller:, merchant_account: custom_account, buyer_currency: Currency::EUR, products: [product, membership]
        )
      ).to eq(custom_account)
    end

    it "follows only a token minted on the platform account, and only for native-lane purchases" do
      token = mint_quote.token
      purchase = create(:purchase, link: product, seller:, purchase_state: "in_progress")

      follow = ->(**overrides) do
        Checkout::BuyerCurrencyEligibility.eur_native_usd_transfer_merchant_account(
          seller:, merchant_account: custom_account, quote_token: token, purchases: [purchase], **overrides
        )
      end

      expect(follow.call).to eq(gumroad_account)
      expect(follow.call(quote_token: nil)).to be_nil
      expect(follow.call(quote_token: "tampered")).to be_nil
      expect(follow.call(merchant_account: gumroad_account)).to be_nil

      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::EUR_NATIVE_USD_TRANSFER_FEATURE_NAME, seller)
      expect(follow.call).to be_nil
    end

    it "prepares the purchase on the platform account only for Stripe" do
      purchase = create(:purchase, link: product, seller:, purchase_state: "in_progress")
      purchase.eur_native_usd_transfer_merchant_account = gumroad_account

      purchase.send(:prepare_merchant_account, StripeChargeProcessor.charge_processor_id)
      expect(purchase.merchant_account).to eq(gumroad_account)
      expect(purchase.charged_using_gumroad_merchant_account?).to eq(true)

      paypal_account = create(:merchant_account_paypal, user: seller)
      purchase.send(:prepare_merchant_account, PaypalChargeProcessor.charge_processor_id)
      expect(purchase.merchant_account).to eq(paypal_account)
    end

    it "creates the EUR charge on the platform account with no transfer to the seller" do
      seller.update!(check_merchant_account_is_linked: true)
      quote = mint_quote
      chargeable = instance_double(
        Chargeable,
        can_be_saved?: false,
        card_type: CardType::VISA,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_ids: [StripeChargeProcessor.charge_processor_id],
        country: Compliance::Countries::DEU.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        fingerprint: "card_fp",
        get_chargeable_for: instance_double(StripeChargeablePaymentMethod),
        prepare!: true,
        requires_mandate?: false,
        visual: "**** **** **** 4242",
        zip_code: "10115"
      )
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable)
      params = {
        line_items: [{ uid: "unique-id-0", permalink: product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 }],
        email: "buyer@gumroad.com",
        purchase: { full_name: "Erika Mustermann", country: "DE", zip_code: "10115" },
        browser_guid: SecureRandom.uuid,
        ip_address: "203.0.113.1",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
        buyer_currency_quote: quote.token
      }
      order, = Order::CreateService.new(params:).perform
      captured = nil
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, *_args, **options|
        captured = { merchant_account: merchant_account_arg, options: }
        raise ChargeProcessorInvalidRequestError, "stop after capture"
      end

      Order::ChargeService.new(order:, params:).perform

      purchase = order.purchases.sole
      expect(captured).to be_present
      expect(captured[:merchant_account]).to eq(gumroad_account)
      expect(captured[:options]).to include(processor_currency: Currency::EUR, processor_amount_cents: 909, stripe_fx_quote_id: nil)
      expect(purchase.merchant_account).to eq(gumroad_account)
      expect(purchase.total_transaction_cents).to eq(10_00)
    end

    it "prepares the client-confirmed EUR intent on the platform account" do
      seller.update!(check_merchant_account_is_linked: true)
      quote = mint_quote
      params = {
        line_items: [{ uid: "unique-id-0", permalink: product.unique_permalink, perceived_price_cents: 10_00, quantity: 1 }],
        email: "buyer@gumroad.com",
        purchase: { full_name: "Erika Mustermann", country: "DE", zip_code: "10115" },
        browser_guid: SecureRandom.uuid,
        ip_address: "203.0.113.1",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
        buyer_currency_quote: quote.token,
        payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
        payment_element_mount_currency: Currency::EUR,
        payment_method_list_token: Checkout::PaymentMethodListToken.issue(
          payment_method_types: %w[card link],
          sellers: [seller],
          quoted_payment_method_types: %w[card link],
        ),
      }
      order, = Order::CreateService.new(params:).perform
      preview = Stripe::StripeObject.construct_from(type: "card", card: { country: "DE" })
      allow(Stripe::ConfirmationToken).to receive(:retrieve)
        .and_return(Stripe::StripeObject.construct_from(payment_method_preview: preview))
      create_args = nil
      allow(StripeDeferredPaymentIntent).to receive(:create) do |**kwargs|
        create_args = kwargs
        instance_double(StripeChargeIntent, id: "pi_eur_native_usd_transfer", client_secret: "pi_secret")
      end

      responses = Order::PreparePaymentIntentService.new(order:, params:, confirmation_token: "ctoken_eur").perform

      expect(responses["unique-id-0"][:success]).to eq(true), responses.inspect
      expect(create_args).to include(currency: Currency::EUR, amount_cents: 909, stripe_fx_quote_id: nil)
      expect(create_args.values).to include(gumroad_account)
      expect(order.purchases.sole.reload.merchant_account).to eq(gumroad_account)
      expect(order.charges.sole.merchant_account).to eq(gumroad_account)
    end
  end
end
