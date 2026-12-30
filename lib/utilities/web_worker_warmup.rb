# frozen_string_literal: true

# Loads every model's columns and attribute methods once, in Puma's master process.
#
# Rails does this on a model's first use. Left to the workers, each one repeats it for every
# model, in the middle of its first requests, so an instance that has just joined the load
# balancer answers slowly. The workers are forked from the master and get the loaded classes
# for free.
class WebWorkerWarmup
  class << self
    # A failure only means slow first requests, so it must never stop the boot.
    def run
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      # table_exists? first: mysql_missing_table_handler.rb sleeps when a table is missing.
      models = ActiveRecord::Base.descendants.reject(&:abstract_class?).select(&:table_exists?)
      models.each(&:define_attribute_methods)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
      log("event=done models=#{models.size} seconds=#{elapsed.round(2)}")
    rescue StandardError => e
      log("event=failed error=#{e.class} message=#{e.message.inspect}")
      ErrorNotifier.notify(e)
    ensure
      # The workers open their own connections; the master needs none.
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
    end

    private
      def log(message)
        $stdout.syswrite("web_worker_warmup #{message}\n")
      end
  end
end
