# frozen_string_literal: true

require "spec_helper"

describe PostBlastSender do
  let(:seller) { create(:named_user) }
  let(:blast) { create(:blast, :just_requested, post: create(:audience_post, :published, seller:)) }
  let(:client) { instance_double(Temporalio::Client) }

  before { allow(TemporalClient).to receive(:instance).and_return(client) }
  after { Feature.deactivate_user(:temporal_post_blasts, seller) }

  def rpc_error(code) = Temporalio::Error::RPCError.new("rpc failed", code:, raw_grpc_status: nil)

  describe ".start" do
    it "sends on Sidekiq for a seller without :temporal_post_blasts, without calling Temporal" do
      expect(client).not_to receive(:start_workflow)

      described_class.start(blast)

      expect(SendPostBlastEmailsJob).to have_enqueued_sidekiq_job(blast.id)
      expect(blast.reload.sender).to eq(PostEmailBlast::SIDEKIQ)
    end

    it "enqueues inside the caller's transaction, giving the claim back when the enqueue fails" do
      allow(SendPostBlastEmailsJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

      expect { described_class.start(blast) }.to raise_error(RedisClient::CannotConnectError)
      expect(blast.reload.sender).to be_nil
    end

    context "for a seller with :temporal_post_blasts" do
      before { Feature.activate_user(:temporal_post_blasts, seller) }

      it "starts the blast's workflow and leaves the claim to it" do
        allow(client).to receive(:start_workflow)

        described_class.start(blast)

        expect(client).to have_received(:start_workflow).with(
          SendPostBlastWorkflow, blast.id,
          hash_including(id: SendPostBlastWorkflow.workflow_id(blast.id), task_queue: TemporalClient.task_queue,
                         memo: { "seller_id" => seller.id, "post_id" => blast.post_id })
        )
        expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
        expect(blast.reload.sender).to be_nil
      end

      it "sends on Sidekiq when Temporal refuses the start, and skips Temporal for the next blast" do
        allow(client).to receive(:start_workflow).and_raise(rpc_error(Temporalio::Error::RPCError::Code::UNAVAILABLE))

        described_class.start(blast)
        next_blast = create(:blast, :just_requested, post: blast.post)
        described_class.start(next_blast)

        expect(client).to have_received(:start_workflow).once
        expect(SendPostBlastEmailsJob.jobs.map { _1["args"] }).to eq([[blast.id], [next_blast.id]])
        expect([blast.reload.sender, next_blast.reload.sender]).to eq([PostEmailBlast::SIDEKIQ] * 2)
      ensure
        $redis.del(RedisKey.temporal_down)
      end

      it "sends on Sidekiq when Temporal doesn't answer in time" do
        stub_const("#{described_class}::START_TIMEOUT", 0.1.seconds)
        allow(client).to receive(:start_workflow) { sleep 1 }

        described_class.start(blast)

        expect(SendPostBlastEmailsJob).to have_enqueued_sidekiq_job(blast.id)
        expect(blast.reload.sender).to eq(PostEmailBlast::SIDEKIQ)
      ensure
        $redis.del(RedisKey.temporal_down)
      end

      it "leaves the blast to a workflow that claimed it before its start call timed out" do
        allow(client).to receive(:start_workflow) do
          PostEmailBlast.claim_sender(blast.id, PostEmailBlast::TEMPORAL)
          raise rpc_error(Temporalio::Error::RPCError::Code::DEADLINE_EXCEEDED)
        end

        described_class.start(blast)

        expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
        expect(blast.reload.sender).to eq(PostEmailBlast::TEMPORAL)
      ensure
        $redis.del(RedisKey.temporal_down)
      end

      it "waits for the transaction that created the blast to commit" do
        allow(client).to receive(:start_workflow)

        ActiveRecord::Base.transaction do
          described_class.start(blast)
          expect(client).not_to have_received(:start_workflow)
        end

        expect(client).to have_received(:start_workflow).once
      end
    end
  end

  describe ".resume" do
    it "sends on Sidekiq a blast that recorded no sender" do
      described_class.resume(blast)

      expect(SendPostBlastEmailsJob).to have_enqueued_sidekiq_job(blast.id)
      expect(blast.reload.sender).to eq(PostEmailBlast::SIDEKIQ)
    end

    it "wakes the workflow of a blast Temporal sends, starting a new run if the last one failed" do
      blast.update!(sender: PostEmailBlast::TEMPORAL)
      allow(client).to receive(:signal_with_start_workflow)

      described_class.resume(blast)

      expect(client).to have_received(:signal_with_start_workflow).with(
        :wake,
        start_workflow_operation: having_attributes(
          options: having_attributes(id: SendPostBlastWorkflow.workflow_id(blast.id), id_reuse_policy: Temporalio::WorkflowIDReusePolicy::ALLOW_DUPLICATE_FAILED_ONLY)
        ),
        rpc_options: an_instance_of(Temporalio::Client::RPCOptions)
      )
      expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
    end

    it "raises when Temporal is down instead of moving the blast to Sidekiq" do
      blast.update!(sender: PostEmailBlast::TEMPORAL)
      allow(client).to receive(:signal_with_start_workflow).and_raise(rpc_error(Temporalio::Error::RPCError::Code::UNAVAILABLE))

      expect { described_class.resume(blast) }.to raise_error(TemporalClient::Unavailable)
      expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
    end
  end

  describe ".workflow_running?" do
    let(:handle) { instance_double(Temporalio::Client::WorkflowHandle) }

    before { allow(client).to receive(:workflow_handle).with(SendPostBlastWorkflow.workflow_id(blast.id)).and_return(handle) }

    it "reads the workflow's status" do
      allow(handle).to receive(:describe).and_return(
        instance_double(Temporalio::Client::WorkflowExecution::Description, status: Temporalio::Client::WorkflowExecutionStatus::RUNNING)
      )

      expect(described_class.workflow_running?(blast.id)).to be(true)
    end

    it "is false for a blast that never had a workflow" do
      allow(handle).to receive(:describe).and_raise(rpc_error(Temporalio::Error::RPCError::Code::NOT_FOUND))

      expect(described_class.workflow_running?(blast.id)).to be(false)
    end
  end
end
