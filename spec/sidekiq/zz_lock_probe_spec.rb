# frozen_string_literal: true

require "spec_helper"

class LockProbeJob
  include Sidekiq::Job
  sidekiq_options queue: :default, lock: :until_executed
  cattr_accessor :runs
  self.runs = []

  def perform(subscription_id, ignore = nil)
    self.class.runs << [subscription_id, ignore]
    # same shape as Subscription#schedule_charge, called from inside perform
    LockProbeJob.perform_at(1.hour.from_now, subscription_id)
  end
end

describe "sidekiq-unique-jobs until_executed self-reschedule" do
  around do |example|
    SidekiqUniqueJobs.use_config(enabled: true) do
      Sidekiq::Testing.server_middleware { |chain| chain.add SidekiqUniqueJobs::Middleware::Server }
      example.run
    ensure
      Sidekiq::Testing.server_middleware { |chain| chain.remove SidekiqUniqueJobs::Middleware::Server }
    end
  end

  after { Sidekiq.redis { |redis| redis.scan("MATCH", "uniquejobs*") { redis.del(_1) } } }

  before { LockProbeJob.runs = []; LockProbeJob.clear }

  def process(job)
    Sidekiq::Queues.delete_for(job["jid"], job["queue"], LockProbeJob.to_s)
    LockProbeJob.process_job(job)
  end

  it "drops a retry scheduled with the same args from inside perform" do
    expect(LockProbeJob.perform_async(42)).not_to be_nil
    job = LockProbeJob.jobs.first
    before_count = LockProbeJob.jobs.size
    process(job)
    puts "runs=#{LockProbeJob.runs.inspect} queued_after=#{LockProbeJob.jobs.size - before_count}"
  end

  it "lets a retry through when the running job had different args" do
    LockProbeJob.perform_async(43, true)
    job = LockProbeJob.jobs.first
    before_count = LockProbeJob.jobs.size
    process(job)
    puts "runs=#{LockProbeJob.runs.inspect} queued_after=#{LockProbeJob.jobs.size - before_count}"
  end
end
