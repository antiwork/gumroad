# frozen_string_literal: true

require "spec_helper"

describe Onetime::RefreshAnnualHighVolumeFeeEligibility do
  let(:seller) { create(:user) }
  let(:other_seller) { create(:user) }

  def sale(user, cents, at)
    product = create(:product, user:)
    create(:purchase, link: product, seller: user).update_columns(price_cents: cents, created_at: at)
  end

  before do
    allow(ReplicaLagWatcher).to receive(:watch)
    travel_to Time.utc(2026, 6, 15, 12)
    sale(seller, 6_000_000, Time.utc(2026, 1, 1, 0, 0, 0))
    sale(seller, 4_000_000, Time.utc(2026, 6, 14))
    sale(other_seller, 9_000_000, Time.utc(2026, 2, 1))
    sale(other_seller, 9_000_000, Time.utc(2025, 12, 31))
    RefreshAnnualHighVolumeSellerFeeEligibilityJob.clear
  end

  it "queues a refresh for sellers past $100,000 this year, added up across months" do
    expect(described_class.process(dry_run: false)).to eq(1)
    expect(RefreshAnnualHighVolumeSellerFeeEligibilityJob.jobs.map { _1["args"] }).to eq([[seller.id]])
  end

  it "queues nothing on a dry run" do
    expect(described_class.process).to eq(1)
    expect(RefreshAnnualHighVolumeSellerFeeEligibilityJob.jobs).to be_empty
  end
end
