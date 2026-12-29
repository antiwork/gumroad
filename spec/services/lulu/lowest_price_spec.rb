# frozen_string_literal: true

require "spec_helper"

describe Lulu::LowestPrice do
  let(:edition) { create(:lulu_edition, :passed) }
  let(:product) { edition.base_variant.owning_product }

  def cents = described_class.new(edition).cents

  # What is left of a sale after the fees that Purchase#calculate_fees takes, less what Lulu charges.
  def left_of(price_cents, cost_cents, on_discover:)
    fee_cents = on_discover ? (price_cents * 0.3).round : (price_cents * 0.129).round + 80
    price_cents - fee_cents - cost_cents
  end

  it "covers the cost of the dearest country on Discover and off it, and no more" do
    expect(cents).to eq(1222)
    expect(left_of(1222, 855, on_discover: true)).to be_between(0, 1)
    expect(left_of(1222, 855, on_discover: false)).to be >= 0
  end

  it "covers the fixed fee of a cheap book" do
    edition.cost_cents_by_country = { "US" => 300 }

    expect(cents).to eq(437)
    expect(left_of(437, 300, on_discover: false)).to be_between(0, 1)
  end

  it "uses the seller's own fee when that needs a higher price" do
    product.user.update!(custom_fee_per_thousand: 400)

    expect(cents).to eq(1638)
  end

  it "has no minimum if the combined fee exceeds the price" do
    product.user.update!(custom_fee_per_thousand: 1000)

    expect(cents).to be_nil
  end

  it "adds the VAT that is part of a UK price" do
    create(:zip_tax_rate, country: "GB", state: nil, zip_code: nil, combined_rate: 0.20, is_seller_responsible: false)

    expect(cents).to eq(1328)
  end

  it "is nil before the check has the costs" do
    edition.cost_cents_by_country = nil

    expect(cents).to be_nil
  end
end
