# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"

describe TemporalHeartbeat do
  it "repeats the latest checkpoint on every beat, so a bare beat never erases it" do
    stub_const("#{described_class}::INTERVAL", 0.05)
    beats = Queue.new
    activity = Class.new(Temporalio::Activity::Definition) do
      def execute
        TemporalHeartbeat.during("start") do |heartbeat|
          sleep 0.3
          heartbeat.checkpoint(7)
          sleep 0.3
        end
      end
    end

    Temporalio::Testing::ActivityEnvironment.new(on_heartbeat: ->(details) { beats << details }).run(activity)

    recorded = Array.new(beats.size) { beats.pop }
    expect(recorded.first).to eq(["start"])
    expect(recorded.last).to eq([7])
    expect(recorded.count { _1 == [7] }).to be >= 2
  end
end
