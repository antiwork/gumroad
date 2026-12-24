# frozen_string_literal: true

# Imports a claimed partner migration's products as drafts for the claiming creator.
#
# `results` records each product by its index in the payload, in the same transaction that creates
# the product. A retry skips the products already recorded, so it does not create duplicates.
class PartnerMigrationImportJob
  include Sidekiq::Job
  # Runs on its own capsule in the long-running workers (see config/initializers/sidekiq.rb).
  # unique_across_queues keeps the lock key independent of the queue name, so moving the job to
  # another queue later does not split its lock.
  sidekiq_options queue: :partner_import, retry: 5, lock: :until_executed, unique_across_queues: true

  AVATAR_DOWNLOAD_DURATION = 1.minute

  # Releases the lock that a killed worker left. Only for a stalled import, which has no live worker.
  def self.release_lock(partner_migration_id)
    SidekiqUniqueJobs::Unlockable.delete!(get_sidekiq_options.transform_keys(&:to_s).merge("class" => name, "queue" => get_sidekiq_options["queue"].to_s, "args" => [partner_migration_id]))
  end

  def self.enqueue_releasing_lock(partner_migration_id)
    release_lock(partner_migration_id)
    perform_async(partner_migration_id)
  end

  # Errors that a retry cannot fix. The product is recorded as failed and the import continues.
  # Other errors, such as a network error or PartnerMigration::RemoteFileTransfer::TemporaryError,
  # reach Sidekiq, which retries the job.
  PRODUCT_ERRORS = [
    PartnerMigration::RemoteFileTransfer::Error, SsrfFilter::Error, URI::InvalidURIError,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved, Link::LinkInvalid
  ].freeze

  # The seller closed the account or was suspended after the claim.
  class AccountInactive < StandardError; end

  sidekiq_retries_exhausted do |job, exception|
    ApplicationRecord.connected_to(role: :writing) do
      migration = PartnerMigration.find_by(id: job["args"].first)
      next unless migration

      failed = migration.with_lock do
        next false unless migration.status == PartnerMigration::STATUS_CLAIMED

        migration.update!(status: PartnerMigration::STATUS_FAILED, completed_at: Time.current, failure_reason: exception.message.truncate(PartnerMigration::MAX_FAILURE_REASON_LENGTH))
      end
      ErrorNotifier.notify(exception, partner_migration_id: migration.id) if failed
      PartnerMigrationNotificationJob.perform_async(migration.id) if migration.completed_at
    end
  end

  def perform(partner_migration_id)
    # The claim may not have replicated yet.
    ApplicationRecord.connected_to(role: :writing) do
      migration = PartnerMigration.find(partner_migration_id)
      # A manual retry enqueues inside its transaction, so wait for that transaction to commit.
      started = migration.with_lock do
        next false unless migration.status == PartnerMigration::STATUS_CLAIMED

        migration.update!(import_started_at: Time.current)
      end
      unless started
        # Retry a failed notification enqueue without importing the products again.
        PartnerMigrationNotificationJob.perform_async(migration.id) if migration.completed_at
        return
      end

      # Closing an account deletes the products it has, so an import must not add more after that.
      return stop_for_inactive_account(migration) unless account_active?(migration)

      attach_profile_avatar(migration)

      # An error that a retry may fix does not hold back the products after it. The job imports them,
      # then raises the first such error, so the Sidekiq retry imports only the products left.
      retry_error = nil
      source = migration.source
      migration.products.each_with_index do |attributes, index|
        result = migration.results&.dig(index.to_s)
        if result.nil?
          raise AccountInactive unless account_active?(migration)

          import_product(migration, index, attributes, source)
        elsif result["media_pending"]
          # A previous attempt stopped after it created the product. Retrying the media could add
          # the same covers twice, so report it instead.
          record_result(migration, index, { "product_id" => result["product_id"], "warnings" => ["The import stopped before the covers and thumbnail were added."], "notes" => stopped_notes(result, source) }.compact, only_while_media_pending: true)
        end
      rescue AccountInactive
        return stop_for_inactive_account(migration)
      rescue StandardError => e
        retry_error ||= e
        # A rolled-back transaction can leave a result in memory that was never saved.
        migration.reload
      end
      raise retry_error if retry_error

      status = migration.results.to_h.values.any? { _1["error"].present? } ? PartnerMigration::STATUS_FAILED : PartnerMigration::STATUS_COMPLETED
      migration.update!(status:, completed_at: Time.current)
      PartnerMigrationNotificationJob.perform_async(migration.id)
    end
  end

  private
    # Only an account that this import created takes the partner's avatar. A missing or invalid
    # picture is skipped: the seller can add one in their profile. Each attempt runs only while no product
    # result exists, and stops after AVATAR_DOWNLOAD_DURATION, so a slow picture cannot hold back the
    # products or their retries.
    def attach_profile_avatar(migration)
      user = migration.user
      url = migration.profile.to_h["avatar_url"]
      return if url.blank? || !migration.account_created || user.avatar.attached? || migration.results.present?

      migration.touch
      PartnerMigration::RemoteFileTransfer.download(url, max_bytes: User::Validations::MAXIMUM_AVATAR_FILE_SIZE, max_duration: AVATAR_DOWNLOAD_DURATION) do |tempfile, filename|
        content_type = Marcel::MimeType.for(tempfile, name: filename)
        # The seller may have set a picture while the partner's image downloaded.
        next if !user.valid_avatar_content_type?(content_type) || user.reload.avatar.attached?

        blob = ActiveStorage::Blob.create_and_upload!(io: tempfile, filename:, content_type:)
        blob.purge unless user.avatar.attach(blob)
      rescue StandardError
        blob&.purge
        raise
      end
    # The avatar is optional, so no error from it may stop the products from importing.
    rescue StandardError => e
      Rails.logger.info("Partner migration #{migration.id}: avatar not imported (#{e.class})")
    end

    def account_active?(migration)
      migration.user.reload.account_active?
    end

    def stop_for_inactive_account(migration)
      migration.with_lock do
        next unless migration.status == PartnerMigration::STATUS_CLAIMED

        migration.update!(status: PartnerMigration::STATUS_FAILED, completed_at: Time.current, failure_reason: PartnerMigration::INACTIVE_ACCOUNT_MESSAGE)
      end
    end

    def import_product(migration, index, attributes, source)
      migration.touch
      attributes = source.complete(attributes) if source
      importer = PartnerMigration::ProductImporter.new(seller: migration.user, attributes:, heartbeat: -> { migration.touch }, source:)
      # A retry sends the same product again, so a product that only the attributes reject must fail
      # before a download that can transfer many GB.
      importer.validate_product!
      file_urls = importer.download_files
      product = begin
        ActiveRecord::Base.transaction do
          # A download can take hours, so check the account again. Account closure updates this row, so the
          # lock also makes a closure wait for this product, which the closure then deletes.
          raise AccountInactive unless migration.user.lock!.account_active?

          # Another run may have saved this product meanwhile, for example a job that waited in the queue
          # while a stalled import was resumed.
          migration.lock!
          if product_recorded?(migration, index)
            importer.discard_uploaded_files
            next
          end

          importer.create_product!(file_urls).tap { record_result(migration, index, { "product_id" => _1.external_id, "media_pending" => true, "notes" => importer.notes.presence }.compact) }
        end
      rescue StandardError
        # An after_commit callback can raise after the product is saved. Its files must stay.
        importer.discard_uploaded_files unless product_recorded?(migration, index)
        raise
      end

      return if product.nil?

      warnings = importer.attach_media(product)
      record_result(migration, index, { "product_id" => product.external_id, "warnings" => warnings.presence, "notes" => importer.notes.presence }.compact)
    rescue SsrfFilter::UnresolvedHostname
      # A DNS lookup can fail for a moment, so Sidekiq retries it.
      raise
    rescue *PRODUCT_ERRORS => e
      # A saved product keeps its result. The retry reports its unfinished media.
      raise if product_recorded?(migration, index)

      record_result(migration, index, { "error" => e.message })
    end

    def stopped_notes(result, source)
      return result["notes"] unless source&.partial_products?

      [*result["notes"], "The import stopped while we copied the images. Check them in the draft."]
    end

    def product_recorded?(migration, index)
      PartnerMigration.where(id: migration.id).pick(:results)&.key?(index.to_s)
    end

    # Merges into the stored results under the lock, so a run that overlaps after a resume cannot
    # overwrite results that the other run recorded.
    def record_result(migration, index, result, only_while_media_pending: false)
      migration.with_lock do
        # An overlapping run may have saved this product after this run checked, so keep its product.
        next if result.key?("error") && migration.results&.dig(index.to_s, "product_id")
        # ... or finished its media, so keep that run's warnings.
        next if only_while_media_pending && !migration.results&.dig(index.to_s, "media_pending")

        migration.update!(results: (migration.results || {}).merge(index.to_s => result))
      end
    end
end
