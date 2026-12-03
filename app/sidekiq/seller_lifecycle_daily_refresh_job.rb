# frozen_string_literal: true

# Nightly rebuild of seller_lifecycle_daily (gp#5125). The scan lives in
# SellerLifecycleDailyRefreshService; this job only schedules it and keeps two runs from overlapping.
class SellerLifecycleDailyRefreshJob
  include Sidekiq::Job
  include RecurringLockTtl

  sidekiq_options retry: 1, queue: :low, lock: :until_executed
  # A full pass over every seller takes minutes, not hours; a lock still held after six means the
  # previous run died mid-batch, and letting a second one in would only double the load.
  recurring_lock_ttl max_attempt: 6.hours

  def perform
    SellerLifecycleDailyRefreshService.call
  end
end
