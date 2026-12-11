# frozen_string_literal: true

class ProductFilesArchive < ApplicationRecord
  include ExternalId, S3Retrievable, SignedUrlHelper, Deletable, CdnDeletable

  has_paper_trail

  belongs_to :link, optional: true
  belongs_to :installment, optional: true
  belongs_to :variant, optional: true
  has_and_belongs_to_many :product_files

  after_create_commit :generate_zip_archive!

  state_machine :product_files_archive_state, initial: :queueing do
    before_transition any => :in_progress, do: :set_digest

    event :mark_failed do
      transition all => :failed
    end

    # Distinct from :failed so a deterministic "too large" is not charged against the bundle's
    # retry budget in UrlRedirect#ensure_bundle_archive_for, and support can see the reason on the row.
    event :mark_too_large do
      transition all => :too_large
    end

    event :mark_in_progress do
      transition all => :in_progress
    end

    event :mark_ready do
      transition [:in_progress] => :ready
    end
  end

  validate :belongs_to_product_or_installment_or_variant

  has_s3_fields :url

  scope :ready, -> { where(product_files_archive_state: "ready") }
  scope :folder_archives, -> { where.not(folder_id: nil) }
  scope :entity_archives, -> { where(folder_id: nil) }

  delegate :user, to: :with_product_files_owner

  def has_alive_duplicate_files?
    false
  end

  def self.latest_ready_entity_archive
    entity_archives.alive.ready.last
  end

  def self.latest_ready_folder_archive(folder_id)
    folder_archives.alive.ready.where(folder_id:).last
  end

  def has_cdn_url?
    url&.starts_with?(S3_BASE_URL)
  end

  def folder_archive?
    folder_id.present?
  end

  def with_product_files_owner
    link || installment || variant
  end

  # What the download page and the editor poll for a folder ZIP. A folder with no alive row either
  # has a build queued or cannot be zipped (one archivable file, content at the other level).
  def self.folder_poll_status(owner, folder_id, ready:)
    return { status: "ready", progress: 1.0 } if ready

    archive = owner.product_files_archives.folder_archives.alive.where(folder_id:).last
    state = archive&.product_files_archive_state
    return { status: "preparing", progress: archive.build_progress } if state == "in_progress"

    preparing = case state
                when "queueing" then true
                when "failed" then archive.build_retry_pending?
                when "too_large" then false
                else GenerateProductFilesArchivesJob.queued_for?(owner, folder_id)
    end
    { status: preparing ? "preparing" : "failed", progress: nil }
  end

  # Share of the source bytes streamed into the ZIP so far; nil until the build reports.
  def build_progress
    done, total = build_progress_value.to_s.split("/").map(&:to_i)
    return if total.to_i <= 0

    (done.to_f / total).clamp(0.0, 1.0)
  end

  # The worker marks a row failed before Sidekiq retries it, so "failed" alone is not final.
  def build_retry_pending?
    build_progress_value == UpdateProductFilesArchiveWorker::RETRYING
  end

  def generate_zip_archive!
    # Folder ZIPs are built only when someone asks, so that person is waiting on this one.
    worker = folder_archive? ? UpdateProductFilesArchiveWorker.set(queue: :default) : UpdateProductFilesArchiveWorker
    worker.perform_in(5.seconds, id)
  end

  # Overrides S3Retrievable s3_directory_uri
  def s3_directory_uri
    return unless s3?
    s3_url.split("/")[4, 4].join("/")
  end

  def set_url_if_not_present
    self.url ||= construct_url
  end

  def needs_updating?(new_product_files)
    new_files = new_product_files.archivable
    existing_files = product_files.archivable

    return true if rich_content_provider.nil? && (new_files.size != existing_files.size || new_files.in_order != existing_files.in_order)

    # Update if folder / file renamed or files re-arranged into different folders
    digest != digest_for_files(new_files)
  end

  def digest_for_files(files)
    rich_content_files = rich_content_provider&.map_rich_content_files_and_folders
    file_list = if rich_content_files.blank?
      files.map do |file|
        parts = []
        parts.concat([file.link&.external_id, file.link&.name]) if bundle_purchase_archive?
        parts.concat([file.folder&.external_id, file.folder&.name, file.external_id, file.name_displayable&.then { "#{_1}#{file.detected_extension}" }])
        parts.compact.join("/")
      end.sort
    else
      rich_content_files = rich_content_files.select { |key, value| value[:folder_id] == folder_id } if folder_archive?
      detected_extensions = files.to_h { [_1.id, _1.detected_extension] }
      rich_content_files.map do |file_id, info|
        page_info = folder_archive? ? [] : [info[:page_id], info[:page_title]]
        page_info.concat([info[:folder_id], info[:folder_name], info[:file_id], info[:file_name]&.then { "#{_1}#{detected_extensions[file_id]}" }]).flatten.compact.join("/")
      end.sort
    end

    Digest::SHA1.hexdigest(file_list.join("\n"))
  end

  def rich_content_provider
    return if bundle_purchase_archive?

    link || variant
  end

  def bundle_purchase_archive?
    return false unless link&.is_bundle?

    if product_files.loaded?
      product_files.any? { _1.link_id != link_id }
    else
      product_files.where.not(link_id:).exists?
    end
  end

  private
    def build_progress_value
      $redis.get(UpdateProductFilesArchiveWorker.progress_key(id))
    rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS
      nil
    end

    def set_digest
      self.digest = digest_for_files(product_files.archivable)
    end

    def belongs_to_product_or_installment_or_variant
      return if [link, installment, variant].compact.length == 1

      errors.add(:base, "A product files archive needs to belong to an installment, a product or a variant")
    end

    def construct_url
      archive_filename = (folder_archive? ? (rich_content_provider.rich_content_folder_name(folder_id).presence || "Untitled") : with_product_files_owner.name).gsub(/\s+/, "_").tr("/", "-")
      s3_key = ["attachments_zipped", with_product_files_owner.user.external_id,
                with_product_files_owner.external_id, external_id, archive_filename].join("/")
      url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{s3_key}"
      # NOTE: Total url length must be 255 characters or less to fit MySQL column
      url.first(251) + ".zip"
    end
end
