# frozen_string_literal: true

# Creates the ZIP row for a post someone asked to download; UpdateProductFilesArchiveWorker then
# builds it. GenerateProductFilesArchivesJob.enqueue_for reserves the build before pushing this.
class GeneratePostArchiveJob
  include Sidekiq::Job

  sidekiq_options retry: 5, queue: :default, lock: :until_executing, on_conflict: :log,
                  lock_ttl: GenerateProductFilesArchivesJob::LOCK_TTL.to_i

  def perform(post_id)
    post = Installment.find_by(id: post_id)
    return if post.nil? || post.deleted?

    post.with_lock { post.generate_post_archive! }
  end
end
