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

  describe ".wait_for_server" do
    it "retries with doubling delays until the server accepts the connection" do
      client = instance_double(Temporalio::Client)
      attempts = 0
      allow(described_class).to receive(:instance) do
        attempts += 1
        raise "connection refused" if attempts < 3
        client
      end
      allow(described_class).to receive(:sleep)

      expect(described_class.wait_for_server).to eq(client)
      expect(described_class).to have_received(:sleep).with(1).ordered
      expect(described_class).to have_received(:sleep).with(2).ordered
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
