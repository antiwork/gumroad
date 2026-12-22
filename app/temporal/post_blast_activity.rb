# frozen_string_literal: true

# Shared by the activities of SendPostBlastWorkflow. Each attempt reads the blast and post afresh,
# so a retry sees whatever ended or changed them since the last one.
module PostBlastActivity
  extend ActiveSupport::Concern

  included do
    include ActionView::Helpers::SanitizeHelper
    include PostBlastSending
    include PostBlastPreparation
    include PostBlastQuotaAdmission
    # Cancellation is checked between provider calls instead: raised mid-call, it could land after the
    # provider accepted a batch and before its sent rows are written.
    activity_cancel_raise false
  end

  private
    # On the primary: a replica behind the sender claim would read as a blast Sidekiq sends, and the
    # workflow would end without emailing anyone.
    def find_blast(blast_id)
      with_primary_database do
        @blast = PostEmailBlast.find(blast_id)
        @post = @blast.post
      end
    end

    # Ends the workflow's remaining work once the blast has nothing left to send, stopping the row the
    # way the Sidekiq sender does when its post can no longer send. Ownership is checked first: the
    # other checks can stop the blast, and a run that lost the claim to Sidekiq must not.
    def ensure_sendable!
      raise_ended("Sidekiq sends it") unless @blast.sender == PostEmailBlast::TEMPORAL
      raise_ended("it is already complete or expired") unless @blast.completed_at.nil? && @blast.expired_at.nil?
      unless @post.alive? && @post.published? && @post.send_emails?
        end_if_post_unsendable
        raise_ended("its post can no longer send")
      end
      raise_ended("the seller's newsletter retired") if stop_for_retired_newsletter?
    end

    def raise_ended(reason)
      raise Temporalio::Error::ApplicationError.new("Blast #{@blast.id} ended: #{reason}", type: SendPostBlastWorkflow::ENDED_ERROR_TYPE, non_retryable: true)
    end

    def send_list_key
      RedisKey.blast_send_list(@blast.id)
    end

    # The list and a resend's record of who it reached must outlive a long pause. An attempt lasts a
    # day at most, so renewing them as each one starts is enough.
    def keep_send_state
      $redis.expire(send_list_key, PostBlastPreparation::AUDIENCE_SNAPSHOT_TTL.to_i)
      $redis.expire(RedisKey.blast_sent_emails(@blast.id), PostBlastSending::BLAST_DEDUPE_TTL.to_i)
    end
end
