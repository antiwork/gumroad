# frozen_string_literal: true

# Nightly rebuild of seller_lifecycle_daily (gp#5125). The scan lives in
# SellerLifecycleDailyRefreshService. The nightly fire (no arguments) splits the seller id space
# into SHARDS ranges and enqueues one job for each on the long queue, because one walk over every
# seller ran at about 15 sellers a second and did not fit in a day (gp#5671). Each shard is
# independent: a lost shard leaves its range at yesterday's rows and a re-run of it fixes that.
class SellerLifecycleDailyRefreshJob
  include Sidekiq::Job
  include RecurringLockTtl

  SHARDS = 24

  # The long workers are not restarted by deploys. The pass starts over from the first seller
  # whenever its worker is replaced, and on a regular worker deploys did that mid-run (gp#5447).
  sidekiq_options retry: 1, queue: :long, lock: :until_executed
  recurring_lock_ttl max_attempt: 6.hours

  # `from_id` and `to_id` (inclusive) name one shard; `now` is the fire time as an ISO 8601 string,
  # so every shard stamps the same computed_at.
  def perform(from_id = nil, to_id = nil, now = nil)
    now = now ? Time.zone.parse(now) : Time.current
    if from_id.nil?
      enqueue_shards(now)
    else
      SellerLifecycleDailyRefreshService.call(now:, user_id_range: from_id..to_id)
    end
  end

  private
    def enqueue_shards(now)
      max_id = Link.maximum(:user_id).to_i
      return if max_id.zero?

      width = (max_id.to_f / SHARDS).ceil
      SHARDS.times do |i|
        from_id = i * width + 1
        break if from_id > max_id

        self.class.perform_async(from_id, [(i + 1) * width, max_id].min, now.iso8601(6))
      end
    end
end
