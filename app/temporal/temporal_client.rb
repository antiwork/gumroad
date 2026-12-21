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
      return @instance if @instance

      address = GlobalConfig.get("TEMPORAL_ADDRESS", "localhost:7233")
      # The SDK prepends the scheme, so a URL makes it try to resolve "http" as a host.
      raise ArgumentError, "TEMPORAL_ADDRESS must be a host and port" if address.include?("://")

      @instance = Temporalio::Client.connect(address, GlobalConfig.get("TEMPORAL_NAMESPACE", "gumroad"), logger: Rails.logger)
    end
  end

  class Unavailable < StandardError; end
  # No answer in time: the server may still have acted on the request.
  class TimedOut < Unavailable; end
  # What a call can raise for a server-side reason; callers that must not fail on Temporal rescue these.
  ERRORS = [Unavailable, Temporalio::Error].freeze

  # The RPC timeout doesn't cover connecting: a first call to an unreachable server waits on TCP,
  # 75 seconds on a dropped route. A caller that can't wait that long goes through here.
  def self.call(timeout:)
    thread = Thread.new { yield instance }
    thread.report_on_exception = false
    unless thread.join(timeout.to_f)
      thread.kill
      raise TimedOut, "no answer within #{timeout.to_f}s"
    end

    thread.value
  rescue Temporalio::Internal::Bridge::Error => e
    raise Unavailable, e.message
  rescue Temporalio::Error::RPCError => e
    raise TimedOut, e.message if e.code == Temporalio::Error::RPCError::Code::DEADLINE_EXCEEDED
    raise unless e.code == Temporalio::Error::RPCError::Code::UNAVAILABLE

    raise Unavailable, e.message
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
    rescue Temporalio::Internal::Bridge::Error => e
      # The SDK uses the same exception for transport failures and invalid configuration.
      raise unless e.message.start_with?("Failed client connect: Server connection error:")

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
