# frozen_string_literal: true

require "spec_helper"

# What the product page shows, what the checkout quotes and what the card is charged are one
# price. Every example goes through the real display helper, the signed quote and
# Charge::PresentmentOrchestrator. Only Stripe's rate is made up.
describe "the product page price and the charged amount" do
  include CurrencyHelper

  # US dollars for one unit at the last hourly refresh, and the hourly market rate of the same
  # currency (units for one US dollar).
  let(:stripe_rates) { { "eur" => "1.1874", "gbp" => "1.3721", "aud" => "0.6612", "jpy" => "0.006571", "twd" => "0.031173", "krw" => "0.0006891" } }
  let(:market_rates) { { "eur" => "0.8327", "gbp" => "0.7209", "aud" => "1.4955", "jpy" => "150.47", "twd" => "31.73", "krw" => "1435.2" } }
  # Stripe's live rate when the buyer checks out, against the hourly one.
  let(:live_rate_move) { BigDecimal("0.996") }

  let(:seller) { create(:user, disable_buyer_local_currency: false) }
  let(:order) { create(:order) }
  let(:flags) do
    [
      Checkout::PagePrice::FEATURE_NAME,
      :buyer_local_currency,
      Checkout::BuyerCurrencyEligibility::FEATURE_NAME,
      Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME,
    ]
  end
  let!(:platform_account) do
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)&.tap do |account|
      account.update!(charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
    end || create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
  end

  before do
    Current.reset
    @saved_rates = market_rates.keys.index_with { currency_namespace.get(_1.upcase) }
    market_rates.each { |currency, rate| currency_namespace.set(currency.upcase, rate) }
    stripe_rates.each { |currency, rate| Checkout::PagePrice.store_rate(currency, BigDecimal(rate)) }
    allow(Feature).to receive(:active?).and_call_original
    enable_for(seller)
    allow(Stripe).to receive(:api_key).and_return("sk_test_page_price")
    allow(StripeFxQuote).to receive(:create) do |from_currency:, **|
      StripeFxQuote::Quote.new(id: "fxq_#{from_currency}", expires_at: 30.minutes.from_now, fx_rate: BigDecimal(stripe_rates.fetch(from_currency)) * live_rate_move)
    end
  end

  after do
    @saved_rates.each { |currency, rate| rate ? currency_namespace.set(currency.upcase, rate) : currency_namespace.del(currency.upcase) }
    stripe_rates.each_key { currency_namespace.del("CHECKOUT_PAGE_#{_1.upcase}") }
  end

  def enable_for(user)
    flags.each { |flag| allow(Feature).to receive(:active?).with(flag, user).and_return(true) }
  end

  def product_at(price_cents, currency: Currency::USD, user: seller)
    create(:product, user:, price_cents:, price_currency_type: currency)
  end

  # A `price_cents` below the product's own price is a discount.
  def page_props(product, currency, price_cents: product.price_cents)
    buyer_currency_display_props(product:, price_cents:, undiscounted_price_cents: product.price_cents, ip: "203.0.113.1", preferred_currency: currency)
  end

  # In the units the page formats.
  def page_price_cents(...)
    props = page_props(...)
    expect(props[:display_mode]).to eq("buyer_local")
    props[:buyer_local_price_cents]
  end

  def usd_cents_for(product, listed_cents)
    get_usd_cents(product.price_currency_type, listed_cents)
  end

  # One cart line, as CustomerSurchargeController builds it from what the browser sends. A price
  # below the product's own price is a discount.
  def cart_line(product, unit_price_cents: product.price_cents, quantity: 1, listed_line_price_cents: unit_price_cents * quantity, send_listed_price: true, **attributes)
    undiscounted_line_price_cents = product.price_cents * quantity
    discounted = undiscounted_line_price_cents > listed_line_price_cents
    Checkout::BuyerCurrencyQuote::LineItem.new(
      permalink: product.unique_permalink, product:, quantity:,
      price_cents: usd_cents_for(product, listed_line_price_cents),
      listed_line_price_cents: (listed_line_price_cents if send_listed_price),
      undiscounted_line_price_cents: (undiscounted_line_price_cents if send_listed_price && discounted),
      tip_cents: 0, seller_tax_cents: 0, gumroad_tax_cents: 0, shipping_cents: 0,
      **attributes
    )
  end

  def quote_for(lines, currency)
    Checkout::BuyerCurrencyQuote.create(line_items: lines, canonical_total_cents: lines.sum(&:canonical_total_cents), ip: "203.0.113.1", currency:)
  end

  def purchase_for(line, merchant_account)
    create(:purchase, link: line.product, seller: line.product.user, merchant_account:, quantity: line.quantity).tap do |purchase|
      purchase.update_columns(
        price_cents: line.price_cents + line.tip_cents,
        displayed_price_cents: (line.listed_line_price_cents || line.product.price_cents * line.quantity) + line.tip_cents,
        total_transaction_cents: line.canonical_total_cents,
        fee_cents: (line.price_cents + line.tip_cents) / 5,
        gumroad_tax_cents: line.gumroad_tax_cents,
        tax_cents: line.seller_tax_cents,
        shipping_cents: line.shipping_cents
      )
      create(:tip, purchase:, value_cents: line.tip_cents, value_usd_cents: line.tip_cents) if line.tip_cents.positive?
      purchase.reload
    end
  end

  # Charges every seller of the quoted cart and returns the total and one presentment per line.
  def charge(quote, lines, currency)
    lines.group_by { _1.product.user }.map do |user, seller_lines|
      merchant_account = buyer_currency_merchant_account(user)
      total_cents = seller_lines.sum(&:canonical_total_cents)
      purchases = seller_lines.map { purchase_for(_1, merchant_account) }
      locked_quote = Checkout::BuyerCurrencyQuote.verify!(
        token: quote.token, seller: user, merchant_account:, currency:, canonical_total_cents: total_cents,
        canonical_line_items: purchases.map { { permalink: _1.link.unique_permalink, total_cents: _1.total_transaction_cents, purchase: _1 } }
      )
      result = Charge::PresentmentOrchestrator.new(
        charge: create(:charge, order:, seller: user, merchant_account:, amount_cents: total_cents, gumroad_amount_cents: total_cents / 5),
        merchant_account:, purchases:, amount_cents: total_cents, gumroad_amount_cents: total_cents / 5,
        eligibility_decision: Checkout::BuyerCurrencyEligibility::Decision.new(eligible: true, currency:, fallback_reason: nil),
        locked_quote:
      ).perform
      { total_cents: result.processor_amount_cents, lines: purchases.map { _1.reload.purchase_presentment } }
    end
  end

  # The charge amount, checked against the quote and in the units the page formats.
  def charged_cents(lines, currency)
    quote = quote_for(lines, currency)
    charges = charge(quote, lines, currency)
    total_cents = charges.sum { _1[:total_cents] }
    expect(total_cents).to eq(quote.presentment_total_cents)
    expect(quote.line_allocations.sum(&:presentment_total_cents)).to eq(total_cents)
    StripeChargeProcessor.money_subunits_from_charge_amount(total_cents, currency)
  end

  %w[eur gbp aud jpy twd krw].each do |currency|
    it "is the same amount in #{currency.upcase} for prices with different endings" do
      [1_00, 3_33, 4_99, 9_99, 10_00, 12_50, 27_00, 49_95, 199_00].each do |price_cents|
        product = product_at(price_cents)

        expect(charged_cents([cart_line(product)], currency)).to eq(page_price_cents(product, currency)), "USD #{price_cents}"
      end
    end

    it "is the same lower amount in #{currency.upcase} after an offer code" do
      { 5_00 => 4_50, 4_99 => 4_49, 27_00 => 22_95, 199_00 => 159_20 }.each do |full_price_cents, price_cents|
        product = product_at(full_price_cents)
        discounted_page_price_cents = page_price_cents(product, currency, price_cents:)

        expect(charged_cents([cart_line(product, unit_price_cents: price_cents)], currency)).to eq(discounted_page_price_cents), "USD #{price_cents}"
        # Never a smaller discount than the offer code says.
        expect(discounted_page_price_cents).to be_between(1, page_price_cents(product, currency) * price_cents / full_price_cents), "USD #{price_cents}"
      end
    end

    it "is the page price times the quantity in #{currency.upcase}" do
      product = product_at(9_99)

      [9_99, 8_99].each do |price_cents|
        expect(charged_cents([cart_line(product, unit_price_cents: price_cents, quantity: 3)], currency)).to eq(3 * page_price_cents(product, currency, price_cents:))
      end
    end

    it "is the sum of the page prices of two sellers in #{currency.upcase}" do
      other_seller = create(:user, disable_buyer_local_currency: false)
      enable_for(other_seller)
      products = [product_at(9_99), product_at(27_00, user: other_seller), product_at(4_50)]

      expect(charged_cents(products.map { cart_line(_1) }, currency)).to eq(products.sum { page_price_cents(_1, currency) })
    end
  end

  it "adds a tip to the page price and leaves the price alone" do
    product = product_at(9_99)
    lines = [cart_line(product, tip_cents: 2_00)]
    charged = charge(quote_for(lines, "eur"), lines, "eur").sole

    expect(charged[:lines].sole).to have_attributes(
      presentment_price_cents: page_price_cents(product, "eur"),
      presentment_tip_cents: StripeChargeProcessor.presentment_cents_for(2_00, BigDecimal(stripe_rates["eur"]), "eur")
    )
    expect(charged[:lines].sole.presentment_total_cents).to eq(charged[:total_cents])
  end

  it "charges the exact tip the buyer typed" do
    product = product_at(9_99)
    typed_cents = 3_00
    tip_cents = (typed_cents * BigDecimal(stripe_rates["eur"])).round
    lines = [cart_line(product, tip_cents:, presentment_tip_cents: typed_cents)]

    expect(charged_cents(lines, "eur")).to eq(page_price_cents(product, "eur") + typed_cents)
  end

  it "adds tax to the page price and leaves the price alone" do
    product = product_at(9_99)
    lines = [cart_line(product, gumroad_tax_cents: 2_00)]
    presentment = charge(quote_for(lines, "eur"), lines, "eur").sole[:lines].sole

    expect(presentment.presentment_price_cents).to eq(page_price_cents(product, "eur"))
    expect(presentment.presentment_gumroad_tax_cents).to eq(StripeChargeProcessor.presentment_cents_for(2_00, BigDecimal(stripe_rates["eur"]), "eur"))
  end

  it "keeps the page price when Australian GST is one-eleventh of the total" do
    product = product_at(9_99)
    allocation = quote_for([cart_line(product, gumroad_tax_cents: 1_00, australian_gst: true)], "aud").line_allocations.sole

    expect(allocation.presentment_price_cents).to eq(page_price_cents(product, "aud"))
    expect(allocation.presentment_gumroad_tax_cents).to eq((BigDecimal(allocation.presentment_total_cents) / 11).round)
  end

  it "is the same amount for a product listed in another currency" do
    { "gbp" => 12_34, "jpy" => 1980 }.each do |listed_currency, price_cents|
      product = product_at(price_cents, currency: listed_currency)

      expect(charged_cents([cart_line(product)], "eur")).to eq(page_price_cents(product, "eur"))
    end
  end

  it "takes a discount on the whole line from the page price too" do
    product = product_at(9_99)
    # $1 off once, for three.
    line = cart_line(product, quantity: 3, listed_line_price_cents: 28_97)

    expect(charged_cents([line], "eur")).to eq(3 * page_price_cents(product, "eur") * 28_97 / 29_97)
  end

  it "is the same amount for a product and an offer code when the seller turned price endings off" do
    seller.update!(disable_buyer_currency_rounding: true)
    product = product_at(27_00)

    [27_00, 22_95].each do |price_cents|
      expect(charged_cents([cart_line(product, unit_price_cents: price_cents)], "eur")).to eq(page_price_cents(product, "eur", price_cents:))
    end
  end

  it "is the same amount for a EUR sale that Stripe does not convert" do
    flag = Checkout::BuyerCurrencyEligibility::EUR_NATIVE_CHARGING_FEATURE_NAME
    allow(Feature).to receive(:active?).with(flag, seller).and_return(true)
    expect(StripeFxQuote).not_to receive(:create)
    product = product_at(12_50)

    expect(charged_cents([cart_line(product)], "eur")).to eq(page_price_cents(product, "eur"))
  end

  it "is the same amount when the browser sent no listed price" do
    product = product_at(9_99)

    expect(charged_cents([cart_line(product, send_listed_price: false)], "eur")).to eq(page_price_cents(product, "eur"))
  end

  it "keeps the page rate when only the full price changes at the next refresh" do
    product = product_at(9_99, currency: "gbp")
    currency_namespace.set("GBP", "0.752")
    line = cart_line(product, unit_price_cents: 1_00, page_rate_token: Checkout::PagePrice.sign_exchange_rate("gbp", 0.752))
    expect(line.price_cents).to eq(133)
    currency_namespace.set("GBP", "0.751")
    Current.reset
    expect(quote_for([line], "eur").line_allocations.first.page_price.exchange_rate).to eq(0.752)

    line.page_rate_token = Checkout::PagePrice.sign_exchange_rate("aud", 0.752)
    expect(quote_for([line], "eur").line_allocations.first.page_price.exchange_rate).to eq(0.751)
  end

  it "charges ten whole-unit prices when the seller disables endings" do
    seller.update!(disable_buyer_currency_rounding: true)
    stripe_rates["twd"] = (1.to_d / 32.4).to_s("F")
    Checkout::PagePrice.store_rate("twd", BigDecimal(stripe_rates["twd"]))
    Current.reset
    product = product_at(1_00)
    expect(charged_cents([cart_line(product, quantity: 10)], "twd")).to eq(10 * page_price_cents(product, "twd"))
  end

  it "is still the same amount when the hourly rate changes after the page was loaded" do
    product = product_at(12_99, currency: "gbp")
    lines = [cart_line(product), cart_line(product, unit_price_cents: 11_69)]
    page_cents = [12_99, 11_69].map { |price_cents| page_price_cents(product, "eur", price_cents:) }
    currency_namespace.set("GBP", "0.7412")

    lines.zip(page_cents).each do |line, line_page_cents|
      Current.reset
      price = quote_for([line], "eur").line_allocations.first.page_price
      expect(price.as_json[:exchange_rate]).to eq(line.listed_line_price_cents.fdiv(line.price_cents))
      expect(price.amount_cents(product.price_cents)).to eq(page_cents.first)
      expect(charged_cents([line], "eur")).to eq(line_page_cents)
    end
  end

  it "takes the amount from the US dollar price when the listed price does not give it" do
    line = cart_line(product_at(9_99))
    line.listed_line_price_cents = 1_00

    expect(charged_cents([line], "eur")).to eq(page_price_cents(line.product, "eur"))
  end

  it "rejects a different listed amount with the same dollar total" do
    line = cart_line(product_at(12_99, currency: "gbp"))
    line.listed_line_price_cents = 13_00
    quote = quote_for([line], "eur")
    line.listed_line_price_cents = 12_99

    expect { charge(quote, [line], "eur") }.to raise_error(Checkout::BuyerCurrencyQuote::InvalidToken, "listed price mismatch")
  end

  it "accepts a discount on the price the buyer chose above the minimum" do
    product = product_at(5_00)
    product.update!(customizable_price: true)
    line = cart_line(product, unit_price_cents: 9_00)
    line.undiscounted_line_price_cents = 10_00

    expect(charged_cents([line], "eur")).to eq(page_price_cents(product, "eur", price_cents: 9_00))
  end

  it "rejects a quote with a made-up price before discount" do
    [1, 3].each do |quantity|
      line = cart_line(product_at(9_99), quantity:)
      line.undiscounted_line_price_cents = 19_99 * quantity
      expect { charged_cents([line], "eur") }.to raise_error(Checkout::BuyerCurrencyQuote::InvalidToken, "price before discount mismatch")
    end
  end

  it "rejects a different quantity for the same line total" do
    line = cart_line(product_at(9_99), quantity: 2)
    quote = quote_for([line], "eur")
    line.quantity = 1
    expect { charge(quote, [line], "eur") }.to raise_error(Checkout::BuyerCurrencyQuote::InvalidToken, "quantity mismatch")
  end

  # Units of a made-up quantity cost less than a cent each, or lose a part of one to rounding.
  # The expensive product beside them pays a fee that could cover the whole difference.
  context "with a quantity that is made up" do
    def expect_line_price_near_exact(lowest_share)
      [["usd", 9_99, 20_00, 2000], ["usd", 10_00, 10_00, 250], ["krw", 15_000_00, 15_000_00, 3000]].each do |listed_currency, price_cents, listed_line_price_cents, quantity|
        line = cart_line(product_at(price_cents, currency: listed_currency))
        line.quantity = quantity
        line.listed_line_price_cents = listed_line_price_cents
        lines = [line, cart_line(product_at(200_00))]

        %w[eur twd].each do |currency|
          exact_cents = StripeChargeProcessor.presentment_cents_for(line.price_cents, BigDecimal(stripe_rates[currency]), currency)
          line_price_cents = quote_for(lines, currency).line_allocations.first.presentment_price_cents

          expect(line_price_cents).to be_between(exact_cents * lowest_share, exact_cents * 1.1), "#{quantity} x #{listed_currency} in #{currency}: #{line_price_cents}"
          expect(line_price_cents).to eq(StripeChargeProcessor.align_charge_amount_cents(line_price_cents, currency))
        end
      end
    end

    it "lowers a price by little more than a price ending" do
      expect_line_price_near_exact(0.92)
    end

    it "lowers a price by one percent at most when the seller turned price endings off" do
      seller.update!(disable_buyer_currency_rounding: true)

      expect_line_price_near_exact(0.99)
    end
  end

  context "with a product in the buyer's own currency beside a converted one" do
    let(:product) { product_at(10_00, currency: "eur") }
    let(:lines) { [cart_line(product), cart_line(product_at(9_99))] }

    def charged_line_prices
      Current.reset
      charge(quote_for(lines, "eur"), lines, "eur").sole[:lines].map(&:presentment_price_cents)
    end

    it "charges the listed price" do
      expect(charged_line_prices).to eq([10_00, page_price_cents(lines.last.product, "eur")])
    end

    it "converts the US dollar price when the hourly rate changed after the page was loaded" do
      usd_cents = lines.first.price_cents
      currency_namespace.set("EUR", "0.8412")

      expect(charged_line_prices.first).to eq(StripeChargeProcessor.presentment_cents_for(usd_cents, BigDecimal(stripe_rates["eur"]), "eur"))
    end
  end

  # The direct-listed lane cannot charge these: the won is stored in 1/100 won and the Taiwan
  # dollar is charged in whole dollars.
  context "with only products in the buyer's own currency" do
    let(:flags) { super() + [Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME] }

    it "charges the listed price in whole won" do
      [1_110_00, 9_900_00, 18_000_00, 1_234_567_00].each do |price_cents|
        lines = [cart_line(product_at(price_cents, currency: "krw"))]

        expect(quote_for(lines, "krw").presentment_total_cents).to eq(price_cents / 100)
        expect(charged_cents(lines, "krw")).to eq(price_cents)
      end
    end

    it "charges exact Taiwan dollar prices, including whole discounted prices" do
      expect(charged_cents([cart_line(product_at(450_00, currency: "twd"))], "twd")).to eq(450_00)
      product = product_at(175_50, currency: "twd")
      expect(charged_cents([cart_line(product, unit_price_cents: 150_00, quantity: 3)], "twd")).to eq(450_00)
    end

    it "withholds the quote when rounding each item would change the listed price" do
      product = product_at(150_50, currency: "twd")
      [1, 2, 3].each do |quantity|
        expect(quote_for([cart_line(product, quantity:)], "twd")).to be_nil
      end
      expect(quote_for([cart_line(product, unit_price_cents: 140_49)], "twd")).to be_nil
      expect(quote_for([cart_line(product_at(18_000_50, currency: "krw"))], "krw")).to be_nil
    end

    it "withholds the whole quote when a converted item shares the cart with a fractional listing" do
      lines = [cart_line(product_at(150_50, currency: "twd")), cart_line(product_at(9_99))]
      expect(quote_for(lines, "twd")).to be_nil
    end

    it "does not convert an exact Taiwan dollar listing at the live rate when the page rate is missing" do
      lines = [cart_line(product_at(150_00, currency: "twd")), cart_line(product_at(9_99))]
      allow(Checkout::PagePrice).to receive(:stored_rate).with("twd").and_return(nil)

      expect(quote_for(lines, "twd")).to be_nil
    end

    it "keeps the listed won price in a mixed cart only when the exchange rate can be confirmed" do
      product = product_at(18_000_00, currency: "krw")
      lines = [cart_line(product), cart_line(product_at(9_99))]
      token = Checkout::PagePrice.sign_exchange_rate("krw", market_rates["krw"].to_f)
      currency_namespace.set("KRW", "1452.6")
      Current.reset

      expect(quote_for(lines, "krw")).to be_nil
      lines.first.page_rate_token = token
      expect(charge(quote_for(lines, "krw"), lines, "krw").sole[:lines].first.presentment_price_cents).to eq(18_000)
    end

    it "charges the listed price for several units, several products and a discount" do
      product = product_at(18_000_00, currency: "krw")
      lines = [
        cart_line(product, quantity: 3),
        cart_line(product_at(9_900_00, currency: "krw")),
        cart_line(product_at(20_000_00, currency: "krw"), unit_price_cents: 15_000_00),
      ]

      expect(charged_cents(lines, "krw")).to eq((54_000 + 9_900 + 15_000) * 100)
    end

    it "charges the listed price of two sellers" do
      other_seller = create(:user, disable_buyer_local_currency: false)
      enable_for(other_seller)
      lines = [cart_line(product_at(18_000_00, currency: "krw")), cart_line(product_at(9_900_00, currency: "krw", user: other_seller))]

      expect(charged_cents(lines, "krw")).to eq(27_900_00)
    end

    it "adds the typed tip and the tax to the listed price" do
      lines = [cart_line(product_at(18_000_00, currency: "krw"), tip_cents: 1_38, presentment_tip_cents: 2_000, gumroad_tax_cents: 1_25)]
      allocation = quote_for(lines, "krw").line_allocations.sole

      expect(allocation.presentment_price_cents).to eq(18_000)
      expect(allocation.presentment_tip_cents).to eq(2_000)
      expect(allocation.presentment_gumroad_tax_cents).to eq(StripeChargeProcessor.presentment_cents_for(1_25, BigDecimal(stripe_rates["krw"]), "krw"))
      expect(charged_cents(lines, "krw")).to eq(allocation.presentment_total_cents * 100)
    end

    it "takes the whole difference from Gumroad's share" do
      lines = [cart_line(product_at(18_000_00, currency: "krw"))]
      charge_quote = quote_for(lines, "krw").charges.sole
      live_total_cents = StripeChargeProcessor.presentment_cents_for(lines.sole.price_cents, BigDecimal(stripe_rates["krw"]) * live_rate_move, "krw")

      expect(charge_quote.rounding_delta_cents).to eq(18_000 - live_total_cents)
      expect(charge_quote.canonical_total_cents).to eq(lines.sole.price_cents)
    end

    it "keeps the listed price when the hourly rate changes after the page was loaded" do
      product = product_at(18_000_00, currency: "krw")
      token = Checkout::PagePrice.sign_exchange_rate("krw", market_rates["krw"].to_f)
      lines = [cart_line(product, page_rate_token: token)]
      currency_namespace.set("KRW", "1452.6")

      expect(charged_cents(lines, "krw")).to eq(18_000_00)
    end

    it "does not quote a US dollar price that no known rate gives" do
      lines = [cart_line(product_at(18_000_00, currency: "krw"))]
      currency_namespace.set("KRW", "1452.6")

      expect(quote_for(lines, "krw")).to be_nil
    end

    it "does not quote when Gumroad's fee is waived, because nothing can carry the difference" do
      allow(Feature).to receive(:active?).with(:waive_gumroad_fee_on_new_sales, seller).and_return(true)

      expect(quote_for([cart_line(product_at(18_000_00, currency: "krw"))], "krw")).to be_nil
    end

    it "does not quote while either switch is off" do
      lines = [cart_line(product_at(18_000_00, currency: "krw"))]

      [Checkout::PagePrice::FEATURE_NAME, Checkout::BuyerCurrencyEligibility::LISTED_CURRENCY_DIRECT_CHARGE_FEATURE_NAME].each do |flag|
        allow(Feature).to receive(:active?).with(flag, seller).and_return(false)
        Current.reset
        expect(quote_for(lines, "krw")).to be_nil
        allow(Feature).to receive(:active?).with(flag, seller).and_return(true)
      end
    end

    it "does not quote a product that is paid more than once, or a currency with the direct-listed lane" do
      membership = create(:membership_product, user: seller, price_cents: 18_000_00, price_currency_type: "krw")
      commission = product_at(18_000_00, currency: "krw").tap { _1.update_columns(native_type: Link::NATIVE_TYPE_COMMISSION) }
      lines = [
        cart_line(membership, unit_price_cents: 18_000_00, later_charge_kind: "subscription"),
        cart_line(commission, later_charge_kind: "commission"),
        cart_line(product_at(18_000_00, currency: "krw"), later_charge_kind: "installment"),
      ]
      lines.each { expect(quote_for([_1], "krw")).to be_nil }

      expect(quote_for([cart_line(product_at(18_00, currency: "eur"))], "eur")).to be_nil
      expect(quote_for([cart_line(product_at(1_800, currency: "jpy"))], "jpy")).to be_nil
    end
  end

  it "pays the seller from the US dollar price, and Gumroad's share carries the difference" do
    product = product_at(27_00)
    lines = [cart_line(product)]
    quote = quote_for(lines, "eur")
    live_total_cents = StripeChargeProcessor.presentment_cents_for(27_00, BigDecimal(stripe_rates["eur"]) * live_rate_move, "eur")
    expect(quote.presentment_total_cents - quote.charges.sole.rounding_delta_cents).to eq(live_total_cents)
    expect(quote.charges.sole.fx_rate).to eq(BigDecimal(stripe_rates["eur"]) * live_rate_move)
  end

  context "when the listed price includes the tax" do
    let(:product) { product_at(27_00) }
    let(:page_cents) { page_price_cents(product, "eur") }
    let(:tax_cents) { TaxInclusivePricing.tax_cents_in(page_cents, BigDecimal("0.2")) }

    def taxed_line(**attributes)
      cart_line(product, price_cents: 22_50, gumroad_tax_cents: 4_50, included_tax_cents: 4_50, included_tax_rate: BigDecimal("0.2"), **attributes)
    end

    it "charges the page price and takes the tax out of it" do
      lines = [taxed_line]
      allocation = quote_for(lines, "eur").line_allocations.sole

      expect(charged_cents(lines, "eur")).to eq(page_cents)
      expect(allocation.presentment_listed_price_cents).to eq(page_cents)
      expect(allocation.presentment_gumroad_tax_cents).to eq(tax_cents)
      expect(allocation.presentment_added_tax_cents).to eq(0)
    end

    it "keeps the typed tip whole, with its tax inside" do
      line = taxed_line(tip_cents: 4_50, listed_tip_cents: 5_40, gumroad_tax_cents: 5_40, included_tax_cents: 5_40)
      allocation = quote_for([line], "eur").line_allocations.sole
      tip_cents = StripeChargeProcessor.presentment_cents_for(5_40, BigDecimal(stripe_rates["eur"]), "eur")

      expect(allocation.presentment_total_cents).to eq(page_cents + tip_cents)
      expect(allocation.presentment_listed_tip_cents).to eq(tip_cents)
      expect(allocation.presentment_listed_price_cents + allocation.presentment_tip_cents - tip_cents).to eq(page_cents)
    end

    it "quotes and charges whole TWD after removing tax" do
      lines = [cart_line(product, price_cents: 22_50, removed_tax_cents: 4_50, removed_tax_rate: BigDecimal("0.2"))]
      quote = quote_for(lines, "twd")
      charged = charge(quote, lines, "twd").sole

      expect(page_price_cents(product, "twd")).to eq(870_00)
      expect(quote.line_allocations.sole).to have_attributes(
        presentment_listed_price_cents: 870_00, presentment_removed_tax_cents: 145_00, presentment_total_cents: 725_00
      )
      expect(quote.presentment_total_cents).to eq(725_00)
      expect(charged[:total_cents]).to eq(725_00)
      expect(charged[:lines].sole.presentment_price_cents).to eq(725_00)
    end

    it "keeps the tip and listed price when the net charge rounds down to whole TWD" do
      lines = [cart_line(product, price_cents: 22_29, tip_cents: 1_25, presentment_tip_cents: 40_00, removed_tax_cents: 4_71, removed_tax_rate: BigDecimal("0.2"))]
      allocation = quote_for(lines, "twd").line_allocations.sole

      expect(charged_cents(lines, "twd")).to eq(758_00)
      expect(allocation.presentment_listed_tip_cents).to eq(40_00)
      expect(allocation.presentment_listed_price_cents + allocation.presentment_tip_cents - 40_00).to eq(page_price_cents(product, "twd"))
      expect(allocation.presentment_removed_tax_cents).to eq(152_00)
    end

    context "with the highest VAT, which leaves the smallest fee" do
      let(:stripe_rates) { super().merge("eur" => "1.1429") }
      let(:product) { product_at(5_00) }

      it "still charges the page price" do
        lines = [cart_line(product, price_cents: 3_94, gumroad_tax_cents: 1_06, included_tax_cents: 1_06, included_tax_rate: BigDecimal("0.27"))]

        # $5 is €4.37. €4 is within the limit for small prices, but Gumroad's fee cannot pay for it.
        expect(page_cents).to eq(4_50)
        expect(charged_cents(lines, "eur")).to eq(page_cents)
      end
    end

    it "charges a business with a tax ID the page price without the tax" do
      lines = [cart_line(product, price_cents: 22_50, removed_tax_cents: 4_50, removed_tax_rate: BigDecimal("0.2"))]
      allocation = quote_for(lines, "eur").line_allocations.sole

      expect(charged_cents(lines, "eur")).to eq(page_cents - tax_cents)
      expect(allocation.presentment_listed_price_cents).to eq(page_cents)
      expect(allocation.presentment_removed_tax_cents).to eq(tax_cents)
    end
  end

  context "when the charge cannot be built from the page price" do
    # The older behaviour: the live rate, with the ending on the cart total.
    def older_total_cents(lines, currency)
      allow(Feature).to receive(:active?).with(Checkout::PagePrice::FEATURE_NAME, seller).and_return(false)
      Current.reset
      quote_for(lines, currency).presentment_total_cents
    end

    let(:product) { product_at(9_99) }

    it "uses the live rate when it is far from the stored one" do
      Checkout::PagePrice.store_rate("eur", BigDecimal(stripe_rates["eur"]) * BigDecimal("1.05"))
      lines = [cart_line(product)]

      expect(quote_for(lines, "eur").presentment_total_cents).to eq(older_total_cents(lines, "eur"))
    end

    it "uses the live rate when Gumroad's fee is waived and the rate moved the wrong way" do
      allow(Feature).to receive(:active?).with(:waive_gumroad_fee_on_new_sales, seller).and_return(true)
      lines = [cart_line(product)]
      quote = quote_for(lines, "eur")

      expect(quote.charges.sole.rounding_delta_cents).to eq(0)
      expect(quote.presentment_total_cents).to eq(older_total_cents(lines, "eur"))
    end

    it "changes neither the page nor the charge while the feature is off" do
      allow(Feature).to receive(:active?).with(Checkout::PagePrice::FEATURE_NAME, seller).and_return(false)

      expect(page_price_cents(product, "eur")).to eq(8_32)
      expect(quote_for([cart_line(product)], "eur").line_allocations.sole.page_price).to be_nil
    end
  end
end
