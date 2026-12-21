# frozen_string_literal: true

## Will check replicas for lag every second, and sleep for a few seconds if they are.
#
# Typical usage:
#   Model.find_each do |record|
#     ReplicaLagWatcher.watch
#     record.update!(field: new_value)
#   end
# Try to not update/delete more than ~1000 rows at once between checks,
# otherwise the check will happen too late to prevent a large lag.
# Example:
#   Model.in_batches do |relation| # default batch size is 1_000
#     ReplicaLagWatcher.watch
#     relation.update_all(field: new_value)
#   end
class ReplicaLagWatcher
  DEFAULT_OPTIONS = {
    check_every: 1, # prevents from spamming the replicas with queries checking their lag
    sleep: 1, # duration of sleep when lagging
    max_lag_allowed: 1, # if lag (always an integer) is superior to this, we will sleep
    silence: false # outputs which replica is lagging, by how much, and how long we're sleeping for
  }.freeze

  class << self
    def watch(options = nil)
      # skip if there are no replicas to monitor
      return if REPLICAS_HOSTS.empty?

      options = options.nil? ? DEFAULT_OPTIONS : DEFAULT_OPTIONS.merge(options)
      # The deadline bounds polling and sleeps; connection and query timeouts remain separate.
      deadline = options[:deadline]
      return if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      connect_to_replicas

      while (!deadline || Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline) && lagging?(options)
        sleep_duration = options.fetch(:sleep)
        if deadline
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0
          sleep_duration = [sleep_duration, remaining].min
        end
        puts("sleeping #{sleep_duration} #{"second".pluralize(sleep_duration)}") unless options[:silence]
        sleep sleep_duration
      end
    end

    def lagging?(options)
      return unless check_for_lag?(options.fetch(:check_every))

      self.last_checked_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      connections.each do |connection|
        lag = replica_lag(connection)
        if lag > options.fetch(:max_lag_allowed)
          puts("#{connection.query_options[:host]} lag = #{lag} #{"second".pluralize(lag)}") unless options[:silence]
          return true
        end
      end

      false
    end

    # One check on its own connections, closed afterwards, for callers that wait in their own loop. The
    # timeouts keep an unresponsive replica from hanging the caller; it raises instead.
    def lagging_beyond?(seconds, timeout: 2)
      return false if REPLICAS_HOSTS.empty?

      clients = []
      REPLICAS_HOSTS.any? do |host|
        clients << replica_client(host, connect_timeout: timeout, read_timeout: timeout, write_timeout: timeout)
        replica_lag(clients.last) > seconds
      end
    ensure
      clients&.each(&:close)
    end

    def replica_lag(connection)
      # MySQL 8.4 removed SHOW SLAVE STATUS; the REPLICA form and its *_Source columns exist from 8.0.22.
      status = connection.query("SHOW REPLICA STATUS").to_a[0]
      if status.nil?
        raise("#{connection.query_options[:host]} is in REPLICAS_HOSTS but is not replicating — it is likely the primary. " \
              "This happens when the process boots with DATABASE_HOST set to a read replica (e.g. the read-only console): " \
              "the replica is subtracted from REPLICAS_HOSTS, leaving the primary in the list. " \
              "Run ReplicaLagWatcher from a process connected to the primary.")
      end
      lag = status["Seconds_Behind_Source"]
      raise("#{connection.query_options[:host]} lag = null. Is this replica available and replicating?") if lag.nil?

      lag
    end

    def check_for_lag?(check_every)
      # check lag if this is the first time we run this
      return true if last_checked_at.nil?
      # check if grace period has expired
      (last_checked_at + check_every) <= Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def connect_to_replicas
      # skip if we're already connected to replicas
      return unless connections.nil?

      self.connections = REPLICAS_HOSTS.map { replica_client(_1) }
    end

    def replica_client(host, **options)
      common_options = ActiveRecord::Base.connection_db_config.configuration_hash.slice(:username, :password, :database)
      Mysql2::Client.new(**common_options, **options, host:)
    end

    [:connections, :last_checked_at].each do |accessor_name|
      define_method(accessor_name) do
        Thread.current["#{name}.#{accessor_name}"]
      end
      define_method("#{accessor_name}=") do |new_value|
        Thread.current["#{name}.#{accessor_name}"] = new_value
      end
    end
  end
end
