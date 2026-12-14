# frozen_string_literal: true

class ExpireTranscodedVideosJob
  include Sidekiq::Job
  sidekiq_options queue: :low, retry: 5

  BATCH_SIZE = 100

  # Lowering the limit makes many streams expire at once. Spreading them over several days keeps the S3 cleanup
  # and the re-transcodes for buyers who come back to them at a steady daily rate.
  MAX_EXPIRATIONS_PER_RUN = 10_000

  def perform
    limit_in_months = Integer($redis.get(RedisKey.transcoded_videos_recentness_limit_in_months), 10, exception: false)
    return unless limit_in_months&.positive?

    # A row with no access date was created before saves filled it in, and no download page has bumped it since.
    expired = TranscodedVideo.alive.where(last_accessed_at: [nil, ..limit_in_months.months.ago])

    # Expired rows keep their access date and stay at the front of its index, so walking it once per run is far
    # cheaper than once per batch. Each batch re-applies the condition, in case a download page bumped a row since.
    candidates = expired.order(:last_accessed_at).limit(MAX_EXPIRATIONS_PER_RUN).pluck(:id, :streamable_id)
    candidates.each_slice(BATCH_SIZE) do |batch|
      ReplicaLagWatcher.watch
      video_ids, file_ids = batch.transpose
      TranscodedVideo.transaction do
        # File deletion locks the file before its videos. Take the same locks in the same order.
        file_ids = ProductFile.where(id: file_ids.compact).order(:id).lock.ids
        # A stalled job blocks regeneration. Retire it before spending the last slot on a playable stream.
        stalled_ids = expired.product_files.pending.where(streamable_id: file_ids).limit(batch.size).ids
        video_ids = (stalled_ids | video_ids).first(batch.size)
        # A download can update the access date between the batch read and deletion. Leave busy rows for tomorrow.
        expired.where(id: video_ids).lock("FOR UPDATE SKIP LOCKED").preload(:streamable).each(&:mark_deleted!)
      end
    end
  end
end
