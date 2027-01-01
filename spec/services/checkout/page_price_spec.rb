# frozen_string_literal: true

require "spec_helper"

describe Checkout::PagePrice do
  include CurrencyHelper

  let(:seller) { create(:user, disable_buyer_local_currency: false) }
  let(:product) { create(:product, user: seller, price_cents: 10_00, price_currency_type: Currency::USD) }
  let(:merchant_account) { create(:merchant_account, user: seller) }

  def page_price(buyer_currency: Currency::CAD, native_eur: false)
    described_class.for(product:, merchant_account:, buyer_currency:, native_eur:)
  end

  before do
    Current.reset
    @listed_rates = %w[EUR GBP].index_with { currency_namespace.get(_1) }
    currency_namespace.set("EUR", "0.9")
    currency_namespace.set("GBP", "0.75")
    described_class.store_rate(Currency::CAD, BigDecimal("0.8"))
    allow(Feature).to receive(:active?).and_call_original
    [described_class::FEATURE_NAME, :buyer_local_currency, Checkout::BuyerCurrencyEligibility::FEATURE_NAME].each do |flag|
      allow(Feature).to receive(:active?).with(flag, seller).and_return(true)
    end
  end

  after do
    @listed_rates.each { |currency, rate| rate ? currency_namespace.set(currency, rate) : currency_namespace.del(currency) }
    currency_namespace.del("CHECKOUT_PAGE_CAD")
  end

  describe "#amount_cents" do
    # app/javascript/utils/buyerLocalPricing.test.ts runs the same cases through the browser's copy.
    JSON.parse(Rails.root.join("spec/fixtures/buyer_local_pricing.json").read).each do |shared_case|
      it "matches the shared cases: #{shared_case["name"]}" do
        pricing = shared_case["pricing"]
        price = described_class.new(
          currency: shared_case["currency"],
          fx_rate: BigDecimal("1"),
          exchange_rate: pricing["exchange_rate"],
          rate: pricing["rate"],
          ending: pricing["ending"] && described_class::Ending.new(max_down_per_thousand: pricing["ending"]["max_down_per_thousand"])
        )

        expect(JSON.parse(price.to_json)).to eq(pricing)
        shared_case["prices"].each do |example|
          undiscounted_cents = example["undiscounted"] || example["listed"]
          expect(price.amount_cents(example["listed"], undiscounted_cents:)).to eq(example["price"]), "listed #{example["listed"]} of #{undiscounted_cents}"
        end
      end
    end
  end

  describe ".for" do
    it "converts with the stored Stripe rate and makes the price clean" do
      expect(page_price).to have_attributes(currency: Currency::CAD, fx_rate: BigDecimal("0.8"), rate: 1.25)
      # $9.99 converts to CA$12.49.
      expect(page_price.amount_cents(9_99)).to eq(11_99)
    end

    it "uses the hourly market rate for sales that Stripe does not convert" do
      expect(page_price(buyer_currency: Currency::EUR, native_eur: true).amount_cents(9_99)).to eq(8_99)
    end

    it "turns a listed price into US dollars at the rate the cart uses" do
      product.update_columns(price_currency_type: Currency::GBP)

      expect(page_price.exchange_rate).to eq(0.75)
    end

    it "takes the kind of price from the listed currency, not from its US dollar value" do
      product.update_columns(price_currency_type: Currency::GBP)

      # £7.99 is $10.65 and converts to CA$13.31. £8 is $10.67 and converts to CA$13.34.
      expect(page_price.amount_cents(7_99)).to eq(12_99)
      expect(page_price.amount_cents(8_00)).to eq(13_00)
    end

    it "keeps the listed price of a product that is already in the buyer's currency" do
      product.update_columns(price_currency_type: Currency::CAD)

      expect(page_price.amount_cents(12_34)).to eq(12_34)
    end

    it "is off while the seller does not have the feature" do
      allow(Feature).to receive(:active?).with(described_class::FEATURE_NAME, seller).and_return(false)

      expect(page_price).to be_nil
    end

    it "is off while the seller does not charge in the buyer's currency" do
      allow(Feature).to receive(:active?).with(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller).and_return(false)

      expect(page_price).to be_nil
    end

    it "is off for US dollars" do
      expect(page_price(buyer_currency: Currency::USD)).to be_nil
    end

    it "is off when there is no stored rate" do
      currency_namespace.del("CHECKOUT_PAGE_CAD")
      Current.reset

      expect(page_price).to be_nil
    end

    it "keeps the exact converted price when the seller turned clean prices off" do
      seller.update!(disable_buyer_currency_rounding: true)

      expect(page_price.amount_cents(9_99)).to eq(12_49)
    end

    it "adds no ending to a price the buyer types" do
      product.update!(customizable_price: true)

      expect(page_price.ending).to be_nil
    end

    it "adds no ending to a preorder or a commission" do
      product.is_in_preorder_state = true
      expect(page_price.ending).to be_nil

      product.is_in_preorder_state = false
      product.native_type = Link::NATIVE_TYPE_COMMISSION
      expect(page_price.ending).to be_nil
    end
  end

  describe ".stored_rate" do
    before { Current.reset }

    it "keeps every digit and expires the rate" do
      described_class.store_rate(Currency::CAD, BigDecimal("0.000061234567"))

      expect(described_class.stored_rate(Currency::CAD)).to eq(BigDecimal("0.000061234567"))
      expect(currency_namespace.ttl("CHECKOUT_PAGE_CAD")).to be_between(1, described_class::RATE_TTL.to_i)
    end

    it "is nil for a rate that is not a positive number" do
      currency_namespace.set("CHECKOUT_PAGE_CAD", "0")

      expect(described_class.stored_rate(Currency::CAD)).to be_nil
    end
  end
end
