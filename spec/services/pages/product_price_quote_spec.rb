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
end
