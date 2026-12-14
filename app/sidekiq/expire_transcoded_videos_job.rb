# frozen_string_literal: true

class ExpireTranscodedVideosJob
  include Sidekiq::Job
  sidekiq_options queue: :low, retry: 5

  BATCH_SIZE = 100

  # Lowering the limit makes many streams expire at once. Spreading them over several days keeps the S3 cleanup
  # and the re-transcodes for buyers who come back to them at a steady daily rate.
  MAX_EXPIRATIONS_PER_RUN = 10_000

  def perform
    recentness_limit_in_months = $redis.get(RedisKey.transcoded_videos_recentness_limit_in_months)
    return if recentness_limit_in_months.blank?

    cutoff = recentness_limit_in_months.to_i.months.ago
    # A row with no access date was created before saves filled it in, and no download page has bumped it since.
    expired = TranscodedVideo.alive.where(last_accessed_at: nil)
      .or(TranscodedVideo.alive.where(last_accessed_at: ..cutoff))
      .order(:last_accessed_at)

    expired_count = 0
    while expired_count < MAX_EXPIRATIONS_PER_RUN
      ReplicaLagWatcher.watch
      records = expired.limit([BATCH_SIZE, MAX_EXPIRATIONS_PER_RUN - expired_count].min).load
      break if records.empty?
      records.each(&:mark_deleted!)
      expired_count += records.size
    end
  end
end
