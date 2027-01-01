# frozen_string_literal: true

require "spec_helper"

describe PaypalPayoutFallback do
  it "retains one result and ignores older and duplicate reports" do
    expect(described_class.latest).to be_nil
    described_class.record(30, 123)
    described_class.record(20, 0)
    described_class.record(30, 456)
    expect(described_class.latest).to eq([30, 123])

    described_class.record(40, 0)
    described_class.record(35, 789)
    expect(described_class.latest).to eq([40, 0])
    expect(described_class.count).to eq(1)
  end

  it "records the latest result even when a replica does not see the first write yet" do
    described_class.record(10, 0)
    described_class.with_connection do |connection|
      RSpec::Mocks.with_temporary_scope do
        allow(connection).to receive(:select_all).and_return(ActiveRecord::Result.empty)
        described_class.record(20, 123)
      end
    end
    expect(described_class.latest).to eq([20, 123])
  end
end
