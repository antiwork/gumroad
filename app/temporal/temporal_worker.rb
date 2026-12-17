# frozen_string_literal: true

require "temporalio/worker"

class TemporalWorker
  WORKFLOWS = [PingWorkflow].freeze
  ACTIVITIES = [PingActivity].freeze

  # Nomad's kill_timeout for the worker job has to stay above this.
  GRACEFUL_SHUTDOWN_PERIOD = 25.seconds

  def self.start
    TemporalClient.wait_for_server
    TemporalClient.register_namespace if GlobalConfig.get("TEMPORAL_REGISTER_NAMESPACE") == "true"
    new.run
  end

  def initialize(client: TemporalClient.instance, task_queue: TemporalClient.task_queue)
    @client = client
    @task_queue = task_queue
  end

  def run
    build.run(shutdown_signals: %w[SIGINT SIGTERM])
  end

  def build
    # Staging raises the pool to at least 10, even for a preview that requests two connections.
    pool_size = ActiveRecord::Base.connection_pool.size
    requested_size = ENV["DB_POOL_SIZE"].to_i
    activity_slots = requested_size.positive? ? [pool_size, requested_size].min : pool_size

    Temporalio::Worker.new(
      client: @client,
      task_queue: @task_queue,
      workflows: WORKFLOWS,
      activities: ACTIVITIES,
      interceptors: [RailsExecutorInterceptor.new],
      tuner: Temporalio::Worker::Tuner.create_fixed(activity_slots:),
      graceful_shutdown_period: GRACEFUL_SHUTDOWN_PERIOD.to_i
    )
  end

  # Activities run on SDK-owned threads. The executor returns their database
  # connections to the pool and resets per-unit state such as CurrentAttributes.
  class RailsExecutorInterceptor
    include Temporalio::Worker::Interceptor::Activity

    def intercept_activity(next_interceptor)
      Inbound.new(next_interceptor)
    end

    class Inbound < Temporalio::Worker::Interceptor::Activity::Inbound
      def execute(input)
        Rails.application.executor.wrap { super }
      end
    end
  end
end
