# frozen_string_literal: true

require "spec_helper"

describe AlertOnSellersWithConcentratedPricesJob do
  before { allow(InternalNotificationWorker).to receive(:perform_async) }

  # 200 paid sales on five fixed prices: the floor of the tightened scan, fully concentrated.
  def concentrated_seller(count: 200)
    seller = create(:user)
    product = create(:product, user: seller)
    prices = [1399, 3399, 5599, 7799, 10999]
    count.times { |i| create(:purchase, link: product, price_cents: prices[i % prices.size]) }
    [seller, product]
  end

  it "reports a concentrated seller to the risk room and says it changed nothing" do
    seller, = concentrated_seller

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async).with(
      "risk", "Sellers whose sales concentrate on a few fixed prices",
      include(seller.email, "200 of 200 paid sales (100.0%)", "$13.99 / $33.99 / $55.99 / $77.99 / $109.99",
              "1 listing", "Nothing has been done to these accounts.")
    )
  end

  it "does not name the same seller again while the concentration is unchanged" do
    concentrated_seller

    2.times { described_class.new.perform }

    expect(InternalNotificationWorker).to have_received(:perform_async).once
  end

  it "names a seller again once the paid-sales base at least doubles" do
    _seller, product = concentrated_seller

    described_class.new.perform
    200.times { create(:purchase, link: product, price_cents: 1399) }
    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async).twice
  end

  it "sends the alert before it records the report" do
    concentrated_seller
    allow(Radar::PriceConcentrationReport).to receive(:record!).and_raise(StandardError, "redis down")

    expect { described_class.new.perform }.to raise_error(StandardError, "redis down")

    # The alert went out before recording blew up, so a retry re-reports instead of silencing them.
    expect(InternalNotificationWorker).to have_received(:perform_async)
  end

  it "says nothing when no seller qualifies" do
    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end
end
