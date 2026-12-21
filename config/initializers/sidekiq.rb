# frozen_string_literal: true

# `sidekiq-pro` is now only autoloaded in staging/production due to the Gemfile
# group. This ensures `sidekiq-pro` is correctly loaded in all environments
# when available.
begin
  require "sidekiq-pro"
rescue LoadError
  warn "sidekiq-pro is not installed"
end

# Gives QUEUE its own CONCURRENCY threads in each worker process that works HOST_QUEUE.
module SidekiqCapsule
  def configure(config, pool_size: ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).filter_map(&:max_connections).min)
    return unless config.queues.include?(self::HOST_QUEUE)

    # Reserve one connection for work outside the job threads.
    available = pool_size.to_i - config.total_concurrency - 1
    concurrency = [self::CONCURRENCY, available].min
    if concurrency < 1
      if self::HOST_QUEUE == "long"
        config.on(:startup) { ErrorNotifier.notify("No free database connections for the #{self::QUEUE} capsule, so nothing processes #{self::QUEUE}. Raise DB_POOL_SIZE.") }
        return
      end

      # Producers can deploy before the larger pool. Keep a consumer for each
      # mail queue without letting every main thread send blast slices.
      config.on(:startup) { ErrorNotifier.notify("Sharing the main worker budget with #{self::QUEUE}. Raise DB_POOL_SIZE.") }
      config.concurrency = [config.concurrency + available, 1].max
      if config.concurrency == 1
        # With strict priority, a busy main queue could starve both mail queues.
        weights = config.default_capsule.weights.merge(self::QUEUE => 1)
        config.queues = weights.map { |queue, weight| [queue, [weight, 1].max] }
        return
      end

      config.concurrency -= 1
      concurrency = 1
    end

    config.capsule(self::QUEUE) do |capsule|
      capsule.concurrency = concurrency
      capsule.queues = [self::QUEUE]
    end
  end
end

# Partner imports run on their own threads inside the `long` process, so a migration wave cannot
# hold back the buyer-facing PDF stamping that shares the `long` queue's nodes. Each import holds
# its thread for hours and moves up to gigabytes, so the thread count also caps the node's load.
module PartnerImportCapsule
  extend SidekiqCapsule
  HOST_QUEUE = "long"
  QUEUE = "partner_import"
  CONCURRENCY = 3
end

# One slice per process, so scaling the fleet out for any backlog no longer widens a blast past
# what the primary database's read IOPS can take (gumroad-private#6315). The bound is CONCURRENCY
# times the processes at the worker ASG's maximum, so raising either raises it.
module PostBlastCapsule
  extend SidekiqCapsule
  HOST_QUEUE = "default"
  QUEUE = "post_blasts"
  CONCURRENCY = 1
end

# Callbacks arrive in huge bursts after a large blast. On threads of their own they drain without
# holding back `low`, and gumroad-private's update_stats.sh scales on them separately.
module EmailEventCapsule
  extend SidekiqCapsule
  HOST_QUEUE = "default"
  QUEUE = "email_events"
  CONCURRENCY = 3
end

Sidekiq.configure_server do |config|
  config.redis = { url: "redis://#{ENV["SIDEKIQ_REDIS_HOST"]}" }

  if defined?(Sidekiq::Pro)
    # https://github.com/mperham/sidekiq/wiki/Reliability#using-super_fetch
    config.super_fetch!

    # https://github.com/mperham/sidekiq/wiki/Reliability#scheduler
    config.reliable_scheduler!
  end

  config.client_middleware do |chain|
    chain.add SidekiqUniqueJobs::Middleware::Client
  end

  config.server_middleware do |chain|
    chain.add SidekiqUniqueJobs::Middleware::Server
  end

  # The number of jobs that are stored after retries are exhausted.
  config[:dead_max_jobs] = 20_000_000

  # SidekiqUtility drains every process on an instance by this label.
  config[:labels] << "instance:#{ENV["EC2_INSTANCE_ID"]}" if ENV["EC2_INSTANCE_ID"].present?

  SidekiqUniqueJobs::Server.configure(config)

  PartnerImportCapsule.configure(config)
  # Reserve the single blast thread before sizing the callback pool.
  PostBlastCapsule.configure(config)
  EmailEventCapsule.configure(config)
end

Sidekiq.configure_client do |config|
  config.redis = { url: "redis://#{ENV["SIDEKIQ_REDIS_HOST"]}" }

  config.client_middleware do |chain|
    chain.add SidekiqUniqueJobs::Middleware::Client
  end
end

SidekiqUniqueJobs.configure do |config|
  config.enabled = !Rails.env.test?
end

# https://github.com/mperham/sidekiq/wiki/Pro-Reliability-Client
Sidekiq::Client.reliable_push! if defined?(Sidekiq::Pro) && !Rails.env.test?

# Store exception backtrace
# https://github.com/mperham/sidekiq/wiki/Error-Handling#backtrace-logging
Sidekiq.default_job_options = { "backtrace" => true, "retry" => 25 }
