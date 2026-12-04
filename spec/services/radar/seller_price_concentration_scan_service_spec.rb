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

  # The scan narrows sellers down in stages and reads rows only for the sellers the cheap stages
  # left, in fixed-size slices. A seller must come out the same whichever slice it lands in.
  it "reports every seller that passes the narrowing stages, across slice boundaries" do
    stub_const("#{described_class}::CANDIDATE_BATCH_SIZE", 1)
    stub_const("#{described_class}::BATCH_SIZE", 1)
    sellers = Array.new(3) { seller_selling(fixed_prices * 40) }

    result = described_class.call[:sellers]

    expect(result.map { |s| s[:seller_id] }).to match_array(sellers.map(&:id))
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
