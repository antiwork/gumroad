# frozen_string_literal: true

require "spec_helper"

# The buyer sees a price on the product page, then the same price in the checkout, although
# Stripe's live rate moved after the hourly rate was stored.
describe "Checkout price in the buyer's currency matches the product page", type: :system, js: true do
  let(:france) do
    GeoIp::Result.new(
      country_name: "France", country_code: "FR", region_name: "IDF",
      city_name: "Paris", postal_code: "75001", latitude: nil, longitude: nil
    )
  end

  before do
    allow(GeoIp).to receive(:lookup).and_return(france)
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)&.tap do |account|
      account.update!(charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
    end || create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
    @seller = create(:user_with_compliance_info, disable_buyer_local_currency: false)
    [:buyer_local_currency, :buyer_currency_charging, Checkout::PagePrice::FEATURE_NAME].each { Feature.activate_user(_1, @seller) }
    @product = create(:product, user: @seller, name: "Brush pack", price_cents: 29_99)

    # The page's hourly Stripe rate, and the slightly different one the checkout gets later.
    allow(Checkout::PagePrice).to receive(:stored_rate).and_return(BigDecimal("1.16"))
    allow(StripeFxQuote).to receive(:create) do
      StripeFxQuote::Quote.new(id: "fxq_page_price_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("1.165"))
    end
  end

  after do
    [:buyer_local_currency, :buyer_currency_charging, Checkout::PagePrice::FEATURE_NAME].each { Feature.deactivate_user(_1, @seller) }
  end

  it "keeps the price of each product and adds up those prices" do
    second_product = create(:product, user: @seller, name: "Texture pack", price_cents: 9_99)

    # US$29.99 converts to €25.85 and US$9.99 to €8.61. Both keep the seller's .99.
    visit "/l/#{@product.unique_permalink}"
    expect(page).to have_selector("[itemprop='price']", text: "€25.99")
    add_to_cart(@product)
    within_cart_item("Brush pack") { expect(page).to have_text("€25.99") }
    expect(page).to have_text("Total €25.99", normalize_ws: true)

    visit "/l/#{second_product.unique_permalink}"
    expect(page).to have_selector("[itemprop='price']", text: "€8.99")
    add_to_cart(second_product)
    within_cart_item("Brush pack") { expect(page).to have_text("€25.99") }
    within_cart_item("Texture pack") { expect(page).to have_text("€8.99") }
    expect(page).to have_text("Total €34.98", normalize_ws: true)
  end

  it "keeps a discounted price" do
    offer_code = create(:percentage_offer_code, user: @seller, products: [@product], amount_percentage: 20)

    # 20% off €25.99. US$23.99 converts to €20.68.
    visit "/l/#{@product.unique_permalink}/#{offer_code.code}"
    expect(page).to have_selector("[itemprop='price']", text: "€25.99 €20.79", normalize_ws: true)
    add_to_cart(@product, offer_code:)
    expect(page).to have_text("Total €20.79", normalize_ws: true)
  end

  it "charges a product listed in won at its listed price, and still offers US dollars" do
    allow(GeoIp).to receive(:lookup).and_return(
      GeoIp::Result.new(
        country_name: "Korea, Republic of", country_code: "KR", region_name: "11",
        city_name: "Seoul", postal_code: "04524", latitude: nil, longitude: nil
      )
    )
    Feature.activate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @seller)
    saved_rate = @product.currency_namespace.get("KRW")
    @product.currency_namespace.set("KRW", "1435.2")
    allow(Checkout::PagePrice).to receive(:stored_rate).and_return(BigDecimal("0.0006891"))
    allow(StripeFxQuote).to receive(:create) do
      StripeFxQuote::Quote.new(id: "fxq_won_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.0006863"))
    end
    won_product = create(:product, user: @seller, name: "Won pack", price_currency_type: Currency::KRW, price_cents: 18_000_00)

    visit "/l/#{won_product.unique_permalink}"
    expect(page).to have_selector("[itemprop='price']", text: "₩18,000")
    add_to_cart(won_product)
    within_cart_item("Won pack") { expect(page).to have_text("₩18,000") }
    expect(page).to have_text("Total ₩18,000", normalize_ws: true)

    select "$ (US Dollars)", from: "Currency"
    expect(page).to have_text("Total US$12.54", normalize_ws: true)
  ensure
    @product.currency_namespace.set("KRW", saved_rate)
    Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME, @seller)
  end
end
