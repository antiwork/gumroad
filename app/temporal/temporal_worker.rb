# frozen_string_literal: true

require "temporalio/worker"

class TemporalWorker
  WORKFLOWS = [PingWorkflow, SendPostBlastWorkflow].freeze
  ACTIVITIES = [PingActivity].freeze
  BLAST_ACTIVITIES = [LoadPostBlastAudienceActivity, AdmitPostBlastActivity, SendPostBlastChunkActivity, FinishPostBlastActivity].freeze

  # Nomad's kill_timeout for the worker job has to stay above this.
  GRACEFUL_SHUTDOWN_PERIOD = 25.seconds

  def self.start
    TemporalClient.wait_for_server
    TemporalClient.register_namespace if GlobalConfig.get("TEMPORAL_REGISTER_NAMESPACE") == "true"
    new.run
  end

  def initialize(client: TemporalClient.instance, task_queue: TemporalClient.task_queue, blast_task_queue: SendPostBlastWorkflow::TASK_QUEUE)
    @client = client
    @task_queue = task_queue
    @blast_task_queue = blast_task_queue
  end

  def run
    Temporalio::Worker.run_all(*build, shutdown_signals: %w[SIGINT SIGTERM])
  end

  # Every activity slot holds a database connection, so the process's slots add up to its pool. The
  # default queue keeps one, so a ping never waits behind blast chunks; the chunks get the rest.
  def build
    blast_slots = activity_slots - 1
    raise ArgumentError, "a Temporal worker needs a database pool of at least 2" unless blast_slots.positive?

    [
      worker(@task_queue, workflows: WORKFLOWS, activities: ACTIVITIES, activity_slots: 1),
      worker(@blast_task_queue, workflows: [], activities: BLAST_ACTIVITIES, activity_slots: blast_slots),
    ]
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

  private
    def worker(task_queue, workflows:, activities:, activity_slots:)
      Temporalio::Worker.new(
        client: @client,
        task_queue:,
        workflows:,
        activities:,
        interceptors: [RailsExecutorInterceptor.new],
        tuner: Temporalio::Worker::Tuner.create_fixed(activity_slots:),
        graceful_shutdown_period: GRACEFUL_SHUTDOWN_PERIOD.to_i
      )
    end

    # Staging raises the pool to at least 10, even for a preview that requests two connections.
    def activity_slots
      pool_size = ActiveRecord::Base.connection_pool.size
      requested_size = ENV["DB_POOL_SIZE"].to_i
      requested_size.positive? ? [pool_size, requested_size].min : pool_size
    end
end
