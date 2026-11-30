# frozen_string_literal: true

require "spec_helper"

describe AlertOnSellersWithConcentratedPricesJob do
  before { allow(InternalNotificationWorker).to receive(:perform_async) }

  it "reports a concentrated seller to the risk room and says it changed nothing" do
    seller = create(:user)
    product = create(:product, user: seller)
    [1399, 3399, 5599, 7799, 10999].cycle.first(50).each { |cents| create(:purchase, link: product, price_cents: cents) }

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async).with(
      "risk", "Sellers whose sales concentrate on a few fixed prices",
      include(seller.email, "50 of 50 paid sales (100.0%)", "$13.99 / $33.99 / $55.99 / $77.99 / $109.99",
              "1 listing", "Nothing has been done to these accounts.")
    )
  end

  it "says nothing when no seller qualifies" do
    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end
end
