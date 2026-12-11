# frozen_string_literal: true

# Folder ZIPs are built when someone asks for one, so a ZIP nobody has downloaded for UNUSED_AFTER is
# dropped and built again on the next request. RemoveDeletedFilesFromS3Job removes the objects.
# Post and bundle ZIPs are left alone: neither is built only on a download request yet.
#
# A ready ZIP that a rebuild could not replace is kept: one whose files now total more than the
# build limit (the rebuild would end too_large) or include a file recorded as gone from storage
# (the rebuild would fail). A source that is gone from S3 without deleted_from_cdn_at being set is
# not seen here; finding it would take a request per file.
#
# Deletes only behind FEATURE_FLAG. With the flag off, or with perform(true), it is a dry run: it
# reads the same rows, deletes nothing and logs what it would have deleted.
class DeleteUnusedProductFilesArchivesJob
  include Sidekiq::Job
  sidekiq_options retry: 1, queue: :low, lock: :until_executed
  include RecurringLockTtl
  # A full run is MAX_DELETIONS_PER_RUN / BATCH_SIZE small updates plus one read per batch of kept
  # ZIPs; the rest is ReplicaLagWatcher waiting.
  recurring_lock_ttl max_attempt: 1.hour

  FEATURE_FLAG = :delete_unused_product_files_archives
  UNUSED_AFTER = 30.days
  # RemoveDeletedFilesFromS3Job sends one delete request per archive, so this bounds its next run.
  MAX_DELETIONS_PER_RUN = 25_000
  BATCH_SIZE = 1_000

  def perform(dry_run = false)
    dry_run ||= !Feature.active?(FEATURE_FLAG)
    cutoff = UNUSED_AFTER.ago
    unused = ProductFilesArchive.alive.folder_archives
      .where(updated_at: ...cutoff)
      .where("last_downloaded_at IS NULL OR last_downloaded_at < ?", cutoff)
    counts = { selected: 0, never_downloaded: 0, skipped_too_large: 0, skipped_missing_source: 0, would_delete: 0, deleted: 0 }
    last_id = 0

    while counts[:would_delete] < MAX_DELETIONS_PER_RUN
      ReplicaLagWatcher.watch
      # Walks forward by id so each run reads every alive row at most once.
      rows = unused.where(id: (last_id + 1)..).order(:id).limit(BATCH_SIZE).pluck(:id, :product_files_archive_state, :last_downloaded_at)
      break if rows.empty?

      last_id = rows.last.first
      counts[:selected] += rows.size
      # NULL means no download since the column was added, so this is the size of the rollout backlog.
      counts[:never_downloaded] += rows.count { |_, _, last_downloaded_at| last_downloaded_at.nil? }

      kept = unreplaceable(rows.filter_map { |id, state, _| id if state == "ready" })
      counts[:skipped_too_large] += kept[:too_large].size
      counts[:skipped_missing_source] += kept[:missing_source].size
      ids = rows.map(&:first) - kept[:too_large] - kept[:missing_source]
      ids = ids.first(MAX_DELETIONS_PER_RUN - counts[:would_delete])
      counts[:would_delete] += ids.size
      next if dry_run || ids.empty?

      # Rechecks the scope, so a download since the read keeps its ZIP. update_all: a PaperTrail
      # version per dropped cache row would only bloat versions.
      counts[:deleted] += unused.where(id: ids).update_all(deleted_at: Time.current)
    end

    cap_reached = counts[:would_delete] >= MAX_DELETIONS_PER_RUN
    Rails.logger.info("DeleteUnusedProductFilesArchivesJob dry_run=#{dry_run} #{counts.map { |name, count| "#{name}=#{count}" }.join(" ")} cap_reached=#{cap_reached}")
  end

  private
    # One grouped read per batch over the archives' own files, which are the folder's files for as
    # long as the archive is alive: a save that changes the folder deletes the archive. Sums every
    # file the build could include, so it never reads under what UpdateProductFilesArchiveWorker sums.
    def unreplaceable(archive_ids)
      kept = { too_large: [], missing_source: [] }
      return kept if archive_ids.empty?

      ProductFile.not_external_link
        .joins("INNER JOIN product_files_files_archives ON product_files_files_archives.product_file_id = product_files.id")
        .where(product_files_files_archives: { product_files_archive_id: archive_ids })
        .group("product_files_files_archives.product_files_archive_id")
        .pluck(Arel.sql("product_files_files_archives.product_files_archive_id, COALESCE(SUM(product_files.size), 0), COUNT(product_files.deleted_from_cdn_at)"))
        .each do |archive_id, size, missing_files|
          if missing_files > 0
            kept[:missing_source] << archive_id
          elsif size > UpdateProductFilesArchiveWorker::PRODUCT_FILES_ARCHIVE_FILE_SIZE_LIMIT
            kept[:too_large] << archive_id
          end
        end
      kept
    end
end
