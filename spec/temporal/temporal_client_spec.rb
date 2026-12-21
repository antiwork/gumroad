# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"

describe TemporalClient do
  describe ".ping" do
    it "sets a workflow deadline even if no worker polls the queue" do
      client = instance_double(Temporalio::Client)
      allow(described_class).to receive(:instance).and_return(client)

      expect(client).to receive(:execute_workflow).with(
        PingWorkflow, id: start_with("ping-"), task_queue: described_class.task_queue, execution_timeout: 60
      )
      described_class.ping
    end
  end

  describe ".call" do
    let(:client) { instance_double(Temporalio::Client) }

    before { allow(described_class).to receive(:instance).and_return(client) }

    it "returns what the block returns" do
      expect(described_class.call(timeout: 1) { |c| c.equal?(client) }).to be(true)
    end

    it "gives up when the server doesn't answer in time, which the RPC timeout can't do while connecting" do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      expect { described_class.call(timeout: 0.1) { sleep 2 } }.to raise_error(described_class::TimedOut)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
    end

    it "reports a failed connection or an unavailable server as unavailable" do
      unavailable = Temporalio::Error::RPCError.new("down", code: Temporalio::Error::RPCError::Code::UNAVAILABLE, raw_grpc_status: nil)

      expect { described_class.call(timeout: 1) { raise Temporalio::Internal::Bridge::Error, "Failed client connect" } }.to raise_error(described_class::Unavailable)
      expect { described_class.call(timeout: 1) { raise unavailable } }.to raise_error(described_class::Unavailable) { expect(_1).not_to be_a(described_class::TimedOut) }
    end

    it "reports a call that ran out of time as timed out, since the server may still have acted on it" do
      deadline = Temporalio::Error::RPCError.new("deadline", code: Temporalio::Error::RPCError::Code::DEADLINE_EXCEEDED, raw_grpc_status: nil)

      expect { described_class.call(timeout: 1) { raise deadline } }.to raise_error(described_class::TimedOut)
    end

    it "lets other server errors through" do
      not_found = Temporalio::Error::RPCError.new("gone", code: Temporalio::Error::RPCError::Code::NOT_FOUND, raw_grpc_status: nil)

      expect { described_class.call(timeout: 1) { raise not_found } }.to raise_error(not_found)
    end
  end

  describe ".wait_for_server" do
    it "retries with doubling delays until the server accepts the connection" do
      client = instance_double(Temporalio::Client)
      allow(described_class).to receive(:sleep)

      attempts = 0
      allow(described_class).to receive(:instance) do
        attempts += 1
        # Port zero has no listener. Use the SDK's real error to catch changes to its message.
        Temporalio::Client.connect("127.0.0.1:0", "test") if attempts < 3
        client
      end

      expect(described_class.wait_for_server).to eq(client)
      expect(described_class).to have_received(:sleep).with(1).ordered
      expect(described_class).to have_received(:sleep).with(2).ordered
    end

    it "fails immediately when the SDK cannot parse the address" do
      allow(GlobalConfig).to receive(:get).and_call_original
      allow(GlobalConfig).to receive(:get).with("TEMPORAL_ADDRESS", anything).and_return("localhost:invalid")
      expect(described_class).not_to receive(:sleep)

      expect { described_class.wait_for_server }.to raise_error(Temporalio::Internal::Bridge::Error, /parsing host/)
    end

    it "rejects a URL before the SDK treats the scheme as a hostname" do
      allow(GlobalConfig).to receive(:get).and_call_original
      allow(GlobalConfig).to receive(:get).with("TEMPORAL_ADDRESS", anything).and_return("http://localhost:7233")
      expect(described_class).not_to receive(:sleep)

      expect { described_class.wait_for_server }.to raise_error(ArgumentError, /TEMPORAL_ADDRESS/)
    end
  end

  describe ".register_namespace" do
    it "creates the client's namespace with a short retention, and leaves an existing one alone" do
      Temporalio::Testing::WorkflowEnvironment.start_local do |env|
        namespace = "preview-#{SecureRandom.hex(4)}"
        allow(described_class).to receive(:instance).and_return(Temporalio::Client.new(connection: env.client.connection, namespace:))

        2.times { described_class.register_namespace }

        description = env.client.workflow_service.describe_namespace(
          Temporalio::Api::WorkflowService::V1::DescribeNamespaceRequest.new(namespace:)
        )
        expect(description.config.workflow_execution_retention_ttl.seconds).to eq(TemporalClient::REGISTERED_NAMESPACE_RETENTION.to_i)
      end
    end
  end
end
