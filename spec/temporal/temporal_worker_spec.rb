# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"

describe TemporalWorker do
  around do |example|
    Temporalio::Testing::WorkflowEnvironment.start_local do |env|
      @env = env
      example.run
    end
  end

  def run_workflow(workflow)
    task_queue = "test-#{SecureRandom.uuid}"
    workers = TemporalWorker.new(client: @env.client, task_queue:).build
    Temporalio::Worker.run_all(*workers) do
      @env.client.execute_workflow(workflow, id: "test-#{SecureRandom.uuid}", task_queue:, execution_timeout: 30)
    end
  end

  it "runs the ping workflow's activity and returns where it ran" do
    expect(run_workflow(PingWorkflow)).to eq("revision" => REVISION, "hostname" => Socket.gethostname)
  end

  it "runs activities inside the Rails executor" do
    stub_const("ExecutorCheckActivity", Class.new(Temporalio::Activity::Definition) do
      def execute
        Rails.application.executor.active?
      end
    end)
    stub_const("ExecutorCheckWorkflow", Class.new(Temporalio::Workflow::Definition) do
      def execute
        Temporalio::Workflow.execute_activity(ExecutorCheckActivity, start_to_close_timeout: 10)
      end
    end)
    stub_const("TemporalWorker::WORKFLOWS", [ExecutorCheckWorkflow])
    stub_const("TemporalWorker::ACTIVITIES", [ExecutorCheckActivity])

    expect(run_workflow(ExecutorCheckWorkflow)).to be(true)
  end

  describe "activity concurrency" do
    subject(:slots) do
      workers = TemporalWorker.new(client: @env.client, task_queue: "test").build
      workers.to_h { [_1.options.task_queue, _1.options.tuner.activity_slot_supplier.slots] }
    end

    let(:pool_size) { 10 }
    let(:env) { {} }

    before do
      allow(ActiveRecord::Base.connection_pool).to receive(:size).and_return(pool_size)
      allow(GlobalConfig).to receive(:get).and_call_original
      env.each { |name, value| allow(GlobalConfig).to receive(:get).with(name, "1").and_return(value) }
    end

    it "gives each queue one slot by default" do
      expect(slots).to eq("test" => 1, "post-blast-audiences" => 1, "post-blasts" => 1)
    end

    context "with a chunk budget set for the deployment" do
      let(:env) { { "TEMPORAL_POST_BLAST_SLOTS" => "3" } }

      it { is_expected.to eq("test" => 1, "post-blast-audiences" => 1, "post-blasts" => 3) }
    end

    context "when the slots leave no spare connection in the pool" do
      let(:pool_size) { 5 }
      let(:env) { { "TEMPORAL_POST_BLAST_SLOTS" => "3" } }

      it "refuses to start" do
        expect { slots }.to raise_error(ArgumentError, /need a database pool of at least 6, not 5/)
      end
    end

    context "with a queue given no slot" do
      let(:env) { { "TEMPORAL_POST_BLAST_AUDIENCE_SLOTS" => "0" } }

      it "refuses to start" do
        expect { slots }.to raise_error(ArgumentError, /TEMPORAL_POST_BLAST_AUDIENCE_SLOTS must be at least 1/)
      end
    end
  end

  describe ".start" do
    let(:worker) { instance_double(TemporalWorker, run: nil) }

    before do
      allow(TemporalWorker).to receive(:new).and_return(worker)
      allow(TemporalClient).to receive(:wait_for_server)
      allow(TemporalClient).to receive(:register_namespace)
    end

    it "registers the namespace before running when TEMPORAL_REGISTER_NAMESPACE is set" do
      allow(GlobalConfig).to receive(:get).and_call_original
      allow(GlobalConfig).to receive(:get).with("TEMPORAL_REGISTER_NAMESPACE").and_return("true")

      TemporalWorker.start

      expect(TemporalClient).to have_received(:wait_for_server).ordered
      expect(TemporalClient).to have_received(:register_namespace).ordered
      expect(worker).to have_received(:run)
    end

    it "leaves the namespace alone otherwise" do
      TemporalWorker.start

      expect(TemporalClient).not_to have_received(:register_namespace)
      expect(worker).to have_received(:run)
    end
  end
end
