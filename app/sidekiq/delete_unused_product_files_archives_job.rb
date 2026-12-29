# frozen_string_literal: true

# Folder, post and bundle ZIPs are built when someone asks for one, so a ZIP nobody has downloaded
# for UNUSED_AFTER is dropped and built again on the next request. RemoveDeletedFilesFromS3Job
# removes the objects.
class DeleteUnusedProductFilesArchivesJob
  include Sidekiq::Job
  sidekiq_options retry: 1, queue: :low, lock: :until_executed
  include RecurringLockTtl
  # A full run is MAX_DELETIONS_PER_RUN / BATCH_SIZE reads and small updates; the rest is
  # ReplicaLagWatcher waiting.
  recurring_lock_ttl max_attempt: 1.hour

  FEATURE_FLAG = :delete_unused_product_files_archives
  UNUSED_AFTER = 30.days
  # Shorter than UNUSED_AFTER on purpose: a ZIP last downloaded before tracking began looks unused,
  # and dropping it early is accepted.
  MIN_TRACKING_PERIOD = 7.days
  TRACKING_STARTED_AT_KEY = "product_files_archives:download_tracking_started_at"
  # Post and bundle ZIP downloads were recorded from a later deploy than folder ones.
  POST_TRACKING_STARTED_AT_KEY = "product_files_archives:post_download_tracking_started_at"
  # RemoveDeletedFilesFromS3Job sends one delete request per archive, so this bounds its next run.
  MAX_DELETIONS_PER_RUN = 25_000
  BATCH_SIZE = 1_000

  def perform(dry_run = false)
    cutoff = UNUSED_AFTER.ago
    tracking_window_complete = tracking_window_complete?(TRACKING_STARTED_AT_KEY)
    post_tracking_window_complete = tracking_window_complete?(POST_TRACKING_STARTED_AT_KEY)
    dry_run ||= !tracking_window_complete || !Feature.active?(FEATURE_FLAG)
    counts = { never_downloaded: 0, would_delete: 0, deleted: 0 }

    # Bundles go first: they are the largest ZIPs and among the newest rows, so in id order the cap
    # would hold them back until the folder backlog is gone.
    delete_unused(ProductFilesArchive.bundle_archives, cutoff, counts, dry_run:) if post_tracking_window_complete
    archives = ProductFilesArchive.folder_archives
    archives = archives.or(ProductFilesArchive.post_archives) if post_tracking_window_complete
    delete_unused(archives, cutoff, counts, dry_run:)

    cap_reached = counts[:would_delete] >= MAX_DELETIONS_PER_RUN
    Rails.logger.info("DeleteUnusedProductFilesArchivesJob dry_run=#{dry_run} #{counts.map { |name, count| "#{name}=#{count}" }.join(" ")} cap_reached=#{cap_reached} tracking_window_complete=#{tracking_window_complete} post_tracking_window_complete=#{post_tracking_window_complete}")
  end

  private
    def delete_unused(archives, cutoff, counts, dry_run:)
      stale = ProductFilesArchive.alive
        .where(updated_at: ...cutoff)
        .where("last_downloaded_at IS NULL OR last_downloaded_at < ?", cutoff)
      unused = archives.merge(stale)
      last_id = 0

      while counts[:would_delete] < MAX_DELETIONS_PER_RUN
        ReplicaLagWatcher.watch
        # Walks forward by id so each run reads every alive row at most once.
        rows = unused.where(id: (last_id + 1)..).order(:id).limit(BATCH_SIZE).pluck(:id, :last_downloaded_at)
        break if rows.empty?

        last_id = rows.last.first
        rows = rows.first(MAX_DELETIONS_PER_RUN - counts[:would_delete])
        counts[:would_delete] += rows.size
        counts[:never_downloaded] += rows.count { |_, last_downloaded_at| last_downloaded_at.nil? }
        next if dry_run

        # Rechecks staleness, so a download since the read keeps its ZIP, but not `archives`: its
        # bundle subquery would lock product rows. update_all: a PaperTrail version per dropped
        # cache row would only bloat versions.
        counts[:deleted] += stale.where(id: rows.map(&:first)).update_all(deleted_at: Time.current)
      end
    end

    def tracking_window_complete?(key)
      $redis.set(key, Time.current.to_i, nx: true)
      tracking_started_at = Integer($redis.get(key), exception: false)
      tracking_started_at.present? && tracking_started_at <= MIN_TRACKING_PERIOD.ago.to_i
    end
end
