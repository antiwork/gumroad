# frozen_string_literal: true

require "spec_helper"

describe Lulu::LowestPrice do
  let(:edition) { create(:lulu_edition, :passed) }
  let(:product) { edition.base_variant.owning_product }

  def cents = described_class.new(edition).cents

  # What is left of a sale after the fees that Purchase#calculate_fees takes, less what Lulu charges.
  def left_of(price_cents, cost_cents, shipping_cents, on_discover:)
    paid_cents = price_cents + shipping_cents
    fee_cents = on_discover ? (paid_cents * 0.3).round : (paid_cents * 0.129).round + 80
    price_cents - fee_cents - cost_cents
  end

  it "covers the cost and the fees on the shipping of the dearest place, on Discover and off it, and leaves the seller six cents" do
    expect(cents).to eq(1728)
    expect(left_of(1728, 813, 1302, on_discover: true)).to eq(6)
    expect(left_of(1728, 813, 1302, on_discover: false)).to be >= 6
    { "US" => 855, "US_REMOTE" => 828, "GB" => 774 }.each do |place, cost_cents|
      expect(left_of(1728, cost_cents, edition.shipping_cents_by_destination[place].first, on_discover: true)).to be >= 6
    end
  end

  it "covers the fixed fee of a cheap book" do
    edition.assign_attributes(cost_cents_by_country: { "US" => 300 }, shipping_cents_by_destination: { "US" => [20] })

    expect(cents).to eq(447)
    expect(left_of(447, 300, 20, on_discover: false)).to be_between(6, 7)
  end

  it "uses the seller's own fee when that needs a higher price" do
    product.user.update!(custom_fee_per_thousand: 400)

    expect(cents).to eq(2553)
  end

  it "has no minimum if the combined fee exceeds the price" do
    product.user.update!(custom_fee_per_thousand: 1000)

    expect(cents).to be_nil
  end

  it "adds the VAT of a UK price only when the seller's prices include tax" do
    create(:zip_tax_rate, country: "GB", state: nil, zip_code: nil, combined_rate: 0.20, is_seller_responsible: false)
    edition.assign_attributes(cost_cents_by_country: { "GB" => 774 }, shipping_cents_by_destination: { "GB" => [522] })
    Feature.activate_user(TaxInclusivePricing::FEATURE, product.user)

    expect(cents).to eq(1606)

    product.user.update!(tax_inclusive_pricing_enabled: false)
    expect(cents).to eq(1338)
  end

  it "is nil before the check has the costs and the shipping" do
    expect(described_class.new(build(:lulu_edition, :passed, cost_cents_by_country: nil)).cents).to be_nil
    expect(described_class.new(build(:lulu_edition, :passed, shipping_cents_by_destination: nil)).cents).to be_nil
  end
end
