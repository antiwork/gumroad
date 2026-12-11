# frozen_string_literal: true

class SendProductFilesArchiveEmailsJob
  include Sidekiq::Job
  include DatabaseRoleRouting

  sidekiq_options retry: 5, queue: :default, lock: :while_executing, lock_timeout: 0,
                  lock_ttl: 1.hour.to_i, on_conflict: { server: :reschedule }

  BATCH_SIZE = 100

  def perform(product_files_archive_id)
    with_primary_database do
      archive = ProductFilesArchive.find_by(id: product_files_archive_id)
      return unless archive && (archive.deleted? || archive.build_finished?)

      buyers = archive.waiting_buyer_ids(BATCH_SIZE)
      buyers.each do |id|
        if archive.deleted?
          transfer_email(id)
        else
          queue_email(archive.ready? ? :zip_ready : :zip_failed, id)
        end
        # A retry must still find this buyer if the queue or the replacement waitlist fails.
        archive.remove_waiting_buyer(id)
      end
      self.class.perform_async(archive.id) if buyers.size == BATCH_SIZE
    end
  end

  private
    def transfer_email(id)
      redirect = UrlRedirect.find_by(id:)
      return unless redirect

      _archive, status = redirect.request_bundle_archive(email_promised: true)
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
