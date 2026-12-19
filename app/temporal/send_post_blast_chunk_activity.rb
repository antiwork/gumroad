# frozen_string_literal: true

require "temporalio/activity"

# Sends one range of the blast's send list, a batch of provider calls at a time. Each batch's end is
# heartbeated, so a retry resumes after the last batch handed off; the sent rows still catch a batch
# whose handoff landed just before a crash.
class SendPostBlastChunkActivity < Temporalio::Activity::Definition
  include PostBlastActivity

  def execute(blast_id, offset, limit)
    find_blast(blast_id)
    ensure_sendable!
    @filters = @post.audience_members_filter_params
    context = Temporalio::Activity::Context.current
    position = context.info.heartbeat_details.first || offset
    chunk_end = offset + limit

    TemporalHeartbeat.during(position) do |heartbeat|
      while position < chunk_end
        stop_if_canceled!(context)
        member_ids = $redis.lrange(send_list_key, position, [position + recipients_slice_size, chunk_end].min - 1)
        raise Temporalio::Error::ApplicationError.new("Blast #{@blast.id} has no send list at #{position}", type: "PostBlastSendListMissing", non_retryable: true) if member_ids.empty?

        send_batch(member_ids.map(&:to_i))
        raise_ended("the seller's newsletter retired") if @stopped_for_retired_newsletter

        position += member_ids.size
        heartbeat.checkpoint(position)
        next if position >= chunk_end

        @blast.reload
        @post.reload
        ensure_sendable!
      end
    end
  end

  private
    def send_batch(member_ids)
      @members = revalidate_snapshotted_members(member_ids)
      # An email blanked since the load raises at the provider and fails the whole chunk (gumroad-private#2338).
      remove_members_without_email
      @blast.resend? ? remove_members_resent_already : remove_already_emailed_members
      send_members(@members)
    end

    # Asks about this batch's emails only; the blast's whole set grows to its audience size.
    def remove_members_resent_already
      return if @members.empty?

      resent = $redis.smismember(RedisKey.blast_sent_emails(@blast.id), @members.map(&:email))
      @members = @members.reject.with_index { |_, index| resent[index] }
    end

    # A worker shutting down hands the rest of the chunk to another one straight away, rather than
    # leaving it to the heartbeat timeout.
    def stop_if_canceled!(context)
      raise Temporalio::Error::CanceledError, "Chunk canceled" if context.cancellation.canceled?
      return unless context.worker_shutdown_cancellation.canceled?

      raise Temporalio::Error::ApplicationError.new("Worker shutting down", type: "WorkerShutdown", next_retry_delay: 1)
    end
end
