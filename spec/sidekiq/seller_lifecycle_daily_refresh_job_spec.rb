# frozen_string_literal: true

require "spec_helper"

describe SellerLifecycleDailyRefreshJob do
  describe "the nightly fire" do
    it "splits the seller id space into contiguous ranges, one job each" do
      create(:user, id: 1000).tap { |u| create(:product, user: u) }
      calls = []
      delays = []
      allow(described_class).to receive(:perform_in) { |delay, *args| delays << delay; calls << args }

      described_class.new.perform

      expect(calls).not_to be_empty
      expect(delays).to eq(Array.new(calls.size) { |i| i * described_class::SHARD_SPACING })
      ranges = calls.map { |from, to, _| [from, to] }
      expect(ranges.first.first).to eq(1)
      expect(ranges.last.last).to eq(Link.maximum(:user_id))
      ranges.each_cons(2) { |a, b| expect(b.first).to eq(a.last + 1) }
      expect(calls.map(&:last).uniq.size).to eq(1)
    end
  end

  describe "a shard" do
    it "scans only its range with the fire time it was given" do
      allow(SellerLifecycleDailyRefreshService).to receive(:call).and_return(0)

      described_class.new.perform(10, 20, "2026-12-11T04:10:00.000000Z")

      expect(SellerLifecycleDailyRefreshService).to have_received(:call)
        .with(now: Time.zone.parse("2026-12-11T04:10:00.000000Z"), user_id_range: 10..20)
    end
  end
end
