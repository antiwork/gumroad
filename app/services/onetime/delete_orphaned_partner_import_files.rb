# frozen_string_literal: true

# Partner imports could not delete the uploads of the products they failed to create, because
# S3_BUCKET refuses the app's own credentials. This deletes those uploads: the files in a seller's
# attachments folder that an import wrote while it ran and that no record points to.
#
# A delete leaves a noncurrent version that the bucket's lifecycle keeps for 30 days, so until then
# a wrong delete is undone by removing its delete marker. Each seller's keys are logged first.
#
#   review = Onetime::DeleteOrphanedPartnerImportFiles.process # reports, deletes nothing
#   # REVIEW_DELAY or more later:
#   Onetime::DeleteOrphanedPartnerImportFiles.process(dry_run: false, review:)
class Onetime::DeleteOrphanedPartnerImportFiles
  # An upload this recent may belong to a product that is still being saved.
  MIN_AGE = 7.days
  ORIGINAL_FILE_KEY = %r{\Aattachments/[^/]+/([0-9a-f]{32})/original/[^/]+\z}
  GUID_IN_REFERENCE = %r{attachments/[^/]+/([0-9a-f]{32})/}
  IMPORT_PART_SIZE = PartnerMigration::RemoteFileTransfer::UPLOAD_PART_SIZE
  # A file that a product stopped using moments ago, after a rename for example, can still be in a
  # buyer's signed URL. A real run deletes only keys that a dry run this long before already listed.
  REVIEW_DELAY = [SignedUrlHelper::SIGNED_S3_URL_VALID_FOR_MAXIMUM, SignedUrlHelper::SIGNED_VIDEO_URL_VALID_FOR].max

  def self.process(dry_run: true, review: nil, user_ids: nil, now: Time.current)
    unless dry_run
      raise ArgumentError, "A real run needs the result of an earlier dry run" if review.nil?
      raise ArgumentError, "A real run needs a dry run at least #{REVIEW_DELAY.inspect} old" if review.fetch(:listed_at) > now - REVIEW_DELAY
    end

    reviewed_keys = review&.fetch(:sellers)&.flat_map { _1[:keys] }&.to_set
    new(dry_run:, reviewed_keys:, user_ids:, now:).process
  end

  def initialize(dry_run:, reviewed_keys:, user_ids:, now:)
    @dry_run = dry_run
    @reviewed_keys = reviewed_keys
    @user_ids = user_ids
    @now = now
    @started_at = Time.current
  end

  def process
    # Every reference below is matched against this prefix, so a different one would find no reference.
    raise "S3_BASE_URL #{S3_BASE_URL} does not name #{S3_BUCKET}" unless S3_BASE_URL.end_with?("/#{S3_BUCKET}/")

    sellers = []
    skipped_user_ids = []
    failed_user_ids = []

    import_windows.each do |user_id, windows|
      # An import that is still running may yet save a product with the files it uploaded.
      if windows.include?(nil)
        skipped_user_ids << user_id
        next
      end

      seller = User.find(user_id)
      orphans = orphaned_objects(seller, windows)
      next if orphans.empty?

      keys = orphans.map(&:key)
      bytes = orphans.sum(&:size)
      Rails.logger.info("[DeleteOrphanedPartnerImportFiles] dry_run=#{@dry_run} user=#{user_id} files=#{keys.size} bytes=#{bytes} keys=#{keys.to_json}")
      S3Deleter.delete!(keys) unless @dry_run
      sellers << { user_id:, keys:, bytes: }
    rescue StandardError => e
      failed_user_ids << user_id
      Rails.logger.error("[DeleteOrphanedPartnerImportFiles] user=#{user_id} #{e.class}: #{e.message}")
    end

    # Sellers are judged until the run ends, so the review delay counts from then.
    listed_at = @now + (Time.current - @started_at)
    { sellers:, files: sellers.sum { _1[:keys].size }, bytes: sellers.sum { _1[:bytes] }, skipped_user_ids:, failed_user_ids:, listed_at: }
  end

  private
    # Each seller's import runs, from the claim to the end of the last attempt; nil for one that has not ended.
    def import_windows
      migrations = PartnerMigration.where.not(user_id: nil).where.not(claimed_at: nil)
      migrations = migrations.where(user_id: @user_ids) if @user_ids
      migrations.pluck(:user_id, :claimed_at, :completed_at).each_with_object(Hash.new { |h, k| h[k] = [] }) do |(user_id, claimed_at, completed_at), windows|
        windows[user_id] << (completed_at && (claimed_at..completed_at))
      end
    end

    # Listed before the references are read, so a reference saved during the listing is still seen.
    def orphaned_objects(seller, windows)
      candidates = Aws::S3::Resource.new.bucket(S3_BUCKET).objects(prefix: "attachments/#{seller.external_id}/").select do |object|
        object.key.match?(ORIGINAL_FILE_KEY) && import_upload?(object) &&
          object.last_modified <= @now - MIN_AGE && windows.any? { _1.cover?(object.last_modified) }
      end
      return [] if candidates.empty?

      used_guids = referenced_guids(seller)
      orphans = candidates.reject { used_guids.include?(_1.key[ORIGINAL_FILE_KEY, 1]) }
      @reviewed_keys ? orphans.select { @reviewed_keys.include?(_1.key) } : orphans
    end

    # RemoteFileTransfer streams a file in IMPORT_PART_SIZE parts, so S3 tags it with that part count.
    # The product editor and the API upload in 100 MB parts and MCP in one request, so a file that
    # fits in one part looks the same from all of them and is kept.
    def import_upload?(object)
      return false if object.size <= IMPORT_PART_SIZE

      parts = object.etag.delete('"')[/-(\d+)\z/, 1]
      parts&.to_i == object.size.ceildiv(IMPORT_PART_SIZE)
    end

    def referenced_guids(seller)
      url_prefix = "#{ApplicationRecord.sanitize_sql_like("#{S3_BASE_URL}attachments/#{seller.external_id}/")}%"
      key_prefix = "#{ApplicationRecord.sanitize_sql_like("attachments/#{seller.external_id}/")}%"
      products = Link.where(user_id: seller.id).pluck(:id, :preview_url)
      product_ids = products.map(&:first)
      # Found through the seller's own products and posts too, so no reference depends on the URL's form.
      # Two queries, not an OR, so each one uses its own index.
      owned_product_files = ProductFile.where(link_id: product_ids).pluck(:id, :url) +
        ProductFile.where(installment_id: Installment.where(seller_id: seller.id).ids).pluck(:id, :url)

      references = [
        ProductFile.where("url LIKE ?", url_prefix).pluck(:url),
        owned_product_files.map(&:last),
        SubtitleFile.where("url LIKE ?", url_prefix).pluck(:url),
        SubtitleFile.where(product_file_id: owned_product_files.map(&:first)).pluck(:url),
        VideoFile.where("url LIKE ?", url_prefix).pluck(:url),
        TranscodedVideo.where("original_video_key LIKE ?", key_prefix).pluck(:original_video_key),
        TranscodedVideo.where("transcoded_video_key LIKE ?", key_prefix).pluck(:transcoded_video_key),
        ProductBuild.where("source_url LIKE ?", url_prefix).pluck(:source_url),
        PreorderLink.where(link_id: product_ids).pluck(:url),
        Installment.where(seller_id: seller.id).where("url LIKE ?", url_prefix).pluck(:url),
        products.map(&:last),
        [seller.profile_picture_url],
      ]
      references.flatten.flat_map { _1.to_s.scan(GUID_IN_REFERENCE) }.flatten.to_set
    end
end
