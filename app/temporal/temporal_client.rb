# frozen_string_literal: true

require "temporalio/client"

module TemporalClient
  MUTEX = Mutex.new
  private_constant :MUTEX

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
end
