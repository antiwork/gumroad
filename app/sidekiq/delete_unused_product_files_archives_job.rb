# frozen_string_literal: true

# Folder ZIPs are built when someone asks for one, so a ZIP nobody has downloaded for UNUSED_AFTER is
# dropped and built again on the next request. RemoveDeletedFilesFromS3Job removes the objects.
# Post and bundle ZIPs are left alone: neither is built only on a download request yet.
#
# Deletes only behind FEATURE_FLAG. With the flag off, or with perform(true), it is a dry run: it
# reads the same rows, deletes nothing and logs what it would have deleted.
class DeleteUnusedProductFilesArchivesJob
  include Sidekiq::Job
  sidekiq_options retry: 1, queue: :low, lock: :until_executed
  include RecurringLockTtl
  # A full run is MAX_DELETIONS_PER_RUN / BATCH_SIZE reads and small updates; the rest is
  # ReplicaLagWatcher waiting.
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
    counts = { never_downloaded: 0, would_delete: 0, deleted: 0 }
    last_id = 0

    while counts[:would_delete] < MAX_DELETIONS_PER_RUN
      ReplicaLagWatcher.watch
      # Walks forward by id so each run reads every alive row at most once.
      rows = unused.where(id: (last_id + 1)..).order(:id).limit(BATCH_SIZE).pluck(:id, :last_downloaded_at)
      break if rows.empty?

      last_id = rows.last.first
      rows = rows.first(MAX_DELETIONS_PER_RUN - counts[:would_delete])
      counts[:would_delete] += rows.size
      # NULL means no download since the column was added, so this is the size of the rollout backlog.
      counts[:never_downloaded] += rows.count { |_, last_downloaded_at| last_downloaded_at.nil? }
      next if dry_run

      # Rechecks the scope, so a download since the read keeps its ZIP. update_all: a PaperTrail
      # version per dropped cache row would only bloat versions.
      counts[:deleted] += unused.where(id: rows.map(&:first)).update_all(deleted_at: Time.current)
    end

    cap_reached = counts[:would_delete] >= MAX_DELETIONS_PER_RUN
    Rails.logger.info("DeleteUnusedProductFilesArchivesJob dry_run=#{dry_run} #{counts.map { |name, count| "#{name}=#{count}" }.join(" ")} cap_reached=#{cap_reached}")
  end
end
