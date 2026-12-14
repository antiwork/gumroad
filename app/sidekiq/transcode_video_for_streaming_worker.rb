# frozen_string_literal: true

class TranscodeVideoForStreamingWorker
  include Sidekiq::Job
  include Rails.application.routes.url_helpers
  include SignedUrlHelper
  sidekiq_options retry: 13, queue: :default

  MEDIACONVERT = "mediaconvert"
  GRMC = "grmc"
  GRMC_ENDPOINT = "https://production-mediaconverter.gumroad.net/convert"
  GRMC_VIDEO_URL_VALID_FOR = 24.hours
  MEDIACONVERT_OUTPUT_FILENAME = "index"
  # 429 is GRMC's queue being full; 502-504 come from kamal-proxy while GRMC restarts, is drained or is down.
  GRMC_UNAVAILABLE_STATUSES = %w[429 502 503 504].freeze
  GRMC_UNREACHABLE_ERRORS = [
    Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ETIMEDOUT,
    Errno::ECONNABORTED, Errno::EPIPE, EOFError, Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, SocketError,
  ].freeze
  GRMC_RETRY_DELAY = 10.minutes
  GRMC_WAIT_LIMIT = 4.hours

  sidekiq_retries_exhausted do |job, _error|
    _, _, transcoder, fallback = job.fetch("args")

    ApplicationRecord.connected_to(role: :writing) do
      if transcoder.is_a?(Hash)
        waiting = TranscodedVideo.alive.find_by(id: transcoder.fetch("grmc_retry_id"))
        waiting&.with_lock { waiting.mark_error if waiting.waiting_for_grmc? }
      elsif fallback.is_a?(Hash)
        submission = TranscodedVideo.processing.find_by(id: fallback.fetch("grmc_fallback_id"))
        next unless submission

        TranscodedVideo.processing.where(original_video_key: submission.original_video_key, job_id: [nil, submission.job_id])
                       .where(created_at: ..TranscodedVideo::UNSUBMITTED_GRACE_PERIOD.ago).find_each(&:mark_error)
      end
    end
  end

  def self.schedule_grmc_retry(video, remaining: GRMC_WAIT_LIMIT)
    delay = GRMC_RETRY_DELAY + rand(GRMC_RETRY_DELAY.to_i)
    # The file can change sources. Pin the retry to its row and keep the argument count compatible with older workers.
    perform_in([delay.to_i, remaining.to_f].min, video.streamable_id, video.streamable_type, { "grmc_retry_id" => video.id })
  end

  def self.schedule_grmc_fallback(video, delay: 24.hours)
    perform_in(delay, video.streamable_id, video.streamable_type, MEDIACONVERT, { "grmc_fallback_id" => video.id })
  end

  def perform(id, klass_name = ProductFile.name, transcoder = GRMC, allowed_when_processing = false)
    ApplicationRecord.connected_to(role: :writing) do
      Rails.logger.info "TranscodeVideoForStreamingWorker: performing for id=#{id}, klass_name=#{klass_name}, transcoder=#{transcoder}"

      if klass_name == Link.name
        Rails.logger.warn "TranscodeVideoForStreamingWorker called for Link ID #{id}. We don't transcode Links anymore."
        return
      end

      if allowed_when_processing.is_a?(Hash)
        submission = TranscodedVideo.processing.find_by(id: allowed_when_processing.fetch("grmc_fallback_id"))
        return unless submission

        target = fallback_target(submission)
        return submission.mark_error unless target

        streamable = target.streamable
        allowed_when_processing = true
      else
        streamable = klass_name.constantize.find(id)
      end
      return if streamable.deleted?

      videos = streamable.transcoded_videos.alive
      current = videos.where(original_video_key: streamable.s3_key)
      if transcoder.is_a?(Hash)
        waiting = videos.find_by(id: transcoder.fetch("grmc_retry_id"), state: "waiting_for_grmc")
        return unless waiting
        return waiting.mark_error if waiting.original_video_key != streamable.s3_key

        # Only a confirmed submission can take over this retry. A provisional row still needs the grace check below.
        return waiting.destroy! if current.completed.exists? || current.processing.where.not(job_id: nil).exists?

        transcoder = waiting.created_at <= GRMC_WAIT_LIMIT.ago ? MEDIACONVERT : GRMC
      else
        # A previous source can still have a 24-hour MediaConvert fallback in the queue.
        return if current.exists?(state: "waiting_for_grmc")
        return unless streamable.attempt_to_transcode?(allowed_when_processing:)
      end

      current.processing.find_each(&:mark_error) if allowed_when_processing && !submission

      if streamable.transcodable?
        result = create_hls_transcode_job(streamable, streamable.s3_key, streamable.height, transcoder, waiting:, submission:)
        return if result == :retry_scheduled

        waiting&.destroy!
      else
        Rails.logger.warn "ProductFile with ID #{id} is not transcodable"
        waiting&.mark_error
        streamable.transcoding_failed
      end

      # Keep the timed-out job until MediaConvert accepts the request so Sidekiq can retry a failed submission.
      if submission
        TranscodedVideo.processing.where(id: [submission.id, target.id], job_id: [nil, submission.job_id]).find_each(&:mark_error)
      end
    end
  end

  def create_hls_transcode_job(streamable, original_video_key, input_video_height, transcoder, waiting: nil, submission: nil)
    # Every video gets transcoded to 480p regardless of its height. HD Videos get transcoded to at most one more preset depending on their resolution:
    presets = ["hls_480p"]

    if input_video_height >= 1080
      presets << "hls_1080p"
    elsif input_video_height >= 720
      presets << "hls_720p"
    end

    outputs = []
    presets.each do |preset|
      outputs << {
        preset:,
        name_modifier: preset.delete_prefix("hls")
      }
    end

    output_key_prefix = build_output_key_prefix(original_video_key)

    transcoded_video = TranscodedVideo.create!(
      streamable:,
      original_video_key:,
      transcoded_video_key: output_key_prefix,
      is_hls: true
    )

    completed_transcode = TranscodedVideo.alive.completed.where(original_video_key:).last
    if completed_transcode.present?
      # If the video was already successfully transcoded, there is no need to try to actually transcode it again.
      transcoded_video.update!(
        transcoded_video_key: completed_transcode.transcoded_video_key,
        state: "completed"
      )
      # The completion callbacks only run for a job we submit, so nothing else sets the flag on this
      # path, and a file whose rendition was retired earlier keeps sending the web player to the legacy
      # SMIL source while its HLS playlist is back.
      streamable.update!(is_transcoded_for_hls: true) if completed_transcode.is_hls?
      return
    end

    other_jobs = TranscodedVideo.alive.in_flight.where(original_video_key:).where.not(id: transcoded_video.id)
    # Ignore copies of the timed-out job, but keep submissions that have no job ID yet.
    other_jobs = other_jobs.where.not(job_id: submission.job_id).or(other_jobs.where(job_id: nil)) if submission
    if other_jobs.exists?
      # Until the other request has a job ID, it can still fail or lose its file before it retries.
      return if other_jobs.where.not(job_id: nil).exists?
      if submission
        self.class.schedule_grmc_fallback(submission, delay: 1.minute)
        transcoded_video.destroy!
        return :retry_scheduled
      end
      return if transcoder == MEDIACONVERT && !waiting
      return :retry_scheduled if transcoder == GRMC && wait_for_grmc(transcoded_video, waiting)

      # At the deadline, let the oldest attempt submit. Recheck in case it fails before getting a job ID.
      if waiting && other_jobs.exists?(id: ...transcoded_video.id)
        self.class.schedule_grmc_retry(waiting, remaining: 1.minute)
        transcoded_video.destroy!
        return :retry_scheduled
      end
    elsif transcoder == GRMC
      job_id = request_grmc(streamable, original_video_key, output_key_prefix, presets)
      if job_id == :unavailable
        return :retry_scheduled if wait_for_grmc(transcoded_video, waiting)
      elsif job_id.present?
        transcoded_video.update!(job_id:, via_grmc: true)
        self.class.schedule_grmc_fallback(transcoded_video)
        return
      end
    end

    client = Aws::MediaConvert::Client.new(endpoint: MEDIACONVERT_ENDPOINT)
    response = client.create_job(build_mediaconvert_job(original_video_key, output_key_prefix, outputs))
    job = response.job
    transcoded_video.update!(job_id: job.id)
  rescue StandardError, Sidekiq::Shutdown => e
    # A row left processing with no job_id reads as an in-flight job to `attempt_to_transcode?`, so the rerun
    # Sidekiq makes with the same arguments (a retry, or a requeue at shutdown, which can land during the GRMC
    # request too) would return early and the file would never get a job. Erroring the row frees it.
    fail_unsubmitted_transcode(transcoded_video) if transcoded_video
    raise e
  end

  private
    def fallback_target(submission)
      key = submission.original_video_key
      return submission if submission.alive? && submission.streamable&.s3_key == key && !submission.streamable.deleted?

      # One fallback covers every file that joined this job, even if the seller removed the first file.
      TranscodedVideo.alive.processing.where(original_video_key: key, job_id: [nil, submission.job_id]).find_each.find do |video|
        video.streamable&.s3_key == key && !video.streamable.deleted?
      end
    end

    def request_grmc(streamable, original_video_key, output_key_prefix, presets)
      uri = URI.parse(GRMC_ENDPOINT)
      request = Net::HTTP::Post.new(uri)
      request.basic_auth(GlobalConfig.get("GRMC_API_KEY"), "")
      request.content_type = "application/json"
      request.body = {
        # TODO(kyle): Verify that it's safe to use global ID here.
        id: streamable.id.to_s,
        s3_video_uri: "s3://#{S3_BUCKET}/#{original_video_key}",
        video_url: (grmc_source_video_link(original_video_key) if Feature.active?(:grmc_cloudfront_source)),
        s3_hls_dir_uri: "s3://#{S3_BUCKET}/#{output_key_prefix}",
        presets:,
        callback_url: api_internal_grmc_webhook_url(host: API_DOMAIN)
      }.compact.to_json

      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https") do |http|
        http.request(request)
      end

      return JSON.parse(response.body)["job_id"] if response.code == "200"

      Rails.logger.warn("Failed request to GRMC (#{streamable.class.name} ID #{streamable.id}): #{response.code} => #{response.body}")
      :unavailable if GRMC_UNAVAILABLE_STATUSES.include?(response.code)
    rescue *GRMC_UNREACHABLE_ERRORS => e
      Rails.logger.warn("GRMC unreachable (#{streamable.class.name} ID #{streamable.id}): #{e.class} => #{e.message}")
      :unavailable
    rescue => e
      Rails.logger.warn("Failed attempt to request GRMC: #{e.class} => #{e.message}")
      nil
    end

    def wait_for_grmc(transcoded_video, waiting)
      remaining = (waiting || transcoded_video).created_at + GRMC_WAIT_LIMIT - Time.current
      return false if remaining <= 0

      self.class.schedule_grmc_retry(waiting || transcoded_video, remaining:)
      # Keep the first row for the editor and the deadline. Only the submitted attempt starts the callback clock.
      if waiting
        transcoded_video.destroy!
      else
        # A callback for the same source can finish this row while GRMC responds.
        transcoded_video.with_lock do
          transcoded_video.update!(state: "waiting_for_grmc") if transcoded_video.processing?
        end
      end
      true
    end

    def fail_unsubmitted_transcode(transcoded_video)
      transcoded_video.reload
      transcoded_video.mark_error if transcoded_video.job_id.nil?
    rescue StandardError => e
      Rails.logger.warn("Failed to mark unsubmitted TranscodedVideo #{transcoded_video.id} as error: #{e.class} => #{e.message}")
    end

    # GRMC runs outside AWS, so reading S3 directly is billed as internet egress; S3 to CloudFront is free.
    # This distribution skips Cloudflare, so source videos stay out of its cache.
    def grmc_source_video_link(original_video_key)
      signed_cloudfront_url(
        "#{CLOUDFRONT_DOWNLOAD_DISTRIBUTION_URL}#{Seahorse::Util.uri_path_escape(original_video_key)}",
        expires_in: GRMC_VIDEO_URL_VALID_FOR
      )
    end

    def build_output_key_prefix(original_video_key)
      extension = File.extname(original_video_key)
      relative_hls_path = "/hls/"

      video_key_without_extension = original_video_key.delete_suffix(extension)
      "#{video_key_without_extension}#{relative_hls_path}"
    end

    def build_mediaconvert_job(original_video_key, output_key_prefix, outputs)
      {
        queue: MEDIACONVERT_QUEUE,
        role: MEDIACONVERT_ROLE,
        settings: {
          output_groups: [
            {
              name: "Apple HLS",
              output_group_settings: {
                type: "HLS_GROUP_SETTINGS",
                hls_group_settings: {
                  segment_length: 10,
                  min_segment_length: 0,
                  destination: "s3://#{S3_BUCKET}/#{output_key_prefix}#{MEDIACONVERT_OUTPUT_FILENAME}",
                  destination_settings: {
                    s3_settings: {
                      access_control: {
                        canned_acl: "PUBLIC_READ"
                      }
                    }
                  }
                }
              },
              outputs:
            }
          ],
          inputs: [
            {
              audio_selectors: {
                "Audio Selector 1": {
                  default_selection: "DEFAULT"
                }
              },
              video_selector: {
                rotate: "AUTO"
              },
              file_input: "s3://#{S3_BUCKET}/#{original_video_key}"
            }
          ]
        },
        acceleration_settings: {
          mode: "DISABLED"
        }
      }
    end
end
