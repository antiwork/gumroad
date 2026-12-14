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
    recent = TranscodedVideo.via_grmc.where(id: first_id..).where(created_at: LOOKBACK.ago..)
    # A success before the outage must not hide later stalls. A newer success indicates recovery.
    last_success = recent.completed.maximum(:id) || 0
    # Duplicating a product copies its transcodes with the same job ID.
    stalled = recent.alive.processing.where(id: (last_success + 1).., created_at: ..CALLBACK_EXPECTED_WITHIN.ago).distinct.count(:job_id)
    return if stalled < MIN_VIDEOS

    InternalNotificationWorker.perform_async(
      "internals_log",
      "GRMC transcodes stalled",
      "#{stalled} videos have waited at least #{CALLBACK_EXPECTED_WITHIN.inspect} for a GRMC callback. " \
      "MediaConvert takes over after #{LOOKBACK.inspect}."
    )
  end
end
