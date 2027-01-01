# frozen_string_literal: true

class UrlRedirect < ApplicationRecord
  include ExternalId
  include SecureExternalId
  include SignedUrlHelper
  include FlagShihTzu

  # Note: SendPostBlastEmailsJob bypasses all validations and callbacks when creating records.
  before_validation :set_token
  validates :token, uniqueness: { case_sensitive: true }, presence: true
  belongs_to :purchase, optional: true
  belongs_to :link, optional: true
  belongs_to :installment, optional: true
  belongs_to :subscription, optional: true
  belongs_to :preorder, optional: true
  belongs_to :imported_customer, optional: true
  has_many :stamped_pdfs
  has_many :alive_stamped_pdfs, -> { alive }, class_name: "StampedPdf"
  has_many :product_file_download_grants, dependent: :delete_all

  delegate :rental_expired?, to: :purchase, allow_nil: true

  has_flags 1 => :has_been_seen,
            2 => :admin_generated,
            3 => :is_rental,
            4 => :is_done_pdf_stamping,
            # Set by a download click while a checkout stamp already holds the purchase lock.
            # A cache entry expires and can be evicted before that job reads it, so the promise
            # to email the buyer lives on this row until the mail is enqueued.
            5 => :files_ready_notification_requested,
            # Set when that mail is enqueued, so the stamp job and its follower cannot both send.
            # A new click clears it; otherwise the second sender would treat the first send as done
            # and drop a request that arrived after the first sender already checked.
            6 => :files_ready_notification_enqueued,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  TIME_TO_WATCH_RENTED_PRODUCT_AFTER_PURCHASE = 30.days
  TIME_TO_WATCH_RENTED_PRODUCT_AFTER_FIRST_PLAY = 72.hours
  FAKE_VIDEO_URL_GUID_FOR_OBFUSCATION = "ef64f2fef0d6c776a337050020423fc0"
  GUID_GETTER_FROM_S3_URL_REGEX = %r{attachments/(.*)/original}
  BUNDLE_ARCHIVE_FAILED_RETRY_COOLDOWN = 24.hours
  BUNDLE_ARCHIVE_MAX_TOO_LARGE_RETRY_COOLDOWN = 1.week
  BUNDLE_ARCHIVE_MAX_FAILED_ATTEMPTS = 3
  # A bundle ZIP over the folder ZIP cap takes minutes to build, longer than a buyer will watch the
  # progress card, so its link is emailed as well. Decided from recorded file sizes.
  BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES = UpdateProductFilesArchiveWorker::PRODUCT_FILES_ARCHIVE_FILE_SIZE_LIMIT
  # Public: If one exists, returns the product that this UrlRedirect is associated to, directly or indirectly. Otherwise nil is returned.
  def referenced_link
    if purchase.present?
      purchase.link
    elsif imported_customer.present?
      imported_customer.link
    elsif link.present?
      link
    elsif installment.present?
      installment.link
    end
  end

  # A cancellation post can arrive after the member loses access to the product.
  private def use_installment_files?
    installment.present? && (installment.has_files? || installment.member_cancellation_trigger? ||
      (subscription_id.present? && !subscription&.grant_access_to_product?))
  end

  # Public: Returns the WithProductFiles object that has the content that this UrlRedirect is responsible for delivering.
  def with_product_files
    return installment if use_installment_files?

    return first_purchased_variant if has_purchased_variants_from_categories_with_files? || has_purchased_variants_from_categories_with_rich_content?

    referenced_link
  end

  def rich_content_json
    json = rich_content_provider&.rich_content_json

    commission = purchase&.commission
    if commission&.is_completed?
      json ||= []
      json << (
        {
          id: "",
          page_id: "",
          title: "Downloads",
          variant_id: nil,
          description: {
            type: "doc",
            content: commission.files.map do |file|
              {
                type: "fileEmbed",
                attrs: {
                  id: file.signed_id,
                }
              }
            end,
          },
          updated_at: commission.updated_at,
        }
      )
    end

    json
  end

  def has_embedded_posts?
    rich_content_provider&.alive_rich_contents&.any?(&:has_posts?) || false
  end

  def entity_archive
    return bundle_archive if purchase&.is_bundle_purchase?
    return if with_product_files.has_stampable_pdfs?

    product_files_archives.latest_ready_entity_archive
  end

  # The bundle's ready ZIP, if there is one. Reading it never starts a build: request_bundle_archive does.
  def bundle_archive
    return unless purchase&.is_bundle_purchase?

    bundle_files = bundle_archive_product_files
    return if bundle_files.empty?

    matching_bundle_archives(bundle_files).select(&:ready?).last
  end

  # A buyer asked for the bundle ZIP: start a build if none is ready or running, and say where it
  # stands. A build over BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES of recorded file sizes also puts this buyer
  # on its email waitlist, and the status says so with `email: true`.
  # Returns [ready archive or nil, poll status].
  def request_bundle_archive(email_promised: false, retry_failed: true)
    bundle_files = bundle_archive_product_files.load
    return [nil, { status: "failed", progress: nil }] if bundle_files.empty?

    archives = matching_bundle_archives(bundle_files)
    # ensure_bundle_archive_for checks again under the bundle's row lock; checking first keeps a
    # poll off that lock while a build runs.
    if bundle_archive_buildable?(archives, retry_failed:)
      ensure_bundle_archive_for(bundle_files, retry_failed:)
      archives = matching_bundle_archives(bundle_files)
    end
    ready_archive = archives.select(&:ready?).last
    return [ready_archive, { status: "ready", progress: 1.0 }] if ready_archive

    build = archives.max_by(&:id)
    status = build&.build_status || { status: "failed", progress: nil }
    if status[:status] == "preparing" && (email_promised || bundle_files.sum { _1.size.to_i } > BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES)
      return [nil, status] unless build.add_to_email_waitlist(self)

      # A worker can finish or replace the build before the buyer joins its waitlist.
      build.reload
      build.email_waitlist_later if build.build_finished? || build.deleted?

      status = status.merge(email: true)
    end
    [nil, status]
  end

  def folder_archive(folder_id)
    request_folder_archive(folder_id).first
  end

  # Returns [ready archive or nil, poll status], like request_folder_archive.
  def request_post_archive
    post = with_product_files
    return [nil, { status: "failed", progress: nil }] unless post.is_a?(Installment) && post.post_archive_buildable?

    ProductFilesArchive.request_post_archive(post)
  end

  def request_folder_archive(folder_id)
    return [nil, { status: "failed", progress: nil }] if with_product_files.has_stampable_pdfs?

    ProductFilesArchive.request_folder_archive(archive_owner, folder_id)
  end

  # Set by .preload_alive_product_files! so that serializing many url redirects in one
  # request (mobile purchases list/search) does not run the file queries once per row.
  attr_writer :cached_alive_product_files

  def alive_product_files
    return @cached_alive_product_files if @cached_alive_product_files

    @cached_alive_product_files =
      if use_installment_files?
        installment.product_files.alive.in_order
      elsif rich_content_provider.present?
        embedded_ids = rich_content_provider.alive_rich_contents.flat_map(&:embedded_product_file_ids_in_order).uniq
        if embedded_ids.any?
          rich_content_provider.product_files.alive.where(id: embedded_ids).ordered_by_ids(embedded_ids)
        else
          rich_content_provider.product_files.alive.in_order
        end
      elsif purchase.present? && has_purchased_variants_from_categories_with_files?
        file_ids = purchase.variant_attributes.reduce([]) do |all_file_ids, version_option|
          all_file_ids + version_option.product_files.alive.pluck(:id)
        end.uniq
        ProductFile.where(id: file_ids).in_order
      else
        referenced_link&.product_files&.alive&.in_order || ProductFile.none
      end

    @cached_alive_product_files
  end

  # Holds the folder ZIPs this buyer gets: their version when content is per version, else the product.
  def archive_owner
    rich_content_provider.presence || with_product_files
  end

  def product_files_archives
    @_cached_product_files_archives ||= archive_owner.product_files_archives
  end

  # The bundle's own files live on the parent link. A bundle without a page of its own (see
  # `Link#has_bundle_page?`) has no Library card once a member row survives, so there this ZIP is the
  # only surface left that can deliver them.
  def bundle_archive_product_files
    return ProductFile.none unless purchase&.is_bundle_purchase?

    file_ids = ([self] + bundle_member_redirects).flat_map do |url_redirect|
      next [] unless url_redirect.with_product_files.is_downloadable?

      url_redirect.alive_product_files.filter_map { _1.id if _1.archivable? && !_1.must_be_pdf_stamped? }
    end.uniq

    ProductFile.where(id: file_ids).in_order
  end

  # The bundle ZIP is shared, so it leaves out stream-only files and per-buyer stamped PDFs even when
  # this buyer was granted them.
  # No `is_downloadable?` gate here: a member whose files are all stream-only still holds the grant.
  def bundle_archive_omits_granted_files?
    return false unless purchase&.is_bundle_purchase?

    ([self] + bundle_member_redirects).any? do |url_redirect|
      url_redirect.alive_product_files.any? { (!_1.archivable? || _1.must_be_pdf_stamped?) && url_redirect.is_file_downloadable?(_1) }
    end
  end

  def matching_bundle_archives(bundle_files)
    bundle_file_ids = bundle_files.map(&:id).sort
    digest_probe = product_files_archives.new
    digest_probe.product_files = bundle_files
    expected_digest = digest_probe.digest_for_files(bundle_files)
    product_files_archives.entity_archives.alive.where(digest: [nil, expected_digest]).includes(:product_files).select do |archive|
      archive.product_files.map(&:id).sort == bundle_file_ids && (archive.digest.blank? || !archive.needs_updating?(bundle_files))
    end
  end

  # Whether a new bundle ZIP build may start: none is running, waiting for a retry, or ready, and the
  # failed-attempt budget and retry cooldowns allow another.
  def bundle_archive_buildable?(matching_archives, retry_failed: true)
    # After a terminal failure, the email job can still start a ZIP for a new version of the bundle.
    return matching_archives.empty? unless retry_failed
    return false if matching_archives.any? { |archive| archive.ready? || archive.building? }

    failed_archives = matching_archives.select(&:failed?)
    return false if failed_archives.size >= BUNDLE_ARCHIVE_MAX_FAILED_ATTEMPTS

    # Too-large archives stay off the failure budget so a raised cap can heal the bundle, but their
    # retry window doubles per attempt up to a week. Only a too-large LATEST attempt picks that window,
    # so an old oversized row cannot hold back a later build that failed for another reason.
    too_large_archives = matching_archives.select(&:too_large?)
    latest_attempt = (failed_archives + too_large_archives).max_by(&:id)
    latest_attempt_at = (failed_archives + too_large_archives).map(&:updated_at).compact.max
    return true if latest_attempt_at.nil?

    retry_cooldown_seconds = if latest_attempt&.too_large?
      [BUNDLE_ARCHIVE_FAILED_RETRY_COOLDOWN.to_i * 2**(too_large_archives.size - 1), BUNDLE_ARCHIVE_MAX_TOO_LARGE_RETRY_COOLDOWN.to_i].min
    elsif failed_archives.size >= 2
      BUNDLE_ARCHIVE_FAILED_RETRY_COOLDOWN.to_i
    end
    !(retry_cooldown_seconds && latest_attempt_at > retry_cooldown_seconds.seconds.ago)
  end

  # Why the buyer cannot get a bundle ZIP, or nil when a ready, running or new build can serve them.
  def bundle_archive_unavailable_reason(matching_archives)
    return if matching_archives.any? { _1.ready? || _1.building? } || bundle_archive_buildable?(matching_archives)

    matching_archives.max_by(&:id).too_large? ? "too_large" : "failed"
  end

  # Whether the bundle's own page offers its ZIP. A build over the size limit can only fail, which is
  # what a bundle that hands over one big archive of the seller's own would run into on every click.
  def bundle_archive_offered?
    # The ZIP of a seller's test purchase would leave out the products: `visible_in_library` does too.
    return false if purchase&.test_successful?

    bundle_files = bundle_archive_product_files.load
    return false if bundle_files.empty?
    return false if bundle_files.sum { _1.size.to_i } > UpdateProductFilesArchiveWorker::BUNDLE_ARCHIVE_FILE_SIZE_LIMIT

    bundle_archive_unavailable_reason(matching_bundle_archives(bundle_files)).nil?
  end

  def ensure_bundle_archive_for(bundle_files, retry_failed:)
    owner = rich_content_provider.presence || with_product_files
    owner.with_lock do
      return unless bundle_archive_buildable?(matching_bundle_archives(bundle_files), retry_failed:)

      product_files_archive = product_files_archives.new(requested_by_buyer: true)
      product_files_archive.product_files = bundle_files
      product_files_archive.digest = product_files_archive.digest_for_files(bundle_files)
      product_files_archive.save!
      product_files_archive.set_url_if_not_present
      product_files_archive.save!
    end
  end

  def seller
    with_product_files.user
  end

  def redirect_or_s3_location
    if preorder.present?
      signed_download_url_for_s3_key_and_filename(preorder.preorder_link.s3_key, preorder.preorder_link.s3_filename)
    elsif alive_product_files.count == 1
      file = alive_product_files.first
      # /r/ would otherwise sign the original upload while the stamp is still running.
      if file.must_be_pdf_stamped? && missing_stamped_pdf?(file)
        download_page_url
      else
        signed_location_for_file(file)
      end
    else
      download_page_url
    end
  end

  # allow_unstamped is the seller editor only. A buyer fetch must not receive the
  # original upload while the watermarked copy is still missing.
  def signed_location_for_file(product_file, allow_unstamped: false)
    return product_file.url if product_file.external_link?
    s3_retrievable = product_file
    if product_file.must_be_pdf_stamped?
      stamped_s3_retrievable = alive_stamped_pdfs.where(product_file_id: product_file.id).first
      if stamped_s3_retrievable.present?
        s3_retrievable = stamped_s3_retrievable
      elsif !allow_unstamped
        return nil
      end
    end
    s3_key = s3_retrievable.s3_key
    s3_filename = s3_retrievable.s3_filename
    # A stamped copy of a file typed from its bytes is stored without an extension too.
    s3_filename += File.extname(product_file.filename_with_extension) if s3_retrievable.s3_extension.blank?
    signed_download_url_for_s3_key_and_filename(s3_key, s3_filename, is_video: product_file.streamable?)
  end

  def product_file(product_file_external_id)
    return if product_file_external_id.blank?

    files = alive_product_files
    return files.find { _1.external_id == product_file_external_id } if files.is_a?(Array)

    files.find_by_external_id(product_file_external_id)
  end

  def missing_stamped_pdf?(product_file)
    !alive_stamped_pdfs.where(product_file_id: product_file.id).exists?
  end

  def url
    "#{PROTOCOL}://#{DOMAIN}/r/#{token}"
  end

  def download_page_url
    "#{PROTOCOL}://#{DOMAIN}/d/#{token}"
  end

  def read_url
    "#{PROTOCOL}://#{DOMAIN}/read/#{token}"
  end

  def stream_url
    "#{PROTOCOL}://#{DOMAIN}/s/#{token}"
  end

  def mark_as_seen
    # save! would write this instance's flags integer and undo a notification bit
    # set by update_all earlier in the same request.
    bit = self.class.flag_mapping.fetch("flags").fetch(:has_been_seen).to_i
    self.class.where(id:).update_all(["flags = COALESCE(flags, 0) | ?, updated_at = ?", bit, Time.current])
    reload
  end

  def mark_unseen
    self.has_been_seen = false
    save!
  end

  def smil_xml_for_product_file(product_file)
    smil_xml = ::Builder::XmlMarkup.new

    smil_xml.smil do |smil|
      smil.body do |body|
        body.switch do |switch|
          s3_path = product_file.s3_key
          switch.video(src: signed_cloudfront_url(s3_path, is_video: true))
        end
      end
    end
  end

  def video_files_playlist(initial_product_file)
    video_files_playlist = { playlist: [], index_to_play: 0 }

    streamable_files = alive_product_files.select(&:streamable?)
    return video_files_playlist if streamable_files.empty?

    # Building the playlist needs each video's subtitle tracks and the viewer's
    # last-watched position. Loading those inside the per-file loop issues one
    # subtitle_files query and one media_locations query per video (the N+1
    # Sentry flags on UrlRedirectsController#stream), so bulk-load both up
    # front: one query for all subtitle files, one for all media locations.
    ActiveRecord::Associations::Preloader.new(records: streamable_files, associations: :alive_subtitle_files).call
    # This deliberately doesn't reuse latest_media_locations_by_product_file_id: that
    # lookup returns nothing whenever the url_redirect belongs to an installment, but an
    # installment redirect whose installment has no alive files serves the PRODUCT's
    # files (see alive_product_files), and those videos do record watch positions. The
    # eligibility that matters is the file's, checked per file in the loop below —
    # matching the guard ProductFile#latest_media_location_for applied before this
    # bulk lookup replaced it.
    media_locations_by_file =
      purchase.present? ? MediaLocation.max_consumed_at_by_file(purchase_id: purchase.id).index_by(&:product_file_id) : {}

    streamable_files.each do |product_file|
      video_url, guid = html5_video_url_and_guid_for_product_file(product_file)
      video_data = { sources: [hls_playlist_or_smil_xml_path(product_file), video_url] }
      video_data[:guid] = guid
      video_data[:title] = product_file.name_displayable
      # Caption tracks point at our own serve-time SRT→VTT conversion endpoint
      # (subtitle_file_vtt) instead of a signed S3 URL to the raw uploaded file.
      # iOS Safari renders side-loaded captions with WebKit's native renderer no
      # matter how the player is configured, and misplaces cues that lack
      # explicit VTT position settings at the right edge of the video — see the
      # controller action and https://github.com/antiwork/gumroad/issues/6043.
      # Reads the preloaded alive_subtitle_files association (not
      # subtitle_files.alive) to keep this loop free of per-file queries.
      video_data[:tracks] = product_file.alive_subtitle_files.map do |subtitle_file|
        {
          file: Rails.application.routes.url_helpers.url_redirect_subtitle_file_vtt_path(token, product_file.external_id, subtitle_file.external_id),
          label: subtitle_file.language,
          kind: "captions"
        }
      end
      video_data[:external_id] = product_file.try(:external_id)
      video_data[:latest_media_location] =
        if product_file.link_id.present? && product_file.installment_id.nil?
          media_locations_by_file[product_file.id].as_json
        end
      video_data[:content_length] = product_file.content_length

      video_files_playlist[:playlist] << video_data
      video_files_playlist[:index_to_play] = video_files_playlist[:playlist].size.pred if product_file == initial_product_file
    end
    video_files_playlist
  end

  def html5_video_url_and_guid_for_product_file(product_file)
    video_url = signed_video_url(product_file)

    # We replace the GUID of the video URL with a fake guid and put the resulting URL in the DOM, along with the real GUID.
    # On the client-side we do the opposite replacement and generate the real URL in js and pass that to the video player.
    # This way we won't have the signed URL for the video file in the DOM. This simply makes it somewhat harder to download the video file.
    guid = video_url[GUID_GETTER_FROM_S3_URL_REGEX, 1]
    # A key outside the attachments/<guid>/original layout leaves nothing to obfuscate, and
    # sub(nil, …) raises — which would cost the whole playlist, not just this file's guid.
    return [video_url, guid] if guid.blank?

    [video_url.sub(guid, FAKE_VIDEO_URL_GUID_FOR_OBFUSCATION), guid]
  end

  def hls_playlist_or_smil_xml_path(product_file)
    path_method = if hls_rendition_available?(product_file)
      :hls_playlist_for_product_file_path
    else
      :url_redirect_smil_for_product_file_path
    end
    Rails.application.routes.url_helpers.public_send(path_method, token, product_file.external_id)
  end

  # is_transcoded_for_hls is a cache of "an alive, completed HLS rendition exists" and can be stale: a
  # rendition completed without the completion callbacks (see create_hls_transcode_job) leaves it false,
  # and the legacy SMIL fallback it selects never plays. Ask the rendition itself, as the mobile API does.
  def hls_rendition_available?(product_file)
    product_file.is_transcoded_for_hls || product_file.completed_hls_rendition?
  end

  # Casting (Chromecast, AirPlay) hands the stream to a device that fetches it itself, with none of
  # the buyer's cookies, so it cannot use the playlist routes above, which check the buyer's session.
  # This answers a URL such a device can fetch: for an HLS rendition, a playlist route that takes an
  # encrypted, expiring token naming this url_redirect in place of the session; otherwise the signed
  # file URL the player already falls back to. The token is handed out only by
  # UrlRedirectsController#cast_source, behind the same checks as the page, and the playlist route
  # re-checks that access has not ended on every fetch.
  CAST_TOKEN_SCOPE = "video_cast"
  # A device can ask for the playlist again at any point of a film, pauses included, so the link lives
  # as long as the signed segment URLs inside the playlist.
  CAST_TOKEN_VALID_FOR = SignedUrlHelper::SIGNED_VIDEO_URL_VALID_FOR

  def cast_source_for(product_file)
    unless hls_rendition_available?(product_file)
      url = signed_location_for_file(product_file)
      return url.present? ? { url:, content_type: "video/mp4" } : nil
    end

    url = Rails.application.routes.url_helpers.video_cast_playlist_url(
      cast_token,
      product_file.external_id,
      host: DOMAIN,
      protocol: PROTOCOL,
    )
    { url:, content_type: "application/x-mpegurl" }
  end

  # Behind a flag on the seller while casting is new.
  def video_casting_enabled?
    seller = referenced_link&.user
    seller.present? && Feature.active?(:video_casting, seller)
  end

  def cast_token
    secure_external_id(scope: CAST_TOKEN_SCOPE, expires_at: CAST_TOKEN_VALID_FOR.from_now)
  end

  def self.find_by_cast_token(token)
    find_by_secure_external_id(token, scope: CAST_TOKEN_SCOPE)
  end

  # Every way a buyer's access to this content ends after it was granted: a rental that ran out, a
  # refund, an open chargeback, revoked access, or a membership that no longer grants the product.
  def access_ended?
    return true if rental_expired?
    return false if purchase.nil?

    purchase.stripe_refunded ||
      (purchase.chargeback_date.present? && !purchase.chargeback_reversed) ||
      purchase.is_access_revoked ||
      !purchase.subscription_grants_access?
  end

  def signed_video_url(s3_retrievable)
    signed_download_url_for_s3_key_and_filename(s3_retrievable.s3_key, s3_retrievable.s3_filename, is_video: true)
  end

  def product_json_data(include_product_updates: true)
    link_data = referenced_link&.as_json(mobile: true) || {}
    result = link_data.merge(url_redirect_external_id: external_id, url_redirect_token: token)
    purchase = self.purchase
    access_lapsed = purchase && (!purchase.subscription_grants_access? || (purchase.subscription.present? && !purchase.subscription.alive?))
    result[:file_data] = product_file_json_data_for_mobile unless access_lapsed
    if purchase
      result[:purchase_id] = purchase.external_id
      result[:purchased_at] = purchase.created_at
      result[:user_id] = purchase.purchaser.external_id if purchase.purchaser
      result[:product_updates_data] = purchase.update_json_data_for_mobile if include_product_updates
      result[:is_archived] = purchase.is_archived
      result[:custom_delivery_url] = nil # Deprecated
    end
    result
  end

  def product_unique_permalink
    referenced_link.unique_permalink
  end

  def is_file_downloadable?(product_file)
    return false if product_file.external_link?
    # Checked before the grant: a rental's window is the product, and downloading would outlast it.
    return false if product_file.streamable? && is_rental
    return true unless product_file.stream_only?

    download_granted_for?(product_file)
  end

  # True only for the file this buyer was granted, so one buyer's download never reopens the
  # seller's per-file flag for anyone else.
  def download_granted_for?(product_file)
    return false if product_file.id.blank?

    granted_product_file_ids.include?(product_file.id)
  end

  def mark_rental_as_viewed!
    update!(rental_first_viewed_at: Time.current) if is_rental && rental_first_viewed_at.nil?
  end

  # Mobile specific methods

  # Set by .preload_latest_media_locations! so that serializing many url redirects
  # in one request (mobile purchases list/search) reads media locations from a
  # single batched query instead of one max_consumed_at_by_file query per purchase.
  attr_writer :cached_latest_media_locations_by_product_file_id

  # Batch-loads the per-file latest media locations for all the given url redirects
  # in one query and caches them on each instance, so the per-instance
  # latest_media_locations_by_product_file_id call below doesn't hit the database.
  def self.preload_latest_media_locations!(url_redirects)
    eligible = url_redirects.select { |ur| ur.purchase_id.present? && ur.installment_id.nil? }
    return if eligible.empty?

    by_purchase = MediaLocation.max_consumed_at_by_file_for_purchases(purchase_ids: eligible.map(&:purchase_id).uniq)
                               .group_by(&:purchase_id)
    eligible.each do |url_redirect|
      locations = by_purchase[url_redirect.purchase_id] || []
      url_redirect.cached_latest_media_locations_by_product_file_id = locations.index_by(&:product_file_id)
    end
  end

  # Batch-loads the alive product files for all the given url redirects in a bounded
  # number of queries and caches them on each instance, so serializing a page of the
  # mobile library does not run the file queries (plain, rich content, variant and
  # product fallback branches of #alive_product_files) once per row. Redirects of
  # installments are left to the per-instance path.
  def self.preload_alive_product_files!(url_redirects)
    eligible = url_redirects.select { |ur| ur.installment_id.nil? && ur.purchase.present? }
    return if eligible.empty?

    purchases = eligible.map(&:purchase).uniq
    ActiveRecord::Associations::Preloader.new(
      records: purchases,
      associations: {
        link: [:ordered_alive_product_files, :alive_rich_contents, :alive_variants],
        variant_attributes: [:product_files, :alive_rich_contents],
      }
    ).call

    # Only a Variant reaches its product through variant_category; a Sku stores it on
    # link_id and has no such association, so the category branch is preloaded over the
    # picked Variants alone. Loading it for every variant_attribute raises
    # AssociationNotFoundError for any purchase that carries a Sku — which the default
    # SKU of a physical product puts there — and fails the whole library page.
    variants = purchases.flat_map(&:variant_attributes).select { _1.is_a?(Variant) }.uniq
    if variants.any?
      ActiveRecord::Associations::Preloader.new(
        records: variants,
        associations: [{ variant_category: [:link, { variants: [:product_files, :alive_rich_contents] }] }]
      ).call
    end

    eligible.each do |url_redirect|
      url_redirect.cached_alive_product_files = url_redirect.send(:alive_product_files_from_preloaded)
    end
  end

  # Set by .preload_download_grants! so that serializing many url redirects in one
  # request (mobile purchases list/search) reads the per-buyer download grants
  # from a single batched query instead of one per purchase row.
  attr_writer :cached_granted_product_file_ids

  # Batch-loads the per-buyer download grants for all the given url redirects in one
  # query and caches the granted product file ids on each instance, so the per-instance
  # granted_product_file_ids lookup below doesn't hit the database. A redirect without
  # grants gets an empty set, so it does not run its own query either.
  def self.preload_download_grants!(url_redirects)
    return if url_redirects.empty?

    granted_product_file_ids_by_redirect_id = ProductFileDownloadGrant
      .where(url_redirect_id: url_redirects.map(&:id))
      .pluck(:url_redirect_id, :product_file_id)
      .group_by(&:first)

    url_redirects.each do |url_redirect|
      url_redirect.cached_granted_product_file_ids =
        (granted_product_file_ids_by_redirect_id[url_redirect.id] || []).map(&:last).to_set
    end
  end

  def product_file_json_data_for_mobile
    media_locations = latest_mobile_media_locations_by_product_file_id
    alive_product_files.map do |file|
      mobile_product_file_json_data(
        file,
        media_locations_by_file: media_locations[:native],
        epub_locations_by_file: media_locations[:epub]
      )
    end
  end

  def mobile_product_file_json_data(file, media_locations_by_file: nil, epub_locations_by_file: nil)
    product_file_mobile_json_data = file.mobile_json_data
    if is_file_downloadable?(file)
      download_url = Rails.application.routes.url_helpers.api_mobile_download_product_file_url(token,
                                                                                               file.external_id,
                                                                                               host: UrlService.api_domain_with_protocol)
      download_url += "?mobile_token=#{Api::Mobile::BaseController::MOBILE_TOKEN}"
      product_file_mobile_json_data[:download_url] = download_url
    end
    media_locations = if media_locations_by_file
      { native: media_locations_by_file[file.id], epub: epub_locations_by_file&.[](file.id) }
    else
      latest_mobile_media_locations_for(file)
    end
    product_file_mobile_json_data[:latest_media_location] = file.media_location_for_mobile(media_locations[:native])
    product_file_mobile_json_data[:latest_epub_location] = file.epub_location_for_mobile(media_locations[:epub])
    # Native readers still report EPUB spine/page positions. Keep their
    # denominator stable while the CFI-aware web reader uses percentage length.
    product_file_mobile_json_data[:content_length] = file.epub? ? file.pagelength : file.content_length
    product_file_mobile_json_data[:streaming_url] = Rails.application.routes.url_helpers.api_mobile_stream_video_url(token, file.external_id, host: UrlService.api_domain_with_protocol) if file.streamable?
    product_file_mobile_json_data[:external_link_url] = file.url if file.external_link?
    product_file_mobile_json_data
  end

  def self.generate_new_token
    SecureRandom.hex
  end

  def enqueue_job_to_regenerate_deleted_stamped_pdfs
    return if purchase.blank?

    stampable_files = alive_product_files.pdf_stamp_enabled.pluck(:id)
    return if stampable_files.empty?

    stamped_files = alive_stamped_pdfs.pluck(:product_file_id)
    missing = stampable_files - stamped_files
    return if missing.empty?

    deleted = stamped_pdfs.deleted.distinct.pluck(:product_file_id)
    missing_because_deleted = missing & deleted
    return if missing_because_deleted.empty?

    Rails.logger.info("[url_redirect=#{id}, purchase=#{purchase_id}] Stamped PDFs for files #{missing_because_deleted.join(", ")} were deleted, enqueuing job to regenerate them")
    StampPdfForPurchaseJob.perform_async(purchase_id)
  end

  def update_transcoded_videos_last_accessed_at
    videos_ids = alive_product_files.select { _1.filegroup == "video" }.map(&:id)
    return if videos_ids.empty?

    # Only a completed stream can be used. Page views must not keep stalled attempts alive forever.
    now = Time.current
    videos_ids.each_slice(1_000) do |slice|
      TranscodedVideo.alive.completed
        .product_files
        .where(streamable_id: slice)
        .update_all(last_accessed_at: now)
    end
  end

  def enqueue_job_to_regenerate_deleted_transcoded_videos
    videos_ids = alive_product_files.select { _1.filegroup == "video" }.map(&:id)
    return if videos_ids.empty?

    # The cap can leave failed or abandoned attempts behind. Use the worker's grace period for submissions.
    active = TranscodedVideo.where(state: %w[completed waiting_for_grmc]).or(TranscodedVideo.in_flight)
    alive = videos_ids.each_slice(1_000).flat_map do |slice|
      active.alive
        .product_files
        .where(streamable_id: slice)
        .pluck(:streamable_id)
    end
    missing = (videos_ids - alive).uniq

    missing_because_deleted = ProductFile.where(id: missing)
      .joins(:transcoded_videos)
      .merge(TranscodedVideo.deleted.completed)
      .distinct
      .select(&:transcodable?)

    missing_because_deleted.each_with_index do |product_file, i|
      delay = 5.minutes * i
      TranscodeVideoForStreamingWorker.perform_in(delay, product_file.id, product_file.class.name)
    end
  end

  private
    def set_token
      self.token ||= self.class.generate_new_token
    end

    def bundle_member_redirects
      @bundle_member_redirects ||= purchase.product_purchases.visible_in_library.includes(:url_redirect).filter_map(&:url_redirect)
    end

    # One query per redirect however many stream-only files the download page maps.
    # .preload_download_grants! sets the set for the whole page in one query.
    def granted_product_file_ids
      @granted_product_file_ids ||= if defined?(@cached_granted_product_file_ids)
        @cached_granted_product_file_ids
      else
        product_file_download_grants.pluck(:product_file_id).to_set
      end
    end

    def latest_mobile_media_locations_by_product_file_id
      return { native: {}, epub: {} } if purchase.nil? || installment.present?

      locations =
        if defined?(@cached_latest_media_locations_by_product_file_id)
          @cached_latest_media_locations_by_product_file_id
        else
          MediaLocation.max_consumed_at_by_file(purchase_id: purchase.id).index_by(&:product_file_id)
        end
      files_by_id = alive_product_files.index_by(&:id)
      locations.select! { |product_file_id, location| files_by_id[product_file_id]&.media_location_compatible?(location) }
      epub_locations = locations.select do |product_file_id, location|
        files_by_id[product_file_id]&.epub? && location.unit == MediaLocation::Unit::PERCENTAGE
      end
      { native: locations, epub: epub_locations }
    end

    def latest_mobile_media_locations_for(file)
      return {} if purchase.nil? || file.installment.present?

      locations = MediaLocation.max_consumed_at_by_file(
        purchase_id: purchase.id,
        product_file_ids: [file.id]
      )
      location = locations.first
      return {} unless file.media_location_compatible?(location)
      return { native: location } unless file.epub? && location.unit == MediaLocation::Unit::PERCENTAGE

      { native: location, epub: location }
    end

    def rich_content_provider
      return @_rich_content_provider if instance_variable_defined?(:@_rich_content_provider)

      @_rich_content_provider = nil
      entity = with_product_files

      return if entity.blank? || entity.is_a?(Installment)

      @_rich_content_provider =
        if should_refer_to_product_level_rich_content_of_purchased_variant?(entity)
          entity.link
        elsif entity.is_a?(Link) || (entity.is_a?(BaseVariant) && entity.deleted?)
          product_or_cheapest_variant_as_rich_content_provider(entity)
        else
          entity
        end

      @_rich_content_provider
    end

    # Same branches as #alive_product_files, read from associations that
    # .preload_alive_product_files! loaded. Returns an Array of alive files in order.
    def alive_product_files_from_preloaded
      if (provider = rich_content_provider).present?
        embedded_ids = provider.alive_rich_contents.flat_map(&:embedded_product_file_ids_in_order).uniq
        files = preloaded_alive_files_of(provider)
        return files.select { embedded_ids.include?(_1.id) }.sort_by { embedded_ids.index(_1.id) } if embedded_ids.any?

        files
      elsif has_purchased_variants_from_categories_with_files?
        purchase.variant_attributes.flat_map { preloaded_alive_files_of(_1) }.uniq(&:id).sort_by { _1.position || -Float::INFINITY }
      else
        referenced_link ? preloaded_alive_files_of(referenced_link) : []
      end
    end

    def preloaded_alive_files_of(entity)
      return entity.ordered_alive_product_files.to_a if entity.is_a?(Link)

      entity.product_files.select(&:alive?).sort_by { _1.position || -Float::INFINITY }
    end

    def has_purchased_variants_from_categories_with_files?
      return false unless purchase
      purchase.variant_attributes.any? do |variant|
        variant.is_a?(Variant) && (variant.has_files? || (variant.variant_category && alive_variants_of(variant.variant_category).any?(&:has_files?)))
      end
    end

    # Reads the category's variants from memory when .preload_alive_product_files! loaded them.
    def alive_variants_of(variant_category)
      variants = variant_category.variants
      variants.loaded? ? variants.select(&:alive?) : variants.alive
    end

    # The purchased variant that holds the content: alive ones first (deleted_at NULL sorts first in MySQL).
    def first_purchased_variant
      variants = purchase.variant_attributes
      return variants.order(deleted_at: :asc).first unless variants.loaded?

      variants.min_by { [_1.deleted_at.nil? ? 0 : 1, _1.deleted_at.to_f] }
    end

    def has_purchased_variants_from_categories_with_rich_content?
      return false unless purchase
      purchase.variant_attributes.any? { _1.is_a?(Variant) }
    end

    def should_refer_to_product_level_rich_content_of_purchased_variant?(entity)
      return false unless entity.is_a?(BaseVariant)

      product = product_for_rich_content(entity)
      return false if product.nil?

      # When the shared-content flag is on but the product level is blank while
      # this variant still has real pages (the state the July 21, 2026 restore
      # left behind), the product level would show the buyer nothing — serve
      # the variant's own content instead.
      product.has_same_rich_content_for_all_variants? && !product.recoverable_hidden_variant_rich_content?
    end

    def product_or_cheapest_variant_as_rich_content_provider(entity)
      product = product_for_rich_content(entity)
      return entity if product.nil?

      # A product-level page that is just an empty placeholder (a blank paragraph
      # the editor can leave behind) must not count as "the product has its own
      # content" — that would show buyers a single blank page instead of falling
      # through to the content-bearing variant.
      has_product_level_content = product.alive_rich_contents.any?(&:has_editor_content?)
      # The shared-content flag only makes the product the provider when the
      # product level actually holds the shared content. In the recoverable
      # hidden-content state (flag on, product level blank, variant pages
      # real) the flag is a lie and buyers must fall through to the variants.
      effectively_shared = product.has_same_rich_content_for_all_variants? && !product.recoverable_hidden_variant_rich_content?
      return product if product.is_physical? || effectively_shared || has_product_level_content || product.alive_variants.none?

      cheapest_first = product.alive_variants.order(price_difference_cents: :asc)
      # In the hidden-content state the cheapest variant may not be the one
      # holding the restored pages — prefer the cheapest variant that actually
      # has content so buyers aren't handed a blank sibling.
      if product.recoverable_hidden_variant_rich_content?
        cheapest_first.detect { |variant| variant.alive_rich_contents.any?(&:has_editor_content?) } || cheapest_first.first
      elsif entity.is_a?(BaseVariant)
        target = entity.price_difference_cents.to_i
        # id breaks exact price ties, which the price sort alone leaves to MySQL.
        cheapest_first.min_by { |variant| price = variant.price_difference_cents.to_i; [(price - target).abs, price, variant.id] }
      else
        cheapest_first.first
      end
    end

    def product_for_rich_content(entity)
      entity.is_a?(BaseVariant) ? entity.owning_product : entity
    end
end
