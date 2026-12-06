# frozen_string_literal: true

require "spec_helper"

describe Purchase, "high-volume fee eligibility refresh on a sale" do
  let(:seller) { create(:user) }

  before { Feature.activate(:high_volume_seller_fee) }

  # Products cap at $5,000, so a $20,000 month is several sales.
  def complete_sales(count, price_cents: 500_000)
    product = create(:product, user: seller, price_cents:)
    count.times do
      purchase = create(:purchase, link: product, seller:, purchase_state: "in_progress")
      purchase.update!(purchase_state: "successful")
    end
  end

  it "puts a seller on the lower rate when a paid sale takes the month past $20,000, with the flag on for everyone" do
    complete_sales(4)

    expect(seller.reload.high_volume_seller_fee?).to be(true)
    expect(seller.gumroad_fee_per_thousand).to eq(User::HIGH_VOLUME_FEE_PER_THOUSAND)
  end

  it "leaves a seller under $20,000 on the standard rate" do
    complete_sales(3)

    expect(seller.reload.high_volume_seller_fee?).to be(false)
    expect(seller.gumroad_fee_per_thousand).to eq(Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND)
  end

  it "does not lock the seller or sum the month for a free sale" do
    expect_any_instance_of(User).not_to receive(:refresh_high_volume_fee_eligibility!)
    expect(RefreshHighVolumeSellerFeeEligibilityJob).not_to receive(:perform_async)

    complete_sales(1, price_cents: 0)
  end
end
