# frozen_string_literal: true

require "temporalio/client"

module TemporalClient
  MUTEX = Mutex.new
  private_constant :MUTEX

  MAX_CONNECT_RETRY_DELAY = 1.minute
  REGISTERED_NAMESPACE_RETENTION = 3.days
  PING_TIMEOUT = 1.minute

  # Built on first use, not at boot, so no forked Puma worker inherits the SDK's runtime threads.
  def self.instance
    MUTEX.synchronize do
      @instance ||= Temporalio::Client.connect(
        GlobalConfig.get("TEMPORAL_ADDRESS", "localhost:7233"),
        GlobalConfig.get("TEMPORAL_NAMESPACE", "gumroad"),
        logger: Rails.logger
      )
    end
  end

  def self.task_queue
    GlobalConfig.get("TEMPORAL_TASK_QUEUE", "gumroad")
  end

  def self.ping
    instance.execute_workflow(PingWorkflow, id: "ping-#{SecureRandom.uuid}", task_queue:, execution_timeout: PING_TIMEOUT.to_i)
  end

  # Retrying here is cheaper than exiting: a restarted worker boots Rails again.
  # Once connected, the SDK rides out server restarts by itself.
  def self.wait_for_server
    delay = 1
    begin
      instance
    rescue StandardError => e
      Rails.logger.warn("Temporal server unreachable, retrying in #{delay}s: #{e.message}")
      sleep delay
      delay = [delay * 2, MAX_CONNECT_RETRY_DELAY.to_i].min
      retry
    end
  end

  # Each preview app's worker creates its own namespace; the preview reaper deletes it.
  def self.register_namespace
    instance.workflow_service.register_namespace(
      Temporalio::Api::WorkflowService::V1::RegisterNamespaceRequest.new(
        namespace: instance.namespace,
        workflow_execution_retention_period: Google::Protobuf::Duration.new(seconds: REGISTERED_NAMESPACE_RETENTION.to_i)
      )
    )
  rescue Temporalio::Error::RPCError => e
    raise unless e.code == Temporalio::Error::RPCError::Code::ALREADY_EXISTS
  end
end
