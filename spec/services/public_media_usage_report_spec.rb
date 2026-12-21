# frozen_string_literal: true

require "spec_helper"

describe PublicMediaUsageReport do
  let(:report) { described_class.new(seller: create(:user), public_files: []) }

  it "reports unavailable when the pending scan cannot be cached" do
    allow(Rails.cache).to receive(:read).and_return(nil)
    allow(Rails.cache).to receive(:write).and_return(false)
    expect(ComputePublicMediaUsageJob).not_to receive(:perform_async)

    expect(report.call).to eq("status" => "unavailable")
  end
end
