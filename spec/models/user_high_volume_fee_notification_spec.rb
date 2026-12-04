# frozen_string_literal: true

require "spec_helper"

describe User, "high-volume fee activation notice" do
  let(:seller) { create(:user, currency_type: "usd") }

  before do
    allow(seller).to receive(:month_to_date_gross_sales_cents).and_return(User::HIGH_VOLUME_FEE_THRESHOLD_CENTS)
    Feature.activate_user(:high_volume_seller_fee, seller)
  end

  it "enqueues the notice when the seller becomes eligible" do
    expect do
      seller.refresh_high_volume_fee_eligibility!
    end.to change { SendHighVolumeFeeActivatedEmailJob.jobs.size }.by(1)
  end

  it "does not enqueue it again once the seller has been told" do
    seller.high_volume_fee_notified_at = Time.current.iso8601
    seller.save!(validate: false)

    expect do
      seller.refresh_high_volume_fee_eligibility!
    end.not_to change { SendHighVolumeFeeActivatedEmailJob.jobs.size }
  end

  it "does not enqueue it while the flag is off" do
    Feature.deactivate_user(:high_volume_seller_fee, seller)

    expect do
      seller.refresh_high_volume_fee_eligibility!
    end.not_to change { SendHighVolumeFeeActivatedEmailJob.jobs.size }
  end
end
