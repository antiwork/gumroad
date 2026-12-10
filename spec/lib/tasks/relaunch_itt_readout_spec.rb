# frozen_string_literal: true

require "spec_helper"

describe "relaunch rake tasks" do
  before(:all) do
    # Re-loading a .rake file appends a second action to each task, which would make every
    # invocation run twice.
    unless Rake::Task.task_defined?("relaunch:itt_readout")
      Rake::Task.define_task(:environment) unless Rake::Task.task_defined?(:environment)
      load Rails.root.join("lib", "tasks", "relaunch_itt_readout.rake")
    end
  end

  # No env helper gem in this suite, so the variable is set and put back by hand.
  def with_env(name, value)
    original = ENV[name]
    ENV[name] = value
    yield
  ensure
    ENV[name] = original
  end

  # The task is the only caller of the read-out, so this is where the ENV handoff is pinned: a
  # misspelled variable or a dropped parse would print a read-out that silently omits the
  # pre-launch exposure line.
  def run_task
    task = Rake::Task["relaunch:itt_readout"]
    task.reenable
    task.invoke
  end

  describe "relaunch:itt_readout" do
    let(:service) { instance_double(RelaunchIttReadoutService, to_text: "the read-out") }

    before { allow(RelaunchIttReadoutService).to receive(:new).and_return(service) }

    context "without RELAUNCH_LIVE_FROM" do
      before { ENV.delete("RELAUNCH_LIVE_FROM") }

      it "prints the read-out with no treatment_live_from" do
        expect(RelaunchIttReadoutService).to receive(:new).with(treatment_live_from: nil)

        expect { run_task }.to output("the read-out\n").to_stdout
      end
    end

    context "with RELAUNCH_LIVE_FROM" do
      it "parses it and hands it to the service" do
        expect(RelaunchIttReadoutService).to receive(:new).with(
          treatment_live_from: Time.zone.parse("2026-12-09T21:47:59Z")
        )

        with_env("RELAUNCH_LIVE_FROM", "2026-12-09T21:47:59Z") do
          expect { run_task }.to output("the read-out\n").to_stdout
        end
      end
    end

    context "with an empty RELAUNCH_LIVE_FROM" do
      it "treats it as unset rather than parsing an empty string" do
        expect(RelaunchIttReadoutService).to receive(:new).with(treatment_live_from: nil)

        with_env("RELAUNCH_LIVE_FROM", "") do
          expect { run_task }.to output("the read-out\n").to_stdout
        end
      end
    end
  end
end
