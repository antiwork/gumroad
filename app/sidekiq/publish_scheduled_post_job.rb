# frozen_string_literal: true

class PublishScheduledPostJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(post_id, version)
    post = Installment.find(post_id)

    post.with_lock do
      return unless post.alive? # post may have been deleted
      rule = post.installment_rule
      return start_unsent_blast(post, rule) if post.published? # no need to try to publish it again

      return unless version == rule.version # the version may have changed (e.g. the post was rescheduled)
      return unless rule.alive? # the rule may have been deleted (happens when the post is published)

      post.publish!

      if post.can_be_blasted?
        blast = PostEmailBlast.create!(post:, requested_at: rule.to_be_published_at)
        PostBlastSender.start(blast)
      end
    end
  end

  private
    # A Temporal start runs after the publish commits, so an error in it retries this job with the
    # post already published and its blast without a sender.
    def start_unsent_blast(post, rule)
      return if rule.nil?

      blast = post.blasts.expirable.find_by(requested_at: rule.to_be_published_at, sender: nil, started_at: nil)
      PostBlastSender.start(blast) if blast
    end
end
