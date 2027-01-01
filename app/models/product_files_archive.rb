# frozen_string_literal: true

class ProductFilesArchive < ApplicationRecord
  include ExternalId, S3Retrievable, SignedUrlHelper, Deletable, CdnDeletable

  has_paper_trail

  belongs_to :link, optional: true
  belongs_to :installment, optional: true
  belongs_to :variant, optional: true
  has_and_belongs_to_many :product_files

  attr_writer :requested_by_buyer

  after_create_commit :enqueue_initial_zip_archive!

  state_machine :product_files_archive_state, initial: :queueing do
    before_transition any => :in_progress, do: :set_digest

    event :mark_failed do
      transition all => :failed
    end

    # Distinct from :failed so a deterministic "too large" is not charged against the bundle's
    # retry budget in UrlRedirect#bundle_archive_buildable?, and support can see the reason on the row.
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

  # Longer than the gap before the build's last Sidekiq retry, so a failed row those retries may
  # still turn ready is never replaced.
  FAILED_REBUILD_COOLDOWN = 15.minutes
  # The cooldown doubles with each failure in FAILED_REBUILD_WINDOW, so a ZIP that can never be
  # built settles at one attempt a day however often it is polled.
  MAX_FAILED_REBUILD_COOLDOWN = 24.hours
  FAILED_REBUILD_WINDOW = 1.week
  # Its own worker process, shared with PDF stamping and file transfers but with no payment jobs.
  FOLDER_ARCHIVE_QUEUE = :long
  # Outlasts the build and its Sidekiq retries; each buyer added renews it.
  EMAIL_WAITLIST_TTL = 1.day
  PREPARING_DOWNLOAD_MESSAGE = "We are preparing the file for download. Please try again shortly."

  scope :ready, -> { where(product_files_archive_state: "ready") }
  scope :folder_archives, -> { where.not(folder_id: nil) }
  scope :entity_archives, -> { where(folder_id: nil) }
  scope :post_archives, -> { where.not(installment_id: nil) }
  scope :bundle_archives, -> { entity_archives.where(link_id: Link.is_bundle.select(:id)) }

  delegate :user, to: :with_product_files_owner

  def has_alive_duplicate_files?
    false
  end

  # Skips a bundle's ZIPs with the files of its products: UrlRedirect#bundle_archive serves those.
  def self.latest_ready_entity_archive
    with_files_of_products = bundle_archives.joins(:product_files).where("product_files.link_id <> product_files_archives.link_id")
    entity_archives.alive.ready.where.not(id: with_files_of_products.select(:id)).last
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

  def post_archive?
    installment_id.present?
  end

  def on_demand?
    folder_archive? || post_archive? || link&.is_bundle?
  end

  def with_product_files_owner
    link || installment || variant
  end

  # update_columns skips the PaperTrail version. Bookkeeping, so it never fails the download.
  def record_download!
    update_columns(last_downloaded_at: Time.current)
  rescue StandardError => e
    ErrorNotifier.notify(e, product_files_archive_id: id)
  end

  def self.request_folder_archive(owner, folder_id)
    request_archive(owner, folder_id, owner.product_files_archives.folder_archives.alive.where(folder_id:))
  end

  def self.request_post_archive(post)
    request_archive(post, nil, post.product_files_archives.entity_archives.alive)
  end

  # Returns [ready archive or nil, poll status].
  def self.request_archive(owner, folder_id, alive_archives)
    archive = alive_archives.ready.last
    unless archive
      GenerateProductFilesArchivesJob.enqueue_for(owner, folder_id)
      # The build can finish after the first lookup. Use this row for both the URL and the status.
      archive = alive_archives.last
    end

    # A post can change during a build. Check the exact ZIP we will serve, including one that finished during this poll.
    if archive&.post_archive? && archive.build_finished? && (archive.ready? || archive.digest.present?) &&
       archive.needs_updating?(owner.product_files.alive.includes(:folder))
      archive.mark_deleted!
      GenerateProductFilesArchivesJob.enqueue_for(owner, folder_id)
      archive = nil
    end
    return [archive, { status: "ready", progress: 1.0 }] if archive&.ready?

    status = archive&.build_status
    return [nil, status] if status

    # The reservation can outlive a build that has already failed.
    pending = (archive.nil? || archive.failed_rebuild_due?) && GenerateProductFilesArchivesJob.queued_for?(owner, folder_id)
    [nil, { status: pending ? "preparing" : "failed", progress: nil }]
  end
  private_class_method :request_archive

  # Where a build that has not produced a ZIP stands, for a poll. Nil when it is ready (the caller
  # serves it) or failed with no Sidekiq retry coming.
  def build_status
    case product_files_archive_state
    when "in_progress" then { status: "preparing", progress: build_progress }
    when "queueing" then { status: "preparing", progress: nil }
    when "too_large" then { status: "failed", reason: "too_large", progress: nil }
    end
  end

  # Queued, running, or failed with a Sidekiq retry still to come.
  def building?
    queueing? || in_progress?
  end

  # What the email waitlist waits for: ready, too large, or failed with no retry coming.
  def build_finished?
    ready? || too_large? || failed?
  end

  # Buyers told their ZIP will be emailed. False when Redis is unreachable, so nobody is promised an
  # email that will not come.
  def add_to_email_waitlist(url_redirect)
    $redis.sadd?(email_waitlist_key, url_redirect.id)
    $redis.expire(email_waitlist_key, EMAIL_WAITLIST_TTL.to_i)
    SendProductFilesArchiveEmailsJob.ensure_delivery_check(id)
  rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS => e
    ErrorNotifier.notify(e, product_files_archive_id: id)
    false
  end

  # Called once the build has finished, or its row was deleted (see SendProductFilesArchiveEmailsJob).
  def email_waitlist_later
    return true unless $redis.exists?(email_waitlist_key)

    SendProductFilesArchiveEmailsJob.perform_async(id).present?
  rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS => e
    ErrorNotifier.notify(e, product_files_archive_id: id)
    false
  end

  def waiting_buyer_ids(limit)
    $redis.srandmember(email_waitlist_key, limit).map(&:to_i)
  end

  def remove_waiting_buyer(url_redirect_id)
    $redis.srem(email_waitlist_key, url_redirect_id)
  end

  # Share of the source bytes streamed into the ZIP so far; nil until the build reports.
  def build_progress
    done, total = build_progress_value.to_s.split("/").map(&:to_i)
    return if total.to_i <= 0

    (done.to_f / total).clamp(0.0, 1.0)
  end

  def generate_zip_archive!(delay: nil)
    if on_demand?
      UpdateProductFilesArchiveWorker.set(queue: FOLDER_ARCHIVE_QUEUE).perform_in(delay || 0, id)
    else
      UpdateProductFilesArchiveWorker.perform_in(delay || 5.seconds, id)
    end
  end

  # A failed folder or post ZIP stops blocking a new build once its cooldown has passed.
  def failed_rebuild_due?
    return false unless failed? && (folder_archive? || post_archive?)
    return false if updated_at > FAILED_REBUILD_COOLDOWN.ago

    failures = self.class.where(link_id:, variant_id:, installment_id:, folder_id:, product_files_archive_state: "failed")
                         .where(updated_at: FAILED_REBUILD_WINDOW.ago..).count
    cooldown = [FAILED_REBUILD_COOLDOWN * 2**(failures.clamp(1, 10) - 1), MAX_FAILED_REBUILD_COOLDOWN].min
    updated_at <= cooldown.ago
  end

  # Overrides S3Retrievable s3_directory_uri
  def s3_directory_uri
    return unless s3?
    s3_url.split("/")[4, 4].join("/")
  end

  def set_url_if_not_present
    self.url ||= construct_url
  end

  def download_filename
    # A post rename changes the download name without moving the ZIP in storage.
    post_archive? ? File.basename(construct_url) : s3_filename
  end

  def needs_updating?(new_product_files)
    new_files = new_product_files.archivable
    existing_files = product_files.archivable

    return true if rich_content_provider.nil? && (new_files.size != existing_files.size || new_files.in_order != existing_files.in_order)
    return true if archivable_files_changed?(new_files)

    # Update if folder / file renamed or files re-arranged into different folders
    digest != digest_for_files(new_files)
  end

  def digest_for_files(files)
    rich_content_files = rich_content_provider&.map_rich_content_files_and_folders
    file_list = if rich_content_files.blank?
      files.map do |file|
        parts = []
        parts << file.url if post_archive?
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
    def email_waitlist_key
      "product_files_archive:email_waitlist:#{id}"
    end

    def build_progress_value
      $redis.get(UpdateProductFilesArchiveWorker.progress_key(id))
    rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS
      nil
    end

    def enqueue_initial_zip_archive!
      generate_zip_archive!
    rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS
      if folder_archive? || post_archive? || @requested_by_buyer
        # Buyer polls retry failed rows. A bundle edit retries its own queueing row after commit.
        with_lock { mark_failed! if alive? && queueing? }
      end
      raise
    end

    # The rich content digest names every embedded file, whether or not it can be zipped, so it
    # does not change when a file is switched to or from stream-only.
    def archivable_files_changed?(new_files)
      rich_content_files = rich_content_provider&.map_rich_content_files_and_folders
      return false if rich_content_files.blank?

      rich_content_files = rich_content_files.select { |_, info| info[:folder_id] == folder_id } if folder_archive?
      (product_files.ids & rich_content_files.keys).sort != (new_files.map(&:id) & rich_content_files.keys).sort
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
