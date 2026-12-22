# frozen_string_literal: true

require "temporalio/activity"

# Decides the seller's daily large-blast slot for the blast. Returns nil once it may send, or the
# ISO 8601 time to ask again; the workflow sleeps until then.
class AdmitPostBlastActivity < Temporalio::Activity::Definition
  include PostBlastActivity

  def execute(blast_id, recipient_count)
    find_blast(blast_id)
    ensure_sendable!
    raise_ended("the large-blast slot stayed taken past its content window") if expire_stale_quota_deferral

    if admitted?(recipient_count)
      # Once per blast, so a later run keeps the count the chunks have already settled against.
      $redis.set(RedisKey.blast_pending_recipients(@blast.id), recipient_count, nx: true, ex: PostBlastSending::PENDING_RECIPIENTS_TTL.to_i)
      return
    end
    defer
  end

  private
    # The marker is what the seller's page, the stalled-blast monitor and a staff override read. An
    # earlier attempt's marker that is still ahead is kept, so a retry or a wake doesn't draw a new
    # time in the window.
    def defer
      raise_ended("the large-blast slot stayed taken past its content window") if $redis.get(RedisKey.blast_quota_admitted(@blast.id)) == EXPIRED_QUOTA_DECISION

      # Before drawing a time: a new draw can land past the content window and expire a blast whose
      # earlier time is still good.
      reserved = @blast.quota_deferred_until
      return reserved.utc.iso8601 if reserved&.future?

      run_at = @recheck_at || SellerLargeBlastQuota.deferred_run_at
      if SellerLargeBlastQuota.past_content_window?(requested_at: @blast.requested_at, run_at:)
        raise_ended("the large-blast slot stayed taken past its content window") if expire_past_content_window
        # An override or a delivery recorded the decision first, so asking again admits.
        return Time.current.utc.iso8601
      end

      reserve_quota_deferral(run_at) ? run_at.utc.iso8601 : $redis.get(RedisKey.blast_quota_deferred_until(@blast.id))
    end
end
