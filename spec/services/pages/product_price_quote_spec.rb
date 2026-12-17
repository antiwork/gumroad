# frozen_string_literal: true

require "spec_helper"

describe Pages::ProductPriceQuote do
  let(:product) { create(:product, price_cents: 2000, price_currency_type: "usd") }
  let(:offer_code) { create(:percentage_offer_code, user: product.user, products: [product], amount_percentage: 25) }

  it "quotes the set price when the visitor brought no code" do
    quote = described_class.for(product)

    expect(quote).to include(price_cents: 2000, base_price_cents: 2000, price: "$20", original_price: nil)
  end

  it "quotes the link's code when the visitor brought one" do
    quote = described_class.for(product, offer_code: offer_code.code)

    expect(quote).to include(price_cents: 1500, base_price_cents: 2000, price: "$15", original_price: "$20")
  end

  it "quotes the set price when the code cannot apply to this product" do
    other = create(:percentage_offer_code, user: product.user, products: [create(:product, user: product.user, price_cents: 5000)])
    quote = described_class.for(product, offer_code: other.code)

    expect(quote).to include(price_cents: 2000, price: "$20", original_price: nil)
  end

  it "keeps the product's better default code instead of the link's weaker one" do
    better = product.user.offer_codes.create!(code: "better", amount_percentage: 40, products: [product])
    product.update!(default_offer_code: better)
    quote = described_class.for(product.reload, offer_code: offer_code.code)

    expect(quote).to include(price_cents: 1200, price: "$12", original_price: "$20")
  end

  it "quotes a membership at its default recurrence" do
    membership = create(:membership_product, user: product.user, price_cents: 1000)
    quote = described_class.for(membership.reload)

    expect(quote[:price_cents]).to eq(1000)
    expect(quote[:price]).to include("$10")
  end

  # Checkout charges a PPP-eligible visitor the lower of the code price and the PPP price, and the
  # native page shows that same amount, so the quote must too.
  describe "a visitor from a purchasing power parity country" do
    let(:ppp_details) { { country: "India", factor: 0.5, minimum_price: 99 } }

    it "quotes the PPP price when the visitor brought no code" do
      quote = described_class.for(product, ppp_details:)

      expect(quote).to include(price_cents: 1000, base_price_cents: 2000, price: "$10", original_price: "$20")
    end

    it "keeps the PPP price when the link's code takes off less" do
      quote = described_class.for(product, offer_code: offer_code.code, ppp_details:)

      expect(quote).to include(price_cents: 1000, price: "$10", original_price: "$20")
    end

    it "keeps the code price when the link's code takes off more" do
      deep = product.user.offer_codes.create!(code: "deep", amount_percentage: 75, products: [product])
      quote = described_class.for(product, offer_code: deep.code, ppp_details:)

      expect(quote).to include(price_cents: 500, price: "$5", original_price: "$20")
    end

    it "never quotes below the currency minimum" do
      quote = described_class.for(product, ppp_details: ppp_details.merge(factor: 0.01))

      expect(quote).to include(price_cents: 99, price: "99¢", original_price: "$20")
    end

    it "leaves a free product free" do
      free = create(:product, user: product.user, price_cents: 0)
      quote = described_class.for(free, ppp_details:)

      expect(quote).to include(price_cents: 0, original_price: nil)
    end

    it "quotes the set price when the visitor has no PPP details" do
      quote = described_class.for(product, ppp_details: nil)

      expect(quote).to include(price_cents: 2000, price: "$20", original_price: nil)
    end

    it "applies the factor to an option's own price" do
      category = create(:variant_category, link: product)
      create(:variant, variant_category: category, name: "Pro", price_difference_cents: 1000)
      option = product.reload.option_prices.find { |entry| entry[:name] == "Pro" }
      quote = described_class.for(product, option:, ppp_details:)

      expect(quote).to include(price_cents: 1500, base_price_cents: 3000, price: "$15", original_price: "$30")
    end

    it "applies the factor to a membership at its default recurrence" do
      membership = create(:membership_product, user: product.user, price_cents: 1000)
      quote = described_class.for(membership.reload, ppp_details:)

      expect(quote[:price_cents]).to eq(500)
      expect(quote[:price]).to include("$5")
      expect(quote[:original_price]).to include("$10")
    end
  end
end
