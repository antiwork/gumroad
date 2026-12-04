# frozen_string_literal: true

require "spec_helper"

describe Radar::SellerPriceConcentrationScanService do
  def seller_selling(prices_cents, listings: 1)
    seller = create(:user)
    products = Array.new(listings) { create(:product, user: seller) }
    prices_cents.each_with_index { |cents, i| create(:purchase, link: products[i % listings], price_cents: cents) }
    seller
  end

  let(:fixed_prices) { [1399, 3399, 5599, 7799, 10999] }

  it "reports a seller whose sales sit on five prices" do
    seller = seller_selling(fixed_prices * 40)

    result = described_class.call[:sellers]
    expect(result.map { |s| s[:seller_id] }).to eq([seller.id])
    expect(result.first).to include(paid_sales: 200, concentrated_sales: 200, share: 1.0,
                                    prices_cents: fixed_prices.sort, listings: 1, email: seller.email)
  end

  it "skips a seller below the paid-sales floor" do
    seller_selling(fixed_prices * 39 + [1399, 1399, 1399, 1399])

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips a seller whose sales spread across many prices" do
    seller_selling(((1..20).map { |i| 1000 + i * 100 }) * 10)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "ignores prices under the minimum when measuring concentration" do
    seller_selling([500] * 200)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips a seller with a large catalog" do
    seller_selling(fixed_prices * 10, listings: 15)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "still reports a seller whose listings are all gone" do
    seller = seller_selling(fixed_prices * 40)
    seller.products.update_all(deleted_at: Time.current)

    result = described_class.call[:sellers]

    expect(result.map { |s| s[:seller_id] }).to eq([seller.id])
    expect(result.first).to include(listings: 0)
  end

  it "ignores sales outside the lookback window" do
    seller = seller_selling(fixed_prices * 40)
    seller.sales.update_all(created_at: 91.days.ago)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "does not count refunded sales" do
    seller = seller_selling(fixed_prices * 40)
    seller.sales.limit(10).update_all(stripe_refunded: true)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "only reads sellers who sold in the active window" do
    seller = seller_selling(fixed_prices * 40)
    seller.sales.update_all(created_at: 3.days.ago)

    expect(described_class.call[:sellers]).to be_empty
  end
end
