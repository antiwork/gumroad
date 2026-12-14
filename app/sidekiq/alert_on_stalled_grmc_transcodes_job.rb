# frozen_string_literal: true

# Alerts when GRMC has stopped finishing the videos it accepts. A video GRMC never calls back about only moves on
# through TranscodeVideoForStreamingWorker's MediaConvert fallback a day later, so nothing else surfaces the outage.
class AlertOnStalledGrmcTranscodesJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  # Most GRMC jobs call back within minutes, and nearly all within the hour.
  CALLBACK_EXPECTED_WITHIN = 3.hours
  # Older videos have already gone to MediaConvert.
  LOOKBACK = 24.hours
  # Fewer videos can't tell an outage from the few a GRMC restart drops.
  MIN_VIDEOS = 5

  def perform
    # transcoded_videos has no created_at index. Ids rise with created_at, so walking the primary key back from the
    # newest row to the first one older than LOOKBACK bounds the query to the last day's rows.
    first_id = TranscodedVideo.where(created_at: ...LOOKBACK.ago).order(id: :desc).pick(:id).to_i + 1
    counts = TranscodedVideo.via_grmc
      .where(id: first_id..)
      .where(created_at: LOOKBACK.ago..CALLBACK_EXPECTED_WITHIN.ago)
      .group(:state)
      .count
    total = counts.values.sum
    return if total < MIN_VIDEOS || counts["completed"].to_i > 0

    InternalNotificationWorker.perform_async(
      "internals_log",
      "GRMC transcodes stalled",
      "None of the #{total} videos GRMC accepted #{CALLBACK_EXPECTED_WITHIN.inspect} to #{LOOKBACK.inspect} ago " \
      "has finished (#{counts.sort.map { "#{_1}: #{_2}" }.join(", ")}). Each goes to MediaConvert a day after GRMC accepted it."
    )
  end
end
