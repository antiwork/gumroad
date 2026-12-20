# frozen_string_literal: true

require "sidekiq/capsule"

module SidekiqCapsuleHelpers
  def sidekiq_config_for(queues, concurrency: 10)
    # Sidekiq::Config shares DEFAULTS' lifecycle_events arrays, so a startup hook would leak into later examples.
    Sidekiq::Config.new(lifecycle_events: Sidekiq::Config::DEFAULTS[:lifecycle_events].transform_values { [] }).tap do |config|
      config.queues = queues
      config.default_capsule.concurrency = concurrency
    end
  end

  # The queues docker/web/sidekiq_worker.sh gives the long-running workers (:long) or every other one (:main).
  def sidekiq_worker_script_queues(process)
    script = Rails.root.join("docker/web/sidekiq_worker.sh").read
    section = process == :long ? script[/if \[ "\$1" = "long" \]; then(.*?)\n\s*else/m, 1] : script[/\n\s*else(.*?)\n\s*fi/m, 1]
    section.scan(/-q (\S+)/).flatten
  end
end
