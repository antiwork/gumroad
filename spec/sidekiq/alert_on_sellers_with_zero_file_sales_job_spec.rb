# frozen_string_literal: true

require "spec_helper"

describe AlertOnSellersWithZeroFileSalesJob do
  before { allow(InternalNotificationWorker).to receive(:perform_async) }

  it "reports a seller to the risk room and says it changed nothing" do
    seller = create(:user)
    create_list(:purchase, 30, link: create(:product, user: seller, price_cents: 1399))

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async).with(
      "risk", "Sellers taking sales on listings with no files",
      include(seller.email, "30 paid sales on 1 listing", "Nothing has been done to these accounts.")
    )
  end

  it "says nothing when no seller qualifies" do
    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end
end
