# frozen_string_literal: true

require "spec_helper"

describe "Purchase license minting and after_commit callbacks" do
  let(:product) { create(:product, is_licensed: true) }
  let(:purchase) { create(:purchase, link: product, purchase_state: "in_progress") }

  it "keeps the state change visible after the transition mints a license" do
    purchase.mark_successful!

    expect(purchase.license).to be_present
    expect(purchase.purchase_state_previous_change).to eq(%w[in_progress successful])
  end

  it "runs the callbacks that wait for the purchase to become successful" do
    purchase

    expect { purchase.mark_successful! }
      .to change { SendMetaConversionEventJob.jobs.count { |job| job["args"] == [purchase.id] } }.by(1)
  end

  it "refreshes the high volume fee eligibility of the seller" do
    allow(Feature).to receive(:active?).and_call_original
    allow(Feature).to receive(:active?).with(:high_volume_seller_fee, product.user).and_return(true)
    expect(purchase).to receive(:enqueue_high_volume_fee_eligibility_refresh).and_call_original

    purchase.mark_successful!
  end
end
