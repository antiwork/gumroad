# frozen_string_literal: true

# Creates the archive row for one folder that a buyer or the seller asked to download;
# UpdateProductFilesArchiveWorker then builds the ZIP. The product lock serializes this against
# saves, which invalidate stale archives inside their transaction.
class GenerateProductFilesArchivesJob
  include Sidekiq::Job

  # Bounds a lock stranded between the lock write and the push; until it expires every enqueue for
  # the folder returns a nil jid with nothing queued.
  LOCK_TTL = 1.hour
  # Covers the gap between the job starting, which releases its lock, and its row becoming visible.
  # Kept short: a save that invalidates a queued archive makes the next poll wait it out.
  ENQUEUE_COOLDOWN = 30.seconds
  # Token-checked so a release after a failed enqueue never drops a reservation a later poll has taken.
  RELEASE_COOLDOWN_IF_HELD = <<~LUA
    if redis.call('GET', KEYS[1]) == ARGV[1] then
      return redis.call('DEL', KEYS[1])
    end
    return 0
  LUA

  # Only inserts the row, so it stays on default for the buyer who is waiting. The build runs on
  # ProductFilesArchive::FOLDER_ARCHIVE_QUEUE.
  sidekiq_options retry: 5, queue: :default, lock: :until_executing, on_conflict: :log, lock_ttl: LOCK_TTL.to_i

  def self.cooldown_key(product_id, variant_id, folder_id)
    "folder_archive_build_cooldown:#{product_id}:#{variant_id}:#{folder_id}"
  end

  # Runs on every download poll, so the cheap checks come first.
  def self.enqueue_for(owner, folder_id)
    return if folder_id.blank? || !(owner.is_a?(Link) || owner.is_a?(BaseVariant))
    return if owner.folder_archive_build_blocked?(folder_id)

    product = owner.is_a?(BaseVariant) ? owner.owning_product : owner
    return if product.nil? || product.deleted?

    variant_id = owner.is_a?(BaseVariant) ? owner.id : nil
    key = cooldown_key(product.id, variant_id, folder_id)
    token = SecureRandom.hex(16)
    reserved = false
    begin
      return if $redis.exists?(key) || !owner.folder_archive_buildable?(folder_id)

      reserved = $redis.set(key, token, nx: true, ex: ENQUEUE_COOLDOWN.to_i)
      return unless reserved

      # A nil jid means this folder's job is already queued (or its lock is stranded, which
      # LOCK_TTL bounds), so the reservation stands either way.
      perform_async(product.id, folder_id, variant_id)
    rescue StandardError => e
      release_cooldown(key, token) if reserved
      Rails.logger.warn("Folder archive build enqueue failed (product=#{product.id}, folder=#{folder_id}): #{e.class} => #{e.message}")
      unless ProductFile::EXPECTED_ENQUEUE_ERRORS.any? { e.is_a?(_1) }
        ErrorNotifier.notify(e, product_id: product.id, folder_id:, folder_archive_build_enqueue_failed: true)
      end
    end
  end

  # The cooldown reservation outlives the push until the job's row appears, so it marks a queued build.
  # An unreachable Redis reads as queued, so a poll waits rather than failing the download.
  def self.queued_for?(owner, folder_id)
    product = owner.is_a?(BaseVariant) ? owner.owning_product : owner
    return false if product.nil? || !(owner.is_a?(Link) || owner.is_a?(BaseVariant))

    $redis.exists?(cooldown_key(product.id, owner.is_a?(BaseVariant) ? owner.id : nil, folder_id))
  rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS
    true
  end

  # If Redis is unreachable here the reservation stands until it expires.
  def self.release_cooldown(key, token)
    $redis.eval(RELEASE_COOLDOWN_IF_HELD, keys: [key], argv: [token])
  rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS => e
    Rails.logger.warn("Folder archive build cooldown release skipped: #{e.class}")
  end
  private_class_method :release_cooldown

  # folder_id is nil only for jobs enqueued before folder ZIPs were built on request.
  def perform(product_id, folder_id = nil, variant_id = nil)
    return if folder_id.blank?

    product = Link.find_by(id: product_id)
    return if product.nil? || product.deleted?

    product.with_lock do
      owner = variant_id.present? ? product.alive_variants.find_by(id: variant_id) : product
      owner&.generate_folder_archive!(folder_id)
    end
  end
end
