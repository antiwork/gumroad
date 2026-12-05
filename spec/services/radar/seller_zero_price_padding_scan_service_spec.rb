# frozen_string_literal: true

require "spec_helper"

describe Radar::SellerZeroPricePaddingScanService do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  def order_with(prices_cents, seller: self.seller, product: self.product)
    charge = create(:charge, seller:)
    prices_cents.map do |cents|
      create(:purchase, link: product, price_cents: cents).tap { |purchase| ChargePurchase.create!(charge:, purchase:) }
    end
  end

  def padded_orders(count, **options)
    count.times { order_with([0, 0, 0, 0, 7799], **options) }
  end

  it "reports a seller with five padded orders" do
    padded_orders(5)

    result = described_class.call[:sellers]
    expect(result.map { |s| s[:seller_id] }).to eq([seller.id])
    expect(result.first).to include(padded_orders: 5, priced_cents: [7799] * 5, email: seller.email)
  end

  it "skips a seller below the order floor" do
    padded_orders(4)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips orders with fewer than three free items" do
    5.times { order_with([0, 0, 7799]) }

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips orders whose priced item is under the floor" do
    5.times { order_with([0, 0, 0, 1999]) }

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips orders with more than one priced item" do
    5.times { order_with([0, 0, 0, 7799, 2500]) }

    expect(described_class.call[:sellers]).to be_empty
  end

  it "ignores free items that are bundle contents" do
    5.times do
      purchases = order_with([0, 0, 0, 7799])
      purchases.first(3).each { |purchase| purchase.update!(is_bundle_product_purchase: true) }
    end

    expect(described_class.call[:sellers]).to be_empty
  end

  it "ignores orders outside the lookback window" do
    padded_orders(5)
    Charge.update_all(created_at: 31.days.ago)

    expect(described_class.call[:sellers]).to be_empty
  end
end
