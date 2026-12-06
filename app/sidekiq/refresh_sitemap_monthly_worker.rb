# frozen_string_literal: true

class RefreshSitemapMonthlyWorker
  include Sidekiq::Job
  sidekiq_options retry: 0, queue: :low

  # A retry must not re-run #perform: that re-enqueues the product chain, whose first job runs
  # immediately — the likeliest holder of the lock the categories step just lost — so each pass
  # would rebuild its own conflict. Retried with this marker, the step skips the loop.
  CATEGORIES_ONLY = "categories_only"
  # 15 minutes apart, so 24 attempts span six hours: longer than the product chain that causes
  # the contention, while still stopping a retry tail that can never land.
  CATEGORIES_MAX_ATTEMPTS = 24

  # A month file holds only the products created in that month, so the file to rebuild for a
  # product is its own creation month. The walk stops at the oldest product ever created, and
  # this cap stops it at 20 years even if an import carries a bogus created_at.
  MAX_MONTHS_LOOKBACK = 240

  def perform(step = nil, attempt = 1)
    unless step == CATEGORIES_ONLY
      # Update sitemap of products updated in the last month
      last_month_start = 1.month.ago.beginning_of_month
      last_month_end = last_month_start.end_of_month

      product_created_months = created_months_with_updates_in(last_month_start..last_month_end)

      # Generate sitemaps with 30 minutes gap to reduce the pressure on DB
      product_created_months.each_with_index do |month, index|
        RefreshSitemapDailyWorker.perform_in((30 * index).minutes, month.to_s)
      end
    end

    # Last, because retry is 0 here: a category failure must not cost the product sitemaps
    # their refresh, and losing the shared lock must not drop the categories sitemap for a
    # month either.
    refresh_categories(attempt)
  end

  private
    # The months whose file can hold a product touched in the window. Read one month at a time
    # with an EXISTS bounded by created_at, which the index answers; the old single query
    # grouped the whole links table by DATE_FORMAT(created_at) with no index on updated_at and
    # died on the 5-minute statement cap every month since 2026-07 (one dead job per month, and
    # every month file stopped part-way through the month it covers). Measured on the read
    # replica, 2026-12-06: the old query timed out at 300s on November's 987,950 rows; the walk
    # over all 158 months takes 4.9s.
    #
    # Deleted products are included on purpose: a product deleted last month still has to leave
    # its month's file, and the file is rebuilt wholesale from the alive rows.
    def created_months_with_updates_in(window)
      oldest_created_at = Link.minimum(:created_at)
      return [] if oldest_created_at.nil?

      oldest_month = [oldest_created_at.to_date.beginning_of_month, MAX_MONTHS_LOOKBACK.months.ago.beginning_of_month.to_date].max
      month = window.end.to_date.beginning_of_month

      months = []
      while month >= oldest_month
        start = Time.zone.local(month.year, month.month, 1)
        months << month if Link.where(created_at: (start...start.next_month)).where(updated_at: window).exists?
        month = month.prev_month
      end
      months.sort
    end

    def refresh_categories(attempt)
      SitemapService.new.generate_categories
    rescue SitemapService::GenerationInProgress
      if attempt < CATEGORIES_MAX_ATTEMPTS
        self.class.perform_in(SitemapService::GENERATION_RETRY_DELAY, CATEGORIES_ONLY, attempt + 1)
      else
        Rails.logger.error(
          "RefreshSitemapMonthlyWorker gave up on the categories sitemap after #{attempt} lock conflicts"
        )
      end
    end
end
