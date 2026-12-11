# frozen_string_literal: true

# Folder ZIPs are built when someone asks for one, so a ZIP nobody has downloaded for UNUSED_AFTER is
# dropped and built again on the next request. RemoveDeletedFilesFromS3Job removes the objects.
# Post and bundle ZIPs are left alone: neither is built only on a download request yet.
class DeleteUnusedProductFilesArchivesJob
  include Sidekiq::Job
  sidekiq_options retry: 1, queue: :low, lock: :until_executed
  include RecurringLockTtl
  # A full run is MAX_DELETIONS_PER_RUN / BATCH_SIZE small updates; the rest is ReplicaLagWatcher waiting.
  recurring_lock_ttl max_attempt: 1.hour

  UNUSED_AFTER = 30.days
  # RemoveDeletedFilesFromS3Job sends one delete request per archive, so this bounds its next run.
  MAX_DELETIONS_PER_RUN = 25_000
  BATCH_SIZE = 1_000

  def perform
    cutoff = UNUSED_AFTER.ago
    unused = ProductFilesArchive.alive.folder_archives
      .where(updated_at: ...cutoff)
      .where("last_downloaded_at IS NULL OR last_downloaded_at < ?", cutoff)
    deleted = 0
    last_id = 0

    while deleted < MAX_DELETIONS_PER_RUN
      ReplicaLagWatcher.watch
      # Walks forward by id so each run reads every alive row at most once.
      ids = unused.where(id: (last_id + 1)..).order(:id).limit(BATCH_SIZE).pluck(:id)
      break if ids.empty?

      last_id = ids.last
      ids = ids.first(MAX_DELETIONS_PER_RUN - deleted)
      # Rechecks the scope, so a download since the read keeps its ZIP. update_all: a PaperTrail
      # version per dropped cache row would only bloat versions.
      deleted += unused.where(id: ids).update_all(deleted_at: Time.current)
    end

    Rails.logger.info("DeleteUnusedProductFilesArchivesJob deleted #{deleted} folder archives")
  end
end
