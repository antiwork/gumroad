# frozen_string_literal: true

class SendProductFilesArchiveEmailsJob
  include Sidekiq::Job
  include DatabaseRoleRouting

  sidekiq_options retry: 5, queue: :default, lock: :while_executing, lock_timeout: 0,
                  lock_ttl: 1.hour.to_i, on_conflict: { server: :reschedule }

  BATCH_SIZE = 100
  CHECK_INTERVAL = 5.minutes

  def self.lock_args(args) = [args.first]

  def self.check_key(id) = "product_files_archive:email_check:#{id}"

  def self.ensure_delivery_check(id)
    key = check_key(id)
    return true if $redis.exists?(key)

    # Store the marker after Sidekiq accepts the job. Concurrent requests can safely schedule an extra check.
    jid = perform_in(CHECK_INTERVAL, id, true)
    return false unless jid

    $redis.set(key, jid, ex: CHECK_INTERVAL.to_i * 2)
    true
  end

  def perform(product_files_archive_id, scheduled_check = false)
    with_primary_database do
      archive = ProductFilesArchive.find_by(id: product_files_archive_id)
      return unless archive

      $redis.del(self.class.check_key(archive.id)) if scheduled_check
      unless archive.deleted? || archive.build_finished?
        if scheduled_check && archive.waiting_buyer_ids(1).any? && !self.class.ensure_delivery_check(archive.id)
          raise "Could not schedule the next ZIP email check"
        end
        return
      end

      buyers = archive.waiting_buyer_ids(BATCH_SIZE)
      buyers.each do |id|
        if archive.ready? && !archive.deleted?
          queue_email(:zip_ready, id)
        else
          notify_current_result(id, start_build: archive.deleted?)
        end
        # A retry must still find this buyer if the queue or the replacement waitlist fails.
        archive.remove_waiting_buyer(id)
      end
      if buyers.size == BATCH_SIZE && !self.class.perform_async(archive.id)
        raise "Could not queue the next ZIP email batch"
      end
    end
  end

  private
    def notify_current_result(id, start_build:)
      redirect = UrlRedirect.find_by(id:)
      return unless redirect

      _archive, status = redirect.request_bundle_archive(email_promised: true, start_build:)
      case status.fetch(:status)
      when "ready" then queue_email(:zip_ready, id)
      when "failed" then queue_email(:zip_failed, id)
      when "preparing"
        raise "Could not transfer ZIP email to the replacement waitlist" unless status[:email]
      end
    end

    def queue_email(mail, id)
      job = CustomerMailer.public_send(mail, id).deliver_later(queue: "default")
      raise ActiveJob::EnqueueError, "Could not enqueue ZIP email" unless job
    end
end
