# frozen_string_literal: true

# Mails every buyer on a ZIP's email waitlist once its build has finished: a link when it is ready,
# or a note to download the files one by one when it failed or is too large.
class SendProductFilesArchiveEmailsJob
  include Sidekiq::Job
  include DatabaseRoleRouting
  sidekiq_options retry: 3, queue: :default

  def perform(product_files_archive_id)
    # Enqueued as the build's outcome commits, which a replica may not have yet.
    with_primary_database do
      archive = ProductFilesArchive.find_by(id: product_files_archive_id)
      return if archive.nil?

      if archive.deleted?
        # The seller changed the bundle while it was building: wait on the build of the new contents.
        while (url_redirect_id = archive.pop_email_waitlist)
          UrlRedirect.find_by(id: url_redirect_id)&.request_bundle_archive
        end
      elsif archive.build_finished?
        mail = archive.ready? ? :zip_ready : :zip_failed
        while (url_redirect_id = archive.pop_email_waitlist)
          CustomerMailer.public_send(mail, url_redirect_id).deliver_later(queue: "default")
        end
      end
    end
  end
end
