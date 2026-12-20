# frozen_string_literal: true

module WithProductFiles
  # Each fingerprint comparison is a synchronous S3 HEAD on the save request, so
  # the scan is capped. A true match past the cap re-creates a row — the rare
  # pre-existing duplicate — which beats an unbounded save stalling or timing out.
  FINGERPRINT_MATCH_MAX_CANDIDATES = 5

  def self.included(base)
    base.class_eval do
      has_many :product_files
      has_many :ordered_alive_product_files, -> { alive.in_order }, class_name: "ProductFile"
      has_many :product_files_archives
      has_many :product_folders, -> { alive }, foreign_key: :product_id
      attr_accessor :cached_alive_product_files, :cached_rich_content_files_and_folders
    end
  end

  # Public: Returns a potentially cached list of alive files associated with the product.
  #
  # Retrieving the list of files from the same Link object happens often within certain controller actions.
  # Use this method in order to hit the db once and cache the results on the Link object and reuse them later.
  # Call this method only if you're sure that you're not changing the files within the same action.
  def alive_product_files
    cached_alive_product_files || self.cached_alive_product_files =
      if association(:ordered_alive_product_files).loaded?
        ordered_alive_product_files.to_a
      elsif association(:product_files).loaded?
        # Match MySQL's `ORDER BY position ASC` (used by the `in_order`
        # scope on the cold-cache branch): NULLs sort FIRST in MySQL's
        # default NULL-handling. Ruby's `sort_by` puts unknowns where you
        # put them — using `-Float::INFINITY` for `nil` positions makes
        # the in-memory ordering match the DB ordering.
        product_files.select(&:alive?).sort_by { |f| f.position || -Float::INFINITY }
      else
        product_files.alive.in_order.to_a
      end
  end

  def has_files?
    return product_files.any?(&:alive?) if association(:product_files).loaded?

    product_files.alive.exists?
  end

  # +delete_missing+ - when true (the default, and the behaviour of every
  # existing caller), any alive file not present in +files_params+ is
  # soft-deleted — the historical "full snapshot" diff-and-delete. The product
  # editor's save contract (Product::SaveContract, gumroad-private#1379) passes
  # false: under the contract, omission never deletes; deletion happens only
  # through explicit operations applied by the caller (SaveFilesService).
  def save_files!(files_params, rich_content_params = [], delete_missing: true, unreusable_external_ids: [])
    files_to_keep = []
    new_product_files = []
    # dup: rows created below are appended to this list, and `alive_product_files`
    # is memoized — mutating it in place grows callers' own snapshots of what was
    # alive before the save (SaveFilesService's clear-all target).
    existing_files = alive_product_files.dup
    existing_files_by_external_id = existing_files.index_by(&:external_id)
    # Rows the payload names by their canonical id are off-limits as dedupe
    # targets: a retry can't name an id the client never received, so a named
    # row means the client wants BOTH — the picker re-embedding a file already
    # on the product, or a sibling version attaching it.
    directly_addressed_files = files_params.filter_map { existing_files_by_external_id[_1[:external_id] || _1[:id]] }
    unreusable_files = existing_files.select { unreusable_external_ids.include?(_1.external_id) }
    should_check_pdf_stampability = false
    backfill_enqueued = false
    file_id_mappings = {}

    files_params.each do |file_params|
      next unless file_params[:url].present?

      # The client sends the storage URL, so it can name the object in the other Unicode
      # normalization form than S3 holds it under; storing that key verbatim points the row at an
      # object that does not exist, which stamping cannot recover from (see S3Retrievable).
      file_params[:url] = storage_url_with_existing_key(file_params[:url])

      begin
        # Both keys are client identifiers, never writable attributes: delete both
        # unconditionally, or a surviving :id reaches update! as `id = client.to_i`
        # and renumbers the row's primary key.
        client_external_id = file_params.delete(:external_id)
        client_id = file_params.delete(:id)
        external_id = client_external_id || client_id
        addressed_file = existing_files_by_external_id[external_id]
        product_file = addressed_file || reusable_product_file_for(file_params, existing_files - directly_addressed_files - unreusable_files)
        # An editor tab keeps the URL it loaded, so after a rename moved the object it still sends the old one.
        file_params[:url] = addressed_file.url if addressed_file && stale_storage_url?(file_params[:url], addressed_file)
        ensure_storage_url_owned!(file_params[:url], product_file)
        product_file ||= product_files.build(url: file_params[:url])
        files_to_keep << product_file

        # Defaults to true so that usage sites of this function continue
        # to work even if they do not take advantage of this optimization
        modified = ActiveModel::Type::Boolean.new.cast(file_params.delete(:modified) || true)

        next unless modified

        new_file = product_file.new_record?
        if new_file
          new_product_files << product_file
          file_params[:is_linked_to_existing_file] = true if link && link.user.alive_product_files_excluding_product.where("product_files.url = ? AND product_files.link_id != ?", file_params[:url], link.id).any?
          WithProductFiles.associate_dropbox_file_and_product_file(product_file)
        else
          file_params.delete(:size)
        end
        file_params.delete(:folder_id) if file_params[:folder_id].nil? && !(product_file.folder&.alive?)
        # TODO(product_edit_react) remove fallback
        subtitle_files_params = extract_subtitle_files_params!(file_params)
        thumbnail_signed_id = extract_thumbnail_signed_id!(file_params)
        product_file.update!(file_params)

        if product_file.saved_change_to_pdf_stamp_enabled? && product_file.pdf_stamp_enabled?
          should_check_pdf_stampability = true
          # An updated file already enqueued its own backfill in
          # ProductFile#stamp_existing_pdfs_if_needed; a created one did not.
          backfill_enqueued = true unless new_file
        end

        if external_id.present? && external_id != product_file.external_id
          file_id_mappings[external_id] = product_file.external_id
          existing_files_by_external_id[external_id] = product_file
        end
        unless existing_files_by_external_id.key?(product_file.external_id)
          existing_files << product_file
          existing_files_by_external_id[product_file.external_id] = product_file
        end
        save_subtitle_files(product_file, subtitle_files_params)
        if thumbnail_signed_id.present?
          # A tab left open across a thumbnail purge echoes a signed id whose blob is gone. attach()
          # resolves it with find_signed!, whose RecordNotFound reaches the editor's catch-all 422
          # with no actionable field; skip the dangling reference instead.
          blob = ActiveStorage::Blob.find_signed(thumbnail_signed_id)
          product_file.thumbnail.attach(blob) if blob
        end
      rescue ActiveRecord::RecordInvalid => e
        link&.errors&.add(:base, "#{file_params[:url]} is not a valid URL.") if e.message.include?("#{file_params[:url]} is not a valid URL.")
        link&.errors&.add(:base, "Please upload a thumbnail in JPG, PNG, or GIF format.") if e.message.include?("Please upload a thumbnail in JPG, PNG, or GIF format.")
        link&.errors&.add(:base, "Could not process your thumbnail, please upload an image with size smaller than 5 MB.") if e.message.include?("Could not process your thumbnail, please upload an image with size smaller than 5 MB.")
        raise e
      end
    end

    if file_id_mappings.any?
      rich_content_params.each { apply_rich_content_id_mappings(_1, file_id_mappings) }
    end

    (existing_files - files_to_keep).each(&:mark_deleted) if delete_missing
    self.cached_alive_product_files = nil

    link.content_updated_at = Time.current if new_product_files.any?(&:link_id?)
    PdfUnstampableNotifierJob.perform_in(5.seconds, link.id, backfill_enqueued) if is_a?(Link) && should_check_pdf_stampability
    link&.enqueue_index_update_for(["filetypes"])
    file_id_mappings
  end

  def transcode_videos!(queue: TranscodeVideoForStreamingWorker.sidekiq_options["queue"], first_batch_size: 30, additional_delay_after_first_batch: 5.minutes)
    # If we attempt to transcode too many videos at once, most would end up being processed on AWS Elemental Mediaconvert,
    # which is expensive, while our main Gumroad Mediaconvert is essentially free to use.
    # Spreading out transcodings for the same product allows other videos from other creators to still be processed
    # in a reasonable amount of time while preventing a high and unlimited AWS cost to be generated.
    # For context, the vast majority of products that have videos to transcode have less than 10 of them.

    alive_product_files.select(&:queue_for_transcoding?).each_with_index do |product_file, i|
      delay = i >= first_batch_size ? additional_delay_after_first_batch * i : 0
      TranscodeVideoForStreamingWorker.set(queue:).perform_in(delay, product_file.id, product_file.class.name)
    end
  end

  def has_been_transcoded?
    alive_product_files.each do |product_file|
      next unless product_file.streamable?
      return false unless product_file.transcoded_videos.alive.completed.exists?
    end
    true
  end

  def has_stream_only_files?
    alive_product_files.any?(&:stream_only?)
  end

  def stream_only?
    alive_product_files.all?(&:stream_only?)
  end

  def map_rich_content_files_and_folders
    return cached_rich_content_files_and_folders if cached_rich_content_files_and_folders

    return {} if alive_product_files.empty? || is_a?(Installment)

    pages = rich_contents&.alive
    has_only_one_page = pages.size == 1
    untitled_page_count = 0

    self.cached_rich_content_files_and_folders = pages.each_with_object({}) do |page, mapping|
      page.title = page.title.presence || (has_only_one_page ? nil : "Untitled #{untitled_page_count += 1}")
      untitled_folder_count = 0

      page.description.each do |node|
        if node["type"] == RichContent::FILE_EMBED_NODE_TYPE
          file = alive_product_files.find { |file| file.external_id == node.dig("attrs", "id") }
          mapping[file.id] = rich_content_mapping(page:, folder: nil, file:) if file.present?
        elsif node["type"] == RichContent::FILE_EMBED_GROUP_NODE_TYPE
          node["attrs"]["name"] = node.dig("attrs", "name").presence || "Untitled #{untitled_folder_count += 1}"
          node["content"].each do |file_node|
            file = alive_product_files.find { |file| file.external_id == file_node.dig("attrs", "id") }
            mapping[file.id] = rich_content_mapping(page:, folder: node["attrs"], file:) if file.present?
          end
        end
      end
    end
  end

  def folder_to_files_mapping
    map_rich_content_files_and_folders.each_with_object({}) do |(file_id, info), mapping|
      folder_id = info[:folder_id]
      next unless folder_id

      (mapping[folder_id] ||= []) << file_id
    end
  end

  # Only the level that holds the product's content (product or version) gets folder ZIPs.
  def folder_archive_level?
    false
  end

  def archivable_files_in_folder(folder_id)
    file_ids = folder_to_files_mapping[folder_id] || []
    alive_product_files.select { |file| file_ids.include?(file.id) && file.archivable? }
  end

  def folder_archive_buildable?(folder_id)
    folder_archive_level? && archivable_files_in_folder(folder_id).size > 1
  end

  # Any alive row for the folder (queued, building, ready, too large) means there is nothing to do,
  # except a failed one whose cooldown has passed.
  def folder_archive_build_blocked?(folder_id)
    product_files_archives.folder_archives.alive.where(folder_id:).any? { !_1.failed_rebuild_due? }
  end

  def generate_folder_archive!(folder_id)
    return if folder_archive_build_blocked?(folder_id)
    return unless folder_archive_buildable?(folder_id)

    product_files_archives.folder_archives.alive.where(folder_id:).find_each(&:mark_deleted!)
    create_archive!(archivable_files_in_folder(folder_id), folder_id)
  end

  # Runs inside the save transaction so no stale ready archive outlives the commit.
  def invalidate_stale_folder_archives!(for_files: [])
    archives = product_files_archives.folder_archives.alive
    folders_need_updating, deleted_folders = stale_folder_archive_changes(archives, folder_to_files_mapping, for_files:)

    archives.where(folder_id: (folders_need_updating + deleted_folders)).find_each(&:mark_deleted!)
  end

  def generate_entity_archive!
    product_files_archives.entity_archives.alive.each(&:mark_deleted!)
    files_to_archive = alive_product_files.select(&:archivable?)
    return if files_to_archive.empty?

    create_archive!(files_to_archive, nil)
  end

  def has_stampable_pdfs?
    false
  end

  # Internal: Check if a zip archive should ever be generated for this product
  # This is for a product in general, not a specific purchase of a product.
  #
  # Examples:
  #
  # If there are stamped PDFs, this can never be included in a download all, so
  # don't generate a zip archive. Return false.
  #
  # If a product is rent_only, no files can be downloaded, so don't bother generating
  # a zip file. Return false.
  #
  # If a product is rentable and buyable, there is the possibility for some buyers to
  # download product_files. A zip archive should be prepared. Return true.
  def is_downloadable?
    return false if has_stampable_pdfs?
    return false if stream_only?

    true
  end

  private
    FOREIGN_STORAGE_URL_MESSAGE = "Please provide a valid file URL."

    # The bucket is shared by every seller, and ProductFile only checks that a URL is in it. A save may
    # point a row at a storage URL only when the owner or a collaborator on the product uploaded it (their own attachments/ folder) or
    # already holds it (a file on another of their products or posts, or a Dropbox import). Rows that
    # keep the URL they have are not checked, so files saved before this check keep working.
    def ensure_storage_url_owned!(url, product_file)
      return unless url.is_a?(String) && url.start_with?(S3_BASE_URL)
      return if product_file && same_storage_url?(product_file.url, url)

      owner = is_a?(Installment) ? user : link&.user
      return if owner.nil?
      return if storage_url_owned_by?(owner, url)

      product_file ||= ProductFile.new(url:)
      product_file.errors.add(:base, FOREIGN_STORAGE_URL_MESSAGE)
      link&.errors&.add(:base, FOREIGN_STORAGE_URL_MESSAGE)
      raise ActiveRecord::RecordInvalid.new(product_file)
    end

    # ProductFile#rename_in_storage moves a file to a key under a random folder (attachments/<guid>/),
    # which the row then holds and the old URL no longer names. A URL the owner cannot use, sent for a
    # row named by its id, is such a leftover when its key is in no account's upload folder: the row
    # keeps the URL it has and the rest of the save goes through. A key in another account's folder,
    # or outside attachments/, is never left by a rename and is still rejected.
    def stale_storage_url?(url, product_file)
      return false unless url.is_a?(String) && url.start_with?(S3_BASE_URL)
      return false if product_file.url.blank? || same_storage_url?(product_file.url, url)

      owner = is_a?(Installment) ? user : link&.user
      return false if owner.nil? || storage_url_owned_by?(owner, url)

      folder = storage_upload_folder(url)
      folder.present? && !User.exists?(external_id: folder)
    end

    # The second segment of a well-formed attachments/ key: the uploader's external id, or a random
    # guid for transfers, renames and older uploads.
    def storage_upload_folder(url)
      key = url.delete_prefix(S3_BASE_URL)
      segments = key.split("/", -1)
      clean_key = segments.none? { _1.empty? || _1 == "." || _1 == ".." } && !key.match?(/%2f|%5c|\\/i)
      segments.second if clean_key && segments.length > 2 && segments.first == "attachments"
    end

    def storage_url_owned_by?(owner, url)
      uploader_external_id = storage_upload_folder(url)
      if uploader_external_id
        return true if uploader_external_id == owner.external_id
        # A collaborator edits the product from their own account, so their uploads sit in their own folder.
        return true if link && collaborator_upload?(uploader_external_id)
      end

      ProductFile.where(url:).where(link_id: owner.links.select(:id)).or(ProductFile.where(url:).where(installment_id: owner.installments.select(:id))).exists? ||
        owner.dropbox_files.where(s3_url: url).exists?
    end

    def collaborator_upload?(uploader_external_id)
      uploader = User.alive.find_by(external_id: uploader_external_id)
      uploader.present? && uploader.collaborator_for?(link)
    end

    def same_storage_url?(current_url, url)
      current_url.present? && current_url.unicode_normalize(:nfc) == url.unicode_normalize(:nfc)
    end

    # A submitted URL whose key is not in storage but whose other Unicode normalization form is:
    # keep the form that exists, so a differently-encoded filename cannot leave the row pointing
    # at nothing. Plain-ASCII keys have no variants, so they cost no storage lookup.
    def storage_url_with_existing_key(url)
      return url unless url.start_with?(S3_BASE_URL)

      s3_key = url.delete_prefix(S3_BASE_URL)
      return url if S3KeyUnicodeNormalization.variants(s3_key).empty?
      return url if Aws::S3::Resource.new.bucket(S3_BUCKET).object(s3_key).exists?

      normalized_key = S3KeyUnicodeNormalization.existing_variant(s3_key)
      normalized_key ? S3_BASE_URL + normalized_key : url
    rescue Aws::Errors::ServiceError, Seahorse::Client::NetworkingError => e
      # Unreachable storage is not evidence the key is wrong; save what the client sent.
      Rails.logger.warn("WithProductFiles#storage_url_with_existing_key could not check #{s3_key}: #{e.class} => #{e.message}")
      url
    end

    def create_archive!(files_to_archive, folder_id = nil)
      product_files_archive = product_files_archives.new(folder_id:)
      product_files_archive.product_files = files_to_archive
      product_files_archive.save!
      product_files_archive.set_url_if_not_present
      product_files_archive.save!
    end

    def stale_folder_archive_changes(archives, folder_to_files, for_files:)
      archived_folders = archives.pluck(:folder_id)
      rich_content_folders = folder_to_files.keys
      existing_folders = archived_folders & rich_content_folders
      deleted_folders = archived_folders - rich_content_folders
      folders_need_updating = existing_folders.select do |folder_id|
        for_files.any? { folder_to_files[folder_id]&.include?(_1.id) } || archives.find_by(folder_id:)&.needs_updating?(product_files.alive)
      end

      [folders_need_updating, deleted_folders]
    end

    def rich_content_mapping(page:, folder: nil, file:)
      { page_id: page.external_id,
        page_title: page.title.presence,
        folder_id: folder&.fetch("uid", nil),
        folder_name: folder&.fetch("name", nil),
        file_id: file.external_id,
        file_name: file.name_displayable }
    end

    # A thumbnail arrives either as an object carrying signed_id (v2 API, editor) or as the
    # raw thumbnail_signed_id param (reviews, older callers). Any other JSON type would reach
    # String#dig, and a non-string signed id would reach ActiveStorage::Blob.find_signed, each
    # raising NoMethodError after the file write; refuse the shape with a message instead.
    def extract_thumbnail_signed_id!(file_params)
      thumbnail = file_params.delete(:thumbnail)
      unless thumbnail.nil? || thumbnail.respond_to?(:key?)
        reject_file_shape!("Thumbnail must be sent as an object with a signed_id.")
      end
      thumbnail_signed_id = thumbnail&.dig(:signed_id)
      thumbnail_signed_id = file_params.delete(:thumbnail_signed_id) if thumbnail_signed_id.blank?
      file_params.delete(:thumbnail_signed_id)
      unless thumbnail_signed_id.nil? || thumbnail_signed_id.is_a?(String)
        reject_file_shape!("thumbnail_signed_id must be a string.")
      end

      thumbnail_signed_id
    end

    # subtitle_files is the editor's list of subtitle objects; subtitles is an older mapping
    # key the v2 API normalizes to that same list. Any other shape (a string, a number) has no
    # #values and raised NoMethodError; refuse it with the message save_subtitle_files uses.
    def extract_subtitle_files_params!(file_params)
      # Both keys are client-only, so delete both on every path: a surviving :subtitles reaches
      # update! as an unknown attribute and raises ActiveModel::UnknownAttributeError.
      subtitle_files = file_params.delete(:subtitle_files)
      subtitles = file_params.delete(:subtitles)
      return subtitle_files unless subtitle_files.nil?

      return subtitles if subtitles.nil? || subtitles.is_a?(Array)
      return subtitles.values if subtitles.respond_to?(:values)

      reject_file_shape!("Subtitle files must be sent as a list.")
    end

    # A file param whose shape cannot be applied fails the whole save and rolls it back. The
    # message is carried on the exception too so the v2 API, which renders e.message, answers
    # with the same text the editor reads off errors.full_messages.
    def reject_file_shape!(message)
      errors.add(:base, message)
      raise Link::LinkInvalid, message
    end

    def save_subtitle_files(product_file, subtitle_files_params)
      # Only a list of attribute maps can be written. A mapping keyed by index ({"0" => {...}})
      # or a single {url:, language:} object makes create! read each [key, value] pair as a record
      # and raise on the string key; a list of strings raises the same way. Each one fails the
      # whole save, so refuse the shape with a message the client can act on.
      entries = subtitle_files_params.presence
      unless entries.nil? || (entries.is_a?(Array) && entries.all? { _1.respond_to?(:to_h) })
        reject_file_shape!("Subtitle files must be sent as a list.")
      end
      ensure_subtitle_urls_owned!(product_file, entries) if entries
      begin
        product_file.save_subtitle_files!(entries || {})
      rescue ActiveRecord::RecordInvalid => e
        errors.add(:base, e.message)
        raise e
      end
    end

    # Subtitles sit in the same shared bucket as the files they caption, so a new subtitle URL has to
    # pass the same rule as a new file URL (see ensure_storage_url_owned!), or be a subtitle the owner
    # already has on another file. A subtitle the file already has keeps its URL unchecked.
    def ensure_subtitle_urls_owned!(product_file, entries)
      owner = is_a?(Installment) ? user : link&.user
      return if owner.nil?

      kept_urls = product_file.subtitle_files.alive.map(&:url)
      entries.each do |entry|
        url = entry[:url]
        next unless url.is_a?(String) && url.start_with?(S3_BASE_URL)
        next if kept_urls.include?(url)
        next if storage_url_owned_by?(owner, url) || subtitle_url_held_by?(owner, url)

        subtitle_file = SubtitleFile.new(url:)
        subtitle_file.errors.add(:base, FOREIGN_STORAGE_URL_MESSAGE)
        errors.add(:base, FOREIGN_STORAGE_URL_MESSAGE)
        raise ActiveRecord::RecordInvalid.new(subtitle_file)
      end
    end

    def subtitle_url_held_by?(owner, url)
      owner_files = ProductFile.where(link_id: owner.links.select(:id)).or(ProductFile.where(installment_id: owner.installments.select(:id)))
      SubtitleFile.where(url:, product_file_id: owner_files.select(:id)).exists?
    end

    def reusable_product_file_for(file_params, existing_files)
      matching_url_files = existing_files.select { _1.url == file_params[:url] }
      return preferred_product_file(matching_url_files, existing_files) if matching_url_files.any?

      matching_fingerprint_product_file_for(file_params, existing_files)
    end

    def matching_fingerprint_product_file_for(file_params, existing_files)
      size = ActiveModel::Type::Integer.new.cast(file_params[:size])
      return if size.nil?

      submitted_file = ProductFile.new(url: file_params[:url])
      return unless submitted_file.s3?

      # Candidate check first: a genuinely new attach almost never has one, and
      # every S3 HEAD below is a synchronous round trip on the save request.
      candidates = existing_files.select { _1.s3? && _1.size == size }
      return if candidates.empty?

      submitted_etag = s3_etag_for(submitted_file)
      return if submitted_etag.blank?

      preferred_product_files(candidates, existing_files)
        .first(FINGERPRINT_MATCH_MAX_CANDIDATES)
        .detect { s3_etag_for(_1) == submitted_etag }
    end

    def preferred_product_file(candidates, existing_files)
      preferred_product_files(candidates, existing_files).first
    end

    def preferred_product_files(candidates, existing_files)
      return candidates if candidates.size <= 1

      referenced_external_ids = referenced_product_file_external_ids(existing_files)
      candidates.sort_by do |file|
        [
          referenced_external_ids.include?(file.external_id) ? 0 : 1,
          file.created_at || Time.zone.at(0),
          file.id || 0,
        ]
      end
    end

    def referenced_product_file_external_ids(existing_files)
      file_ids = []
      file_ids.concat(alive_rich_contents.flat_map(&:embedded_product_file_ids_in_order)) if respond_to?(:alive_rich_contents)
      file_ids.concat(alive_variants.flat_map { _1.alive_rich_contents.flat_map(&:embedded_product_file_ids_in_order) }) if respond_to?(:alive_variants)

      existing_files.select { file_ids.include?(_1.id) }.map(&:external_id).to_set
    end

    def s3_etag_for(product_file)
      s3_object = product_file.s3_object
      s3_object.etag if s3_object.respond_to?(:etag)
    rescue Aws::S3::Errors::ServiceError, Seahorse::Client::NetworkingError
      nil
    end

    # Private: associate_dropbox_file_and_product_file
    #
    # product_file - The product file we are looking to associate to a dropbox file
    #
    # This method associates a newly created product file and an existing dropbox file if it exists.
    # We must do this to prevent a user from seeing a previouly associated dropbox file when they visit
    # the product edit page or product creation page. Once a dropbox file is associated to a product file
    # the dropbox file should never be displayed to the user in the ui.
    #
    def self.associate_dropbox_file_and_product_file(product_file)
      return if product_file.link.try(:user).nil?

      user_dropbox_files = product_file.link.user.dropbox_files
      dropbox_file = user_dropbox_files.where(s3_url: product_file.url, product_file_id: nil).first
      return if dropbox_file.nil?

      dropbox_file.product_file = product_file
      dropbox_file.link = product_file.link
      dropbox_file.save!
    end

    def apply_rich_content_id_mappings(rich_content, mappings)
      return if rich_content.nil?

      if rich_content["type"] == "fileEmbed" && rich_content["attrs"]&.key?("id") && mappings.key?(rich_content["attrs"]["id"])
        rich_content["attrs"]["id"] = mappings[rich_content["attrs"]["id"]]
      end
      rich_content["content"]&.each { apply_rich_content_id_mappings(_1, mappings) }
    end
end
