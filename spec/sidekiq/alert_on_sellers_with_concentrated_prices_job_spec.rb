# frozen_string_literal: true

require "spec_helper"

describe AlertOnSellersWithConcentratedPricesJob do
  before do
    allow(InternalNotificationWorker).to receive(:perform_async)
    # The scan's own floor is exercised in its service spec; here it is lowered so the report can
    # be built from a handful of purchases.
    stub_const("Radar::SellerPriceConcentrationScanService::MIN_PAID_SALES", 5)
  end

  def concentrated_purchase_set(seller)
    product = create(:product, user: seller)
    [1399, 3399, 5599, 7799, 10999].cycle.first(5)
                                   .each { |cents| create(:purchase, link: product, price_cents: cents) }
  end

  it "reports a concentrated seller to the risk room and says it changed nothing" do
    seller = create(:user)
    concentrated_purchase_set(seller)

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async).with(
      "risk", "Sellers whose sales concentrate on a few fixed prices",
      include(seller.email, "5 of 5 paid sales (100.0%)", "$13.99 / $33.99 / $55.99 / $77.99 / $109.99",
              "1 listing", "at least 5 paid sales", "Nothing has been done to these accounts.")
    )
  end

  it "says nothing when no seller qualifies" do
    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end

  it "reports a seller once and not again on the next day's run" do
    concentrated_purchase_set(create(:user))

    described_class.new.perform
    expect(InternalNotificationWorker).to have_received(:perform_async).once

    described_class.new.perform
    expect(InternalNotificationWorker).to have_received(:perform_async).once
  end

  it "reports a seller again when the concentration gets worse" do
    seller = create(:user)
    scan = lambda do |paid_sales, share|
      { sellers: [{ seller_id: seller.id, email: seller.email, created_at: seller.created_at,
                    paid_sales:, concentrated_sales: (paid_sales * share).round, share:,
                    prices_cents: [1399], listings: 1 }] }
    end
    allow(Radar::SellerPriceConcentrationScanService).to receive(:call).and_return(scan.call(5, 0.91), scan.call(5, 0.92))

    described_class.new.perform
    described_class.new.perform
    expect(InternalNotificationWorker).to have_received(:perform_async).once

    allow(Radar::SellerPriceConcentrationScanService).to receive(:call).and_return(scan.call(55, 0.97))

    described_class.new.perform
    expect(InternalNotificationWorker).to have_received(:perform_async).twice
  end
end
