# frozen_string_literal: true

require "temporalio/worker"

class TemporalWorker
  WORKFLOWS = [PingWorkflow, SendPostBlastWorkflow].freeze
  ACTIVITIES = [PingActivity, AdmitPostBlastActivity, FinishPostBlastActivity].freeze
  AUDIENCE_ACTIVITIES = [LoadPostBlastAudienceActivity].freeze
  CHUNK_ACTIVITIES = [SendPostBlastChunkActivity].freeze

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
    Temporalio::Worker.run_all(*build, shutdown_signals: %w[SIGINT SIGTERM])
  end

  # TEMPORAL_POST_BLAST_SLOTS across every worker process is the primary database's budget for blast
  # sends, so it's set per deployment rather than derived from the pool. Every slot can hold a
  # connection, so the slots plus a spare have to fit the pool, as database.yml asks.
  def build
    default_slots = slot_count("TEMPORAL_ACTIVITY_SLOTS")
    audience_slots = slot_count("TEMPORAL_POST_BLAST_AUDIENCE_SLOTS")
    chunk_slots = slot_count("TEMPORAL_POST_BLAST_SLOTS")
    needed = default_slots + audience_slots + chunk_slots + 1
    pool_size = ActiveRecord::Base.connection_pool.size
    raise ArgumentError, "Temporal activity slots need a database pool of at least #{needed}, not #{pool_size}" if needed > pool_size

    [
      worker(@task_queue, workflows: WORKFLOWS, activities: ACTIVITIES, activity_slots: default_slots),
      worker(SendPostBlastWorkflow::AUDIENCE_TASK_QUEUE, workflows: [], activities: AUDIENCE_ACTIVITIES, activity_slots: audience_slots),
      worker(SendPostBlastWorkflow::CHUNK_TASK_QUEUE, workflows: [], activities: CHUNK_ACTIVITIES, activity_slots: chunk_slots),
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

    def slot_count(name)
      count = Integer(GlobalConfig.get(name, "1"))
      raise ArgumentError, "#{name} must be at least 1, not #{count}" unless count.positive?

      count
    end
end
