# frozen_string_literal: true

# Nightly rebuild of seller_lifecycle_daily (gp#5125). The scan lives in
# SellerLifecycleDailyRefreshService. The nightly fire (no arguments) splits the seller id space
# into SHARDS ranges and enqueues one job for each on the long queue, because one walk over every
# seller ran at about 15 sellers a second and did not fit in a day (gp#5671). Each shard is
# independent: a lost shard leaves its range at yesterday's rows and a re-run of it fixes that.
#
# The shards start SHARD_SPACING apart rather than all at once. All 24 reading together held the
# worker replica at 19,000-19,450 ReadIOPS against its 20,000 provisioned and paged
# production-worker-replica-1-read-iops-at-ceiling at 04:23Z on 2026-12-21 (gp#6354, after gp#5953).
# Started together, the whole pass read for about 15 minutes (04:10-04:26Z), so two-minute spacing
# keeps at most about 8 shards reading at once: the last shard starts at 04:56Z and the pass ends
# near 05:10Z, with roughly a third of the peak read load. Its only scheduled reader runs at 17:00Z.
class SellerLifecycleDailyRefreshJob
  include Sidekiq::Job
  include RecurringLockTtl

  SHARDS = 24
  SHARD_SPACING = 2.minutes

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

        self.class.perform_in(i * SHARD_SPACING, from_id, [(i + 1) * width, max_id].min, now.iso8601(6))
      end
    end
end
