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

    # A row with no access date was created before saves filled it in, and no download page has bumped it since.
    expired = TranscodedVideo.alive.where(last_accessed_at: [nil, ..recentness_limit_in_months.to_i.months.ago])

    # Expired rows keep their access date and stay at the front of its index, so walking it once per run is far
    # cheaper than once per batch. Each batch re-applies the condition, in case a download page bumped a row since.
    ids = expired.order(:last_accessed_at).limit(MAX_EXPIRATIONS_PER_RUN).ids
    ids.each_slice(BATCH_SIZE) do |batch_ids|
      ReplicaLagWatcher.watch
      expired.where(id: batch_ids).preload(:streamable).each(&:mark_deleted!)
    end
  end
end
