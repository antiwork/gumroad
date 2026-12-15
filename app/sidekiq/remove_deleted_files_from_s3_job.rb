# frozen_string_literal: true

class RemoveDeletedFilesFromS3Job
  include Sidekiq::Job
  sidekiq_options retry: 1, queue: :low

  MODEL_NAMES = %w[ProductFile ProductFilesArchive SubtitleFile StampedPdf TranscodedVideo].freeze

  # Each daily run retries every row deleted within this window that is still in S3, so rows an earlier run
  # never reached are caught up. Rows that still fail after that need to be dealt with manually.
  MAX_DELETION_AGE_IN_DAYS = 14

  # A job stops after this many rows and hands the rest to a new one: worker restarts cut long jobs short, so a
  # single job a day can't get through a burst of deletions.
  ROWS_PER_JOB = 2_000

  # To go further back than the window, for every model or for one:
  # RemoveDeletedFilesFromS3Job.perform_async(60)
  # RemoveDeletedFilesFromS3Job.perform_async(60, "TranscodedVideo")

  # Keep the window fixed so the oldest rows cannot age out while the next job waits in the queue.
  # `start` is the [deleted_at, id] cursor of the first row a follow-up job handles.
  def perform(max_deletion_age_in_days = MAX_DELETION_AGE_IN_DAYS, model_name = nil, as_of = Time.current.iso8601(6), start = nil)
    # One job per model, so a burst of one kind of file can't hold up the others.
    return MODEL_NAMES.each { self.class.perform_async(max_deletion_age_in_days, _1, as_of) } if model_name.nil?
    raise ArgumentError, "Unknown model: #{model_name}" unless MODEL_NAMES.include?(model_name)

    run_time = Time.iso8601(as_of)
    files = model_name.constantize.where(deleted_at: max_deletion_age_in_days.days.ago(run_time) .. 24.hours.ago(run_time)).cdn_deletable
    # Walks the deleted_at index. Ordered by id, MySQL scans the primary key instead once the window is this wide.
    files.find_each(cursor: [:deleted_at, :id], start:).with_index do |file, index|
      if index == ROWS_PER_JOB
        self.class.perform_async(max_deletion_age_in_days, model_name, as_of, [file.deleted_at.iso8601(6), file.id])
        break
      end
      remove_file(file)
    end
  end

  private
    def remove_file(file)
      return if file.has_alive_duplicate_files?
      remove_record_files(file)
    rescue => e
      ErrorNotifier.notify(e) { _1.add_tab(:file, model: file.class.name, id: file.id, url: file.try(:url)) }
    end

    def remove_record_files(file)
      s3_keys = if file.is_a?(TranscodedVideo)
        gather_transcoded_video_keys(file)
      else
        [file.s3_key]
      end.compact_blank

      delete_s3_objects!(s3_keys) unless s3_keys.empty?
      file.mark_deleted_from_cdn
    end

    def s3
      @_s3 ||= begin
        credentials = Aws::Credentials.new(GlobalConfig.get("S3_DELETER_ACCESS_KEY_ID"), GlobalConfig.get("S3_DELETER_SECRET_ACCESS_KEY"))
        Aws::S3::Resource.new(region: AWS_DEFAULT_REGION, credentials:)
      end
    end

    def bucket
      @_bucket ||= s3.bucket(S3_BUCKET)
    end

    def delete_s3_objects!(s3_keys)
      s3_keys.each_slice(1_000) do |keys_slice|
        s3_objects = keys_slice.map { { key: _1 } }
        result = s3.client.delete_objects(bucket: S3_BUCKET, delete: { objects: s3_objects, quiet: true })
        if (error = result.errors.first)
          raise "S3 could not delete #{error.key}: #{error.code}"
        end
      end
    end

    def gather_transcoded_video_keys(file)
      key = file.transcoded_video_key
      return [] unless /\/hls\/(index\.m3u8)?$/.match?(key) # sanity check: only deal with keys ending with /hls/ or /hls/index.m3u8
      hls_dir = key.delete_suffix("index.m3u8")
      keys = bucket.objects(prefix: hls_dir).map(&:key)
      keys.delete_if { _1.delete_prefix(hls_dir).include?("/") } # sanity check: ignore any sub-directories in /hls/
    end
end
