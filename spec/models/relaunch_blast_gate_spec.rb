# frozen_string_literal: true

require "spec_helper"

describe RelaunchBlastGate do
  describe "the release thresholds" do
    [
      [1000, 995, 5, 0, :release],
      [1000, 980, 20, 0, :hold],
      [1000, 970, 30, 0, :hold],
      [1000, 969, 31, 0, :stop],
      [1000, 1000, 0, 1, :hold],
      [1000, 1000, 0, 2, :stop],
      [1000, 998, 0, 0, :hold],
      [30, 0, 30, 0, :stop],
      [0, 0, 0, 0, :hold],
    ].each do |accepted, delivered, bounced, complained, decision|
      it "returns #{decision} for #{accepted} accepted, #{delivered} delivered, #{bounced} bounced and #{complained} complaints" do
        report = described_class::Report.new(planned: accepted, accepted:, delivered:, bounced:, complained:)
        expect(report.decision).to eq(decision)
      end
    end
  end
end
