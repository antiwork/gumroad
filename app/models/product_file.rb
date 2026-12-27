# frozen_string_literal: true

class ProductFile < ApplicationRecord
  include S3Retrievable, WithFileProperties, ExternalId, SignedUrlHelper, JsonData, SendableToKindle, Deletable,
          CdnDeletable, FlagShihTzu, CdnUrlHelper, Streamable

  SUPPORTED_THUMBNAIL_IMAGE_CONTENT_TYPES = /jpeg|gif|png|jpg/i
  MAXIMUM_THUMBNAIL_FILE_SIZE = 5.megabytes
  MAX_EPUB_READER_ARCHIVE_SIZE = 32.megabytes
  # TGA, EXR, TIFF, DDS and PSD textures are images too, but no browser draws them.
  BROWSER_RENDERABLE_IMAGE_FILETYPES = %w[png jpg jpeg gif webp].freeze
  # Types a file stored without an extension is given from its leading bytes. ZIP, MP3 and MP4
  # are left out because their signatures also start Office files, ID3-tagged M4As and audio-only MP4s.
  CONTENT_SNIFFED_FILETYPES = {
    "application/pdf" => "pdf",
    "application/epub+zip" => "epub",
    "application/x-mobipocket-ebook" => "mobi",
    "image/png" => "png",
    "image/jpeg" => "jpg",
    "image/gif" => "gif",
  }.freeze
  CONTENT_SNIFF_BYTES = 4.kilobytes

  # Enqueueing the retirement job (see `stored_file_present?`) is best-effort, but
  # only these failures are expected: Redis is unreachable, or the Sidekiq client
  # can't talk to it. Those need no alert. Everything else that reaches the same
  # rescue is a bug worth reporting rather than logging and forgetting.
  EXPECTED_ENQUEUE_ERRORS = [Redis::BaseError, RedisClient::Error].freeze

  has_paper_trail

  belongs_to :link, optional: true
  belongs_to :folder, class_name: "ProductFolder", optional: true
  belongs_to :installment, optional: true

  has_many :stamped_pdfs
  has_many :alive_stamped_pdfs, -> { alive }, class_name: "StampedPdf"
  has_many :subtitle_files
  has_many :alive_subtitle_files, -> { alive }, class_name: "SubtitleFile"
  has_many :media_locations
  has_one :dropbox_file
  # Set once a promoted web build (a game, an interactive course) owns this file, so the seller
  # editor and the buyer's content page can label it instead of showing a bare zip.
  has_one :product_build
  has_and_belongs_to_many :base_variants
  has_and_belongs_to_many :product_files_archives

  has_one_attached :thumbnail

  normalizes :isbn, with: ->(value) do
    next if value.blank?

    value.strip.upcase.gsub(/[\s–—−]/, "-")
  end

  normalizes :filetype, with: proc(&:downcase)

  before_validation :set_filegroup
  after_commit :schedule_file_analyze, on: :create
  after_commit :stamp_existing_pdfs_if_needed, on: :update
  attr_accessor :skip_individual_pdf_stamp_backfill
  # Extension is the classifier's signal for Fonts (gumroad-private#1788); a file attach/replace
  # is exactly when that signal can change, so reclassify here rather than only in the backfill.
  after_commit :classify_product_taxonomy_attributes, on: [:create, :update], if: -> { link_id.present? }

  has_flags 1 => :is_transcoded_for_hls,
            2 => :is_linked_to_existing_file,
            3 => :analyze_completed,
            4 => :stream_only,
            5 => :pdf_stamp_enabled,
            6 => :hide_kindle_and_read_buttons, # Seller opt-out (product file settings): hides the "Send to Kindle" and "Read" buttons for this file on the download page, leaving only "Download" (gumroad-private#1191).
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  validates_presence_of :url
  # Only the save that writes the ISBN has to be right: a row that already holds an ISBN the
  # grammar rejects (stored before #6102 tightened IsbnValidator) would otherwise fail every
  # later save of itself, including a save that only flips a flag — the bulk
  # Product::DisableDownloadsForAllFiles re-saves each file and answered 422 for the whole
  # product. A new row and a changed value are still validated; a seller fixing a bad ISBN
  # still has to send a valid one.
  validates :isbn, isbn: true, allow_nil: true, if: -> { supports_isbn? && (new_record? || will_save_change_to_isbn?) }
  validates :isbn, absence: { unless: :supports_isbn? }

  validate :valid_url?, on: :create
  validate :belongs_to_product_or_installment
  validate :thumbnail_is_vaild

  after_save :invalidate_product_cache
  # Editor removals, product deletion and build replacement each mark a file deleted differently, so
  # its HLS renditions are retired here and RemoveDeletedFilesFromS3Job removes them with the source.
  after_save :delete_transcoded_videos, if: -> { saved_change_to_deleted_at?(from: nil) }
  after_commit :schedule_rename_in_storage, on: :update, if: :saved_change_to_display_name?
  after_commit :update_product_filetypes_index, on: :update, if: -> { link.present? && saved_change_to_filetype? }
  # A type detected for a key without an extension adds the file to ZIPs and renames its entry, so stale
  # archives go with the save.
  after_update :invalidate_archives_for_detected_type, if: :detected_type_changed?
  # Keeps the current type until analyze has read the bytes at the new key, so a stamped PDF stays stamped meanwhile.
  after_commit :reanalyze_moved_file, on: :update, if: -> { saved_change_to_url? && s3? && s3_extension.empty? }
  # A save that turns stamping on already queues this check (WithProductFiles#save_files!); one that
  # doesn't, like analyze typing a file as a PDF, needs its own.
  after_commit :check_pdf_stampability, on: :update, if: -> { link.present? && pdf_stamp_enabled? && !saved_change_to_pdf_stamp_enabled? && saved_change_to_filetype?(to: "pdf") }

  attr_json_data_accessor :epub_section_info
  # Limits on the in-browser PDF reader, applied only while downloads are off. Nil means no limit.
  attr_json_data_accessor :copy_word_limit
  attr_json_data_accessor :print_limit
  PRINT_LIMITS = %w[current_page none].freeze
  validate :copy_word_limit_is_in_range
  validates :print_limit, inclusion: { in: PRINT_LIMITS }, allow_nil: true
  has_s3_fields :url

  scope :in_order, -> { order(position: :asc) }
  scope :ordered_by_ids, ->(ids) { reorder([Arel.sql("FIELD(product_files.id, ?)"), ids]) }
  scope :pdf, -> { where(filetype: "pdf") }
  scope :not_external_link, -> { where.not(filetype: "link") }
  scope :archivable, -> { not_external_link.not_stream_only }

  # Also true while a product build of a product that is not deleted still owns the object, so the
  # cleanup job never deletes a build that can be promoted again (rollback).
  def has_alive_duplicate_files?
    ProductFile.alive.where(url:).exists? || owned_by_product_build?
  end

  def owned_by_product_build?
    s3_key&.start_with?("#{ProductBuild::STORAGE_PREFIX}/") && ProductBuild.joins(:product).merge(Link.visible).exists?(storage_key: s3_key)
  end

  def has_cdn_url?
    url&.starts_with?(S3_BASE_URL)
  end

  def has_valid_external_link?
    url =~ /\A#{URI::DEFAULT_PARSER.make_regexp}\z/ && URI.parse(url).host.present?
  end

  def valid_url?
    if external_link? && !has_valid_external_link?
      errors.add(:base, "#{url} is not a valid URL.")
    elsif !external_link? && !has_cdn_url?
      errors.add(:base, "Please provide a valid file URL.")
    end
  end

  def as_json(options = {})
    # Rails 8 hands every element of a collection the same frozen options hash, so the
    # deletes below need a mutable copy.
    options = (options || {}).dup
    return super(options) if options.delete(:original)

    url_for_thumbnail = thumbnail_url
    {
      # TODO (product_edit_react) remove duplicate attribute
      file_name: name_displayable,
      display_name: name_displayable,
      description:,
      extension: display_extension,
      file_size: size,
      pagelength: (epub? ? nil : pagelength),
      duration:,
      is_pdf: pdf?,
      pdf_stamp_enabled: pdf_stamp_enabled?,
      hide_kindle_and_read_buttons: hide_kindle_and_read_buttons?,
      is_streamable: streamable?,
      # So the editor never offers a switch the backend ignores (see #can_disable_downloads?).
      can_disable_downloads: can_disable_downloads?,
      # Present on the zip a promoted web build put in the content, so the editor's row can say
      # "Web build v3" instead of looking like a file the seller uploaded by hand.
      web_build: web_build_summary,
      stream_only: stream_only?,
      # Pixel dimensions, so the product editor's video preview can be shaped to
      # the file rather than assuming 16:9 and pillarboxing portrait video. Nil
      # for non-video files and for uploads analyzed before we recorded them.
      # See https://github.com/antiwork/gumroad-private/issues/1392
      width: streamable? ? width : nil,
      height: streamable? ? height : nil,
      is_transcoding_in_progress: options[:existing_product_file] ? false : transcoding_in_progress?,
      id: external_id,
      attached_product_name: link.try(:name),
      subtitle_files: alive_subtitle_files.filter_map do |file|
        signed = safe_signed_download_url(file.s3_key, file.s3_filename, is_video: true)
        next if signed.nil?
        {
          url: file.url,
          file_name: file.s3_display_name,
          extension: file.s3_display_extension,
          language: file.language,
          file_size: file.size,
          size: file.size_displayable,
          signed_url: signed,
          status: { type: "saved" },
        }
      end,
      url:,
      isbn:,
      # Left out when unset, so a file with no limit serializes as before.
      **{ copy_word_limit:, print_limit: }.compact,
      thumbnail: url_for_thumbnail.present? ? { url: url_for_thumbnail, signed_id: thumbnail.signed_id, status: { type: "saved" } } : nil,
      status: { type: "saved" },
    }
  end

  delegate :user, to: :with_product_files_owner

  def with_product_files_owner
    link || installment
  end

  def must_be_pdf_stamped?
    pdf? && pdf_stamp_enabled?
  end

  def epub?
    filetype == "epub"
  end

  def pdf?
    filetype == "pdf"
  end

  def mobi?
    filetype == "mobi"
  end

  def supports_isbn?
    epub? || pdf? || mobi?
  end

  def streamable?
    filegroup == "video"
  end

  def listenable?
    filegroup == "audio"
  end

  def external_link?
    filetype == "link"
  end

  # Alive ProductFile ≠ deliverable. save_files! takes the storage URL from the
  # browser, so an in-flight or abandoned multipart upload leaves a row pointing
  # at a key that was never written; analyze gives up and the row stays alive
  # (gumroad#6320).
  #
  # Presence is answered from the row first: analyze_completed is set only after
  # analyze successfully reads the object (unlike client-supplied `size` —
  # LinkPolicy permits `size` on save). A later purge keeps that flag, so
  # deleted_from_cdn_at is checked first. Only never-analyzed files hit storage,
  # including ones uploaded seconds ago before AnalyzeFileWorker. A miss enqueues
  # RecordProductFileMissingFromStorageJob to stamp deleted_from_cdn_at once the
  # upload can no longer be in flight (gumroad-private#1370). External links have
  # no object; the URL is the deliverable.
  def stored_file_present?(on_storage_error: true)
    known_from_row = stored_file_presence_known_from_row
    return known_from_row unless known_from_row.nil?

    present = s3_object.exists?
    # Mid-save: don't write here. The job re-checks and stamps the row.
    if !present && RecordProductFileMissingFromStorageJob.eligible?(self)
      begin
        RecordProductFileMissingFromStorageJob.perform_async(id)
      rescue StandardError => e
        # Product validation: a Redis outage must not fail the seller's save.
        # Recording is an optimization; a later save will enqueue again.
        Rails.logger.warn("RecordProductFileMissingFromStorageJob enqueue failed (#{id}): #{e.class} => #{e.message}")
        # Expected errors are the outage (already visible). Anything else is an
        # enqueue bug that would skip retirement forever — report it.
        unless EXPECTED_ENQUEUE_ERRORS.any? { e.is_a?(_1) }
          begin
            ErrorNotifier.notify(e, product_file_id: id)
          rescue StandardError => notifier_error
            # Notifier talks over the network; its failure must not fail the save.
            Rails.logger.warn("RecordProductFileMissingFromStorageJob enqueue failure could not be reported (#{id}): #{notifier_error.class} => #{notifier_error.message}")
          end
        end
      end
    end
    present
  rescue Aws::Errors::ServiceError, Seahorse::Client::NetworkingError => e
    # Moderation assumes the file exists. Publication needs a confirmed result.
    Rails.logger.warn("ProductFile#stored_file_present? failed (#{id}): #{e.class} => #{e.message}")
    on_storage_error
  end

  # true / false from the row, nil when only storage can say. Lets a multi-file
  # caller spend S3 requests only on files that need one.
  def stored_file_presence_known_from_row
    return true if external_link?
    return false unless s3?
    return false if deleted_from_cdn?
    return true if analyze_completed?

    nil
  end

  def signed_url
    return url if external_link?

    safe_signed_download_url(s3_key, filename_with_extension, is_video: streamable?)
  end

  # A signed URL for a stored object, or nil when the object is gone from S3. Callers that build a
  # list (as_json, subtitle_files_for_mobile, the buyer download page) drop the entry instead of
  # failing the whole response for one missing object.
  def safe_signed_download_url(s3_key, s3_filename, is_video: false)
    # A subtitle row saved before its URL was checked can point outside storage (a legacy
    # "undefined" url, Sentry GUMROAD-2H5). It has no key to sign, so callers drop the entry
    # as they do for an object that is gone from S3.
    return nil if s3_key.blank? || s3_filename.blank?

    signed_download_url_for_s3_key_and_filename(s3_key, s3_filename, is_video:)
  rescue Aws::S3::Errors::NotFound
    nil
  end

  # Files that can be read in the browser's built-in reader (the /read page).
  # PDFs are rendered with pdf.js and EPUBs with epub.js.
  def readable?
    pdf? || epub?
  end

  # Keep the normal download available when a known EPUB is too large for the
  # in-browser reader. A missing size is allowed because the client enforces
  # the limit against bytes streamed from storage.
  def browser_readable?
    pdf? || (epub? && (size.nil? || size <= MAX_EPUB_READER_ARCHIVE_SIZE))
  end

  def browser_renderable_image?
    BROWSER_RENDERABLE_IMAGE_FILETYPES.include?(filetype)
  end

  # Downloads can only be turned off where the buyer has another way to open the file:
  # the video player, or the in-browser reader. Mirrors the read page's own gate, so
  # turning the flag on can never leave a buyer with nothing to open.
  def can_disable_downloads?
    streamable? || browser_readable?
  end

  def stream_only?
    can_disable_downloads? && stream_only
  end

  def archivable?
    !external_link? && !stream_only?
  end

  # The build that owns this file, when a promoted web build put it here. Nil for every file a
  # seller uploaded directly, so callers can label builds without a second lookup each. Pass the
  # buyer's purchase so `playable` answers for that buyer, as `ProductBuild#playable?` does.
  def web_build_summary(purchase = nil)
    build = product_build
    return if build.nil?
    { number: build.number, status: build.status, deployed_at: build.created_at, playable: build.playable?(purchase), version_history: build.live? && build.player_enabled? }
  end

  def consumable?
    streamable? || listenable? || readable?
  end

  def can_send_to_kindle?
    return false if !pdf? && !epub?
    return false if size.nil?

    size < Link::MAX_ALLOWED_FILE_SIZE_FOR_SEND_TO_KINDLE
  end

  def transcoding_failed
    ContactingCreatorMailer.video_transcode_failed(id).deliver_later
  end

  def save_subtitle_files!(files)
    subtitle_files.alive.each do |file|
      found = files.extract! { _1[:url] == file.url }.first
      if found
        file.language = found[:language]
      else
        file.mark_deleted
      end
      file.save!
    end
    files.each { subtitle_files.create!(_1) }
  end

  def delete_all_subtitle_files!
    subtitle_files.alive.each do |file|
      file.mark_deleted
      file.save!
    end
  end

  def delete!
    mark_deleted!
    delete_all_subtitle_files!
  end

  def display_extension
    external_link? ? "URL" : s3_display_extension.presence || filetype.to_s.upcase
  end

  # A file typed from its bytes keeps its extensionless key, so name copies of it from the type.
  def filename_with_extension
    return s3_filename if s3_extension.present? || filetype.blank?

    "#{s3_filename}.#{filetype}"
  end

  # Empty when the stored key has its own extension, so archive digests for those files are unchanged.
  def detected_extension
    s3? && s3_extension.empty? ? File.extname(filename_with_extension) : ""
  end

  def rename_in_storage
    return if display_name == s3_display_name

    extension = File.extname(filename_with_extension)
    name_with_extension = display_name.ends_with?(extension) ? display_name : "#{display_name}#{extension}"
    new_key = MultipartTransfer.transfer_to_s3(self.s3_object.presigned_url(:get, expires_in: SignedUrlHelper::SIGNED_S3_URL_VALID_FOR_MAXIMUM.to_i).to_s, destination_filename: name_with_extension, existing_s3_object: self.s3_object)
    self.url = URI::DEFAULT_PARSER.unescape("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{new_key}")
    save!
  end

  def name_displayable
    return display_name if display_name.present?

    return url if external_link?

    s3_display_name
  end

  def subtitle_files_for_mobile
    subtitle_files.alive.filter_map do |file|
      signed = safe_signed_download_url(file.s3_key, file.s3_filename, is_video: true)
      next if signed.nil?
      {
        url: signed,
        language: file.language
      }
    end
  end

  def mobile_json_data
    {
      name: filename_with_extension,
      size:,
      filetype:,
      filegroup:,
      id: external_id,
      created_at:,
      name_displayable:,
      description:,
      pagelength: (epub? ? nil : pagelength),
      duration:,
    }
  end

  def read_consumption_markers
    markers = Array.new(pagelength, "")
    if pdf?
      (1..pagelength).each do |page_number|
        # markers is 0-based; page_number is 1-based:
        markers[page_number - 1] = "Page #{page_number}"
      end
    elsif epub?
      markers = epub_section_info.values.map { |epub_section_info_hash| epub_section_info_hash["section_name"] }
    end

    markers
  end

  def schedule_file_analyze
    AnalyzeFileWorker.perform_in(5.seconds, id, self.class.name) unless external_link?
  end

  def queue_for_transcoding?
    streamable? && analyze_completed?
  end

  def latest_media_location_for(purchase)
    return nil if link.nil? || installment.present? || purchase.nil?
    latest_media_location = media_locations.where(purchase_id: purchase.id).order("consumed_at").last
    return unless media_location_compatible?(latest_media_location)

    latest_media_location.as_json
  end

  def media_location_for_download_page(media_location)
    return unless media_location_compatible?(media_location)

    location_json = media_location.as_json(include_epub_cfi: false)
    return location_json unless epub? && media_location.unit == MediaLocation::Unit::PAGE_NUMBER
    return unless pagelength.to_i.positive?

    location_json.merge(
      # A page-number row only proves that the reader entered a spine section.
      # The final section can contain several spreads, so only CFI-aware web
      # writes based on epub.js's `atEnd` signal may report 100% completion.
      location: (media_location.location.fdiv(pagelength) * 100).floor.clamp(0, 99),
      unit: MediaLocation::Unit::PERCENTAGE
    )
  end

  def epub_location_for_mobile(media_location)
    return unless epub? && media_location&.unit == MediaLocation::Unit::PERCENTAGE && pagelength.to_i.positive?

    spine_step = media_location.epub_cfi&.match(/\Aepubcfi\(\/\d+(?:\[[^\]\r\n]*\])?\/(\d+)/)&.captures&.first&.to_i
    return unless spine_step&.even?

    page_number = spine_step / 2
    return unless page_number.between?(1, pagelength)

    {
      cfi: media_location.epub_cfi,
      percentage: media_location.location,
      page_number:,
      completed: media_location.location == 100,
      timestamp: media_location.consumed_at
    }
  end

  def media_location_for_mobile(media_location)
    return unless media_location_compatible?(media_location)
    return media_location.as_json(include_epub_cfi: false) unless epub? && media_location.unit == MediaLocation::Unit::PERCENTAGE

    epub_location = epub_location_for_mobile(media_location)
    return unless epub_location

    page_number = epub_location[:completed] ? pagelength : epub_location[:page_number]
    unless epub_location[:completed]
      return if pagelength == 1
      page_number -= 1 if page_number == pagelength
    end
    {
      location: page_number,
      unit: MediaLocation::Unit::PAGE_NUMBER,
      timestamp: media_location.consumed_at
    }
  end

  def media_location_compatible?(media_location)
    return false if media_location.nil?

    if listenable? || streamable?
      media_location.unit == MediaLocation::Unit::SECONDS
    elsif epub?
      [MediaLocation::Unit::PAGE_NUMBER, MediaLocation::Unit::PERCENTAGE].include?(media_location.unit)
    elsif readable?
      media_location.unit == MediaLocation::Unit::PAGE_NUMBER
    else
      false
    end
  end

  def content_length
    return duration if listenable? || streamable?
    return 100 if epub?

    pagelength
  end

  def external_folder_id
    ObfuscateIds.encrypt(folder_id) if folder&.alive?
  end

  def thumbnail_url
    return unless streamable? || browser_renderable_image?
    return unless thumbnail.attached?
    # The editor uploads image thumbnails already downscaled, so they skip the variant.
    return cdn_url_for(thumbnail.url) if browser_renderable_image?

    cached_variant_url = Rails.cache.fetch("attachment_product_file_thumbnail_#{thumbnail.id}_variant_url") { thumbnail_variant.url }
    cdn_url_for(cached_variant_url)
  rescue => e
    Rails.logger.warn("ProductFile#thumbnail_url error (#{id}): #{e.class} => #{e.message}")
    cdn_url_for(thumbnail.url)
  end

  def thumbnail_variant
    return unless thumbnail.attached?
    return unless thumbnail.image? && thumbnail.content_type.match?(SUPPORTED_THUMBNAIL_IMAGE_CONTENT_TYPES)

    thumbnail.variant(resize_to_limit: [1280, 720]).processed
  end

  def cannot_be_stamped?
    # The column allows nil values
    stampable_pdf == false
  end

  private
    def classify_product_taxonomy_attributes
      Discover::TaxonomyAttributeClassifier.classify!(link)
    end

    def schedule_rename_in_storage
      return if external_link?
      # a slight delay to allow the new `display_name` to propagate to replica DBs
      RenameProductFileWorker.perform_in(5.seconds, id)
    end

    # A row moved to a key without an extension usually keeps the same bytes (fingerprint reuse), so a
    # type the bytes don't positively identify is left alone: clearing it would unlock stream-only videos.
    def set_filetype_from_content
      return unless s3_extension.empty? && size.to_i.positive?

      head = s3_object.get(range: "bytes=0-#{CONTENT_SNIFF_BYTES - 1}").body.read
      sniffed_filetype = CONTENT_SNIFFED_FILETYPES[Marcel::MimeType.for(StringIO.new(head))]
      determine_and_set_filegroup(sniffed_filetype) if sniffed_filetype
    end

    def reanalyze_moved_file
      schedule_file_analyze
    end

    def detected_type_changed?
      saved_change_to_filetype? && s3? && s3_extension.empty?
    end

    def invalidate_archives_for_detected_type
      link&.invalidate_stale_product_files_archives!(for_files: [self])
    end

    def update_product_filetypes_index
      link.enqueue_index_update_for(["filetypes"])
    end

    def check_pdf_stampability
      # Delayed like the save_files! check, so a worker reading from a replica sees the new type.
      PdfUnstampableNotifierJob.perform_in(5.seconds, link_id)
    end

    def belongs_to_product_or_installment
      return if (link.present? && installment.nil?) || (link.nil? && installment.present?)

      errors.add(:base, "A file needs to either belong to a product or an installment")
    end

    def copy_word_limit_is_in_range
      return if copy_word_limit.nil?
      return if copy_word_limit.to_s.match?(/\A\d+\z/) && copy_word_limit.to_i.between?(1, 100_000)

      errors.add(:base, "Enter a whole number from 1 to 100,000 for words buyers can copy at a time.")
    end

    def set_filegroup
      if filetype == "link"
        self.filegroup = "link"
        return
      end

      extension = s3_extension&.delete(".")
      determine_and_set_filegroup(extension) if extension.present?
    end

    def invalidate_product_cache
      link.invalidate_cache if link.present?
    end

    def delete_transcoded_videos
      transcoded_videos.alive.each(&:mark_deleted!)
    end

    def thumbnail_is_vaild
      return unless thumbnail.attached?

      unless thumbnail.image? && thumbnail.content_type.match?(SUPPORTED_THUMBNAIL_IMAGE_CONTENT_TYPES)
        errors.add(:base, "Please upload a thumbnail in JPG, PNG, or GIF format.")
        return
      end

      if thumbnail.byte_size > MAXIMUM_THUMBNAIL_FILE_SIZE
        errors.add(:base, "Could not process your thumbnail, please upload an image with size smaller than 5 MB.")
      end
    end

    def stamp_existing_pdfs_if_needed
      return if link.nil?
      return unless saved_change_to_pdf_stamp_enabled? && pdf_stamp_enabled?
      return if skip_individual_pdf_stamp_backfill

      BackfillPdfStampsJob.perform_async(link.id)
    end

    def video_file_analysis_completed
      if installment&.published?
        transcode_video(self)
      elsif link&.alive?
        if link.auto_transcode_videos?
          transcode_video(self)
        else
          link.enable_transcode_videos_on_purchase!
        end
      end
    end
end
