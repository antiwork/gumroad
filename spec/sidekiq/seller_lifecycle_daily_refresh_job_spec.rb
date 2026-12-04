# frozen_string_literal: true

require "spec_helper"

describe SellerLifecycleDailyRefreshJob do
  it "rebuilds the lifecycle table through the scan service" do
    allow(SellerLifecycleDailyRefreshService).to receive(:call).and_return(0)

    described_class.new.perform

    expect(SellerLifecycleDailyRefreshService).to have_received(:call)
  end
end
