# frozen_string_literal: true

require "rack/mock"
require "timeout"

# Does the work of a worker's first requests once, in Puma's master process: loads every model's
# columns and attribute methods, then renders product pages.
#
# Left to the workers, each one repeats it in the middle of its first requests, so an instance
# that has just joined the load balancer answers slowly. The workers are forked from the master
# and get the loaded classes, and the machine code YJIT compiled, for free.
class WebWorkerWarmup
  # In an app of this size YJIT compiles a method on its 120th call. With fewer pages, every
  # worker still stops for more than a second to compile what runs once per page.
  PRODUCT_PAGES = 130
  PRODUCT_PAGES_MAX_SECONDS = 30
  PRODUCTS = 10
  RECENT_PURCHASES = 200
  USER_AGENT = "Gumroad-Web-Worker-Warmup/1.0"

  class << self
    # A failure only means slow first requests, so it must never stop the boot.
    def run
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      # table_exists? first: mysql_missing_table_handler.rb sleeps when a table is missing.
      models = ActiveRecord::Base.descendants.reject(&:abstract_class?).select(&:table_exists?)
      models.each(&:define_attribute_methods)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
      log("event=done models=#{models.size} seconds=#{elapsed.round(2)}")
      render_product_pages
    rescue StandardError => e
      log("event=failed error=#{e.class} message=#{e.message.inspect}")
      ErrorNotifier.notify(e)
    ensure
      # The workers open their own connections; the master needs none.
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
    end

    private
      def render_product_pages
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        statuses = []
        # Rendering several products, not one, also compiles the code that only some of them use.
        urls = recently_bought_products.map(&:long_url)
        begin
          Timeout.timeout(PRODUCT_PAGES_MAX_SECONDS) do
            urls.cycle.first(PRODUCT_PAGES).each do |url|
              statuses << get(url)
              break if statuses.last >= 500
            end
          end
        rescue Timeout::Error
          # Out of time: the pages rendered so far still count.
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
        log("event=pages_done products=#{urls.size} statuses=#{statuses.tally.to_json} seconds=#{elapsed.round(2)}")
      end

      def recently_bought_products
        product_ids = Purchase.order(id: :desc).limit(RECENT_PURCHASES).pluck(:link_id).uniq
        Link.alive.not_draft.includes(:user).where(id: product_ids).limit(PRODUCTS).to_a
      end

      # Goes through the whole Rack stack without a socket. REMOTE_ADDR is localhost, which
      # Rack::Attack does not count.
      def get(url)
        env = Rack::MockRequest.env_for(url, "HTTP_ACCEPT" => "text/html", "HTTP_USER_AGENT" => USER_AGENT, "REMOTE_ADDR" => "127.0.0.1")
        status, _headers, body = Rails.application.call(env)
        body.each { }
        status
      ensure
        body.close if body.respond_to?(:close)
      end

      def log(message)
        $stdout.syswrite("web_worker_warmup #{message}\n")
      end
  end
end
