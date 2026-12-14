# frozen_string_literal: true

class HandleGrmcCallbackJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :default

  def perform(notification)
    ApplicationRecord.connected_to(role: :writing) do
      transcoded_video_from_job = TranscodedVideo.processing.find_by(job_id: notification["job_id"])
      return if transcoded_video_from_job.nil?

      success = notification["status"] == "success"
      videos = success ? TranscodedVideo.pending : TranscodedVideo.processing
      videos.where(original_video_key: transcoded_video_from_job.original_video_key).find_each do |transcoded_video|
        next transcoded_video.mark_error if transcoded_video.waiting_for_previous_source?

        if success
          transcoded_video.streamable.update!(is_transcoded_for_hls: true)
          transcoded_video.update!(transcoded_video_key: transcoded_video.transcoded_video_key + "index.m3u8")
          transcoded_video.mark_completed
        else
          transcoded_video.mark_error
          next if transcoded_video.deleted?

          TranscodeVideoForStreamingWorker.perform_async(
            transcoded_video.streamable_id,
            transcoded_video.streamable_type,
            TranscodeVideoForStreamingWorker::MEDIACONVERT,
            true
          )
        end
      end
    end
  end
end
