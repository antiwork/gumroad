# frozen_string_literal: true

# Creates the archive row for one folder that a buyer or the seller asked to download;
# UpdateProductFilesArchiveWorker then builds the ZIP. The product lock serializes this against
# saves, which invalidate stale archives inside their transaction. enqueue_for also reserves post
# builds, which GeneratePostArchiveJob runs.
class GenerateProductFilesArchivesJob
  include Sidekiq::Job

  # Bounds a lock stranded between the lock write and the push; until it expires every enqueue for
  # the ZIP returns a nil jid with nothing queued.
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

  def self.post_cooldown_key(post_id)
    "post_archive_build_cooldown:#{post_id}"
  end

  # Nil for an owner that gets no ZIP built on request.
  def self.cooldown_key_for(owner, folder_id)
    case owner
    when Installment then post_cooldown_key(owner.id)
    when BaseVariant then (product = owner.owning_product) && cooldown_key(product.id, owner.id, folder_id)
    when Link then cooldown_key(owner.id, nil, folder_id)
    end
  end
  private_class_method :cooldown_key_for

  # Runs on every download poll, so the cheap checks come first. A post has one ZIP, so folder_id
  # is nil for it.
  def self.enqueue_for(owner, folder_id)
    if owner.is_a?(Installment)
      return if owner.deleted? || owner.post_archive_build_blocked?

      reserve_and_enqueue(cooldown_key_for(owner, nil), -> { owner.post_archive_buildable? },
                          post_id: owner.id, post_archive_build_enqueue_failed: true) do
        GeneratePostArchiveJob.perform_async(owner.id)
      end
      return
    end
    return if folder_id.blank? || !(owner.is_a?(Link) || owner.is_a?(BaseVariant))
    return if owner.folder_archive_build_blocked?(folder_id)

    product = owner.is_a?(BaseVariant) ? owner.owning_product : owner
    return if product.nil? || product.deleted?

    variant_id = owner.is_a?(BaseVariant) ? owner.id : nil
    reserve_and_enqueue(cooldown_key_for(owner, folder_id), -> { owner.folder_archive_buildable?(folder_id) },
                        product_id: product.id, folder_id:, folder_archive_build_enqueue_failed: true) do
      perform_async(product.id, folder_id, variant_id)
    end
  end

  # The cooldown reservation outlives the push until the job's row appears, so it marks a queued build.
  # An unreachable Redis reads as queued, so a poll waits rather than failing the download.
  def self.queued_for?(owner, folder_id)
    key = cooldown_key_for(owner, folder_id)
    key.present? && $redis.exists?(key)
  rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS
    true
  end

  # Holds the build for ENQUEUE_COOLDOWN, then runs the block that pushes it.
  def self.reserve_and_enqueue(key, buildable, error_context)
    token = SecureRandom.hex(16)
    reserved = false
    return if $redis.exists?(key) || !buildable.call

    reserved = $redis.set(key, token, nx: true, ex: ENQUEUE_COOLDOWN.to_i)
    return unless reserved

    # A nil jid means this ZIP's job is already queued (or its lock is stranded, which LOCK_TTL
    # bounds), so the reservation stands either way.
    yield
  rescue StandardError => e
    release_cooldown(key, token) if reserved
    Rails.logger.warn("ZIP build enqueue failed (#{key}): #{e.class} => #{e.message}")
    ErrorNotifier.notify(e, **error_context) unless ProductFile::EXPECTED_ENQUEUE_ERRORS.any? { e.is_a?(_1) }
  end
  private_class_method :reserve_and_enqueue

  # If Redis is unreachable here the reservation stands until it expires.
  def self.release_cooldown(key, token)
    $redis.eval(RELEASE_COOLDOWN_IF_HELD, keys: [key], argv: [token])
  rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS => e
    Rails.logger.warn("ZIP build cooldown release skipped: #{e.class}")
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
