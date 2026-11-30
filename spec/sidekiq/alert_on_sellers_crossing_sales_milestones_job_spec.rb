# frozen_string_literal: true

require "spec_helper"

describe AlertOnSellersCrossingSalesMilestonesJob do
  before { allow(InternalNotificationWorker).to receive(:perform_async) }

  it "reports a seller due a re-review to the risk room and says it changed nothing" do
    stub_const("Radar::SellerSalesMilestoneScanService::MILESTONES", [3, 5, 8])
    seller = create(:user)
    product = create(:product, user: seller)
    3.times { create(:purchase, link: product) }

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async).with(
      "risk", "Sellers due a sales-milestone re-review",
      include(seller.email, "3 sales crossed", "never reviewed", "Nothing has been done to these accounts.")
    )
  end

  it "says nothing when no seller qualifies" do
    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end
end
