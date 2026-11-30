# frozen_string_literal: true

require "spec_helper"

describe AlertOnSellersWithZeroPricePaddingJob do
  before { allow(InternalNotificationWorker).to receive(:perform_async) }

  it "reports a padding seller to the risk room and says it changed nothing" do
    seller = create(:user)
    product = create(:product, user: seller)
    5.times do
      charge = create(:charge, seller:)
      [0, 0, 0, 0, 14499].each do |cents|
        purchase = create(:purchase, link: product, price_cents: cents)
        ChargePurchase.create!(charge:, purchase:)
      end
    end

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async).with(
      "risk", "Sellers padding orders with free items",
      include(seller.email, "5 padded orders", "$144.99", "Nothing has been done to these accounts.")
    )
  end

  it "says nothing when no seller qualifies" do
    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end
end
