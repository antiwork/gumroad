# frozen_string_literal: true

class TranscodedVideo < ApplicationRecord
  include FlagShihTzu, Deletable, CdnDeletable

  self.ignored_columns += [:product_file_id]

  has_paper_trail

  belongs_to :link, optional: true

  delegated_type :streamable, types: %w[ProductFile], optional: true

  validates_presence_of :original_video_key, :transcoded_video_key

  before_save :assign_default_last_accessed_at

  has_flags 1 => :is_hls,
            2 => :via_grmc,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  state_machine(:state, initial: :processing) do
    # Another file with the same source can finish while this file waits to retry.
    event :mark_completed do
      transition [:processing, :waiting_for_grmc] => :completed
    end

    event :mark_error do
      transition [:processing, :waiting_for_grmc] => :error
    end
  end

  # A processing row lacks a job_id until the transcoder responds. One that is
  # still without a job_id long after that never submitted — the request raised, or the process died mid-call —
  # but it stays in "processing" because nothing settles it, and the same-key guards read it as a job in flight.
  UNSUBMITTED_GRACE_PERIOD = 15.minutes

  scope :pending,       -> { where(state: %w[processing waiting_for_grmc]) }
  scope :completed,     -> { where(state: "completed") }
  scope :processing,    -> { where(state: "processing") }
  scope :in_flight,     -> { processing.where("job_id IS NOT NULL OR created_at >= ?", UNSUBMITTED_GRACE_PERIOD.ago) }
  scope :s3, -> { } # assume they're all on S3 (needed for CdnDeletable)

  def waiting_for_previous_source?
    waiting_for_grmc? && original_video_key != streamable&.s3_key
  end

  def mark(state)
    send("mark_#{state}")
  end

  def filename
    # filename is irrelevant for hls since we don't allow hls transcoded videos to be downloaded.
    is_hls? ? "" : transcoded_video_key.split("/").last
  end

  # note: when updating, last_accessed_at should be set to the same value for all the same transcoded_video_key
  def assign_default_last_accessed_at
    self.last_accessed_at ||= Time.current
  end

  # A row stores its HLS folder until the transcode completes, then the folder's index.m3u8, and the S3 cleanup
  # deletes the whole folder. So any alive row in the same folder still uses these files, whichever form it stores.
  def has_alive_duplicate_files?
    hls_folder = transcoded_video_key.delete_suffix("index.m3u8")
    TranscodedVideo.alive.where(transcoded_video_key: [hls_folder, "#{hls_folder}index.m3u8"]).exists?
  end

  def mark_deleted!
    super

    # An unfinished transcode protects the shared folder but cannot serve a playlist.
    if streamable&.is_transcoded_for_hls? && !streamable.completed_hls_rendition?
      streamable.update!(is_transcoded_for_hls: false)
    end
  end
end
