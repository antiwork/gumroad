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
    workers = TemporalWorker.new(client: @env.client, task_queue:, blast_task_queue: "test-blasts-#{SecureRandom.uuid}").build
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
      workers = TemporalWorker.new(client: @env.client, task_queue: "test", blast_task_queue: "test-blasts").build
      workers.to_h { [_1.options.task_queue, _1.options.tuner.activity_slot_supplier.slots] }
    end

    before do
      allow(ActiveRecord::Base.connection_pool).to receive(:size).and_return(10)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("DB_POOL_SIZE").and_return(requested_size)
    end

    context "when staging raises the pool above the requested size" do
      let(:requested_size) { "2" }

      it { is_expected.to eq("test" => 1, "test-blasts" => 1) }
    end

    context "when the request exceeds the pool size" do
      let(:requested_size) { "20" }

      it { is_expected.to eq("test" => 1, "test-blasts" => 9) }
    end

    context "without a requested size" do
      let(:requested_size) { nil }

      it { is_expected.to eq("test" => 1, "test-blasts" => 9) }
    end

    context "with a single connection" do
      let(:requested_size) { "1" }

      it "refuses to start, since the blast queue would get no slot" do
        expect { slots }.to raise_error(ArgumentError, /at least 2/)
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
