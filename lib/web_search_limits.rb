# frozen_string_literal: true

require "faraday"

# Limits how long one page load can wait for Elasticsearch. A page makes many searches in
# sequence, so a timeout per search is not enough: when the cluster stalls, searches of a few
# seconds each add up and hold the web thread, and pages that never search wait for a thread.
#
# The limit applies only inside `Current.web_search_seconds_left`, which LimitsSearchTime sets
# for GET requests. Sidekiq, consoles and writes keep the client's own timeout and retries.
module WebSearchLimits
  BUDGET_SECONDS = 10
  SEARCH_TIMEOUT_SECONDS = 5
  # A search started with almost no budget left still gets a fair chance to answer.
  MINIMUM_TIMEOUT_SECONDS = 1
  # Faster searches do not use the budget. A large storefront makes more than 100 quick searches
  # to build its cache, and must be able to finish on a healthy cluster.
  SLOW_SEARCH_SECONDS = 1
  MAX_RETRIES = 1

  # "/" too: before its first request a client asks the server for its version.
  LIMITED_PATH = %r{\A/?\z|(\A|/)_(search|count)\z}

  # A timeout, so code that already handles a slow Elasticsearch handles this too.
  class BudgetExceeded < Faraday::TimeoutError
    def initialize(message = "Elasticsearch took more than #{BUDGET_SECONDS}s of this request")
      super
    end
  end

  class << self
    def start
      Current.web_search_seconds_left = BUDGET_SECONDS
    end

    def stop
      Current.web_search_seconds_left = nil
    end

    # For work that is slow on a healthy cluster and has its own limit.
    def without_limits
      seconds_left = Current.web_search_seconds_left
      Current.web_search_seconds_left = nil
      yield
    ensure
      Current.web_search_seconds_left = seconds_left
    end

    def active?
      !Current.web_search_seconds_left.nil?
    end

    def check!
      raise BudgetExceeded if Current.web_search_seconds_left <= 0
    end

    def timeout
      Current.web_search_seconds_left.clamp(MINIMUM_TIMEOUT_SECONDS, SEARCH_TIMEOUT_SECONDS)
    end

    def record(seconds)
      Current.web_search_seconds_left -= seconds if seconds >= SLOW_SEARCH_SECONDS
    end
  end

  module Transport
    def perform_request(method, path, params = {}, body = nil, headers = nil, opts = {})
      return super unless WebSearchLimits.active? && LIMITED_PATH.match?(path)

      # Before the client's own retry loop, which would log every refused try.
      WebSearchLimits.check!
      super(method, path, params, body, headers, opts.merge(retry_on_failure: MAX_RETRIES))
    rescue BudgetExceeded
      raise
    rescue Faraday::TimeoutError
      raise unless WebSearchLimits.active?

      raise BudgetExceeded
    end
  end

  # Runs once per try, so a retry gets only what the first try left.
  class Middleware < Faraday::Middleware
    def call(env)
      return @app.call(env) unless WebSearchLimits.active? && LIMITED_PATH.match?(env.url.path)

      WebSearchLimits.check!
      env.request.timeout = WebSearchLimits.timeout
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      begin
        @app.call(env)
      ensure
        WebSearchLimits.record(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at)
      end
    end
  end
end
