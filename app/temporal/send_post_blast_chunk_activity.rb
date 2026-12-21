# frozen_string_literal: true

require "temporalio/activity"

# Sends one range of the blast's send list, a batch of provider calls at a time. Each batch's end is
# heartbeated, so a retry resumes after the last batch handed off; the sent rows still catch a batch
# whose handoff landed just before a crash.
class SendPostBlastChunkActivity < Temporalio::Activity::Definition
  include PostBlastActivity

  HOLD_POLL_INTERVAL = 5 # seconds
  # Outlasts the longest gap between renewals, one batch's revalidation or one provider call. A
  # hard-killed attempt's claim holds its retry back until it lapses.
  CLAIM_TTL = 5.minutes

  # Shared by every chunk in the process, so the replicas see a few queries a minute however many
  # chunks are sending.
  class ReplicaLagCheck
    MAX_LAG = 10 # seconds
    INTERVAL = 5 # seconds

    def initialize
      @mutex = Mutex.new
    end

    def lagging?
      @mutex.synchronize do
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if @checked_at.nil? || now - @checked_at >= INTERVAL
          @lagging = check
          @checked_at = now
        end
        @lagging
      end
    end

    private
      # A check that fails shouldn't stop sends; the pause switch is there for that.
      def check
        ReplicaLagWatcher.lagging_beyond?(MAX_LAG)
      rescue StandardError => e
        Rails.logger.warn("[SendPostBlastChunkActivity] Replica lag check failed: #{e.class}: #{e.message}")
        false
      end
  end

  REPLICA_LAG_CHECK = ReplicaLagCheck.new

  def execute(blast_id, offset, limit)
    find_blast(blast_id)
    ensure_sendable!
    @context = Temporalio::Activity::Context.current
    position = @context.info.heartbeat_details.first || offset
    chunk_end = offset + limit

    TemporalHeartbeat.during(position) do |heartbeat|
      with_chunk_claim(offset) do
        while position < chunk_end
          renew_chunk_claim!
          hold_while_told_to
          member_ids = $redis.lrange(send_list_key, position, [position + recipients_slice_size, chunk_end].min - 1)
          raise Temporalio::Error::ApplicationError.new("Blast #{@blast.id} has no send list at #{position}", type: "PostBlastSendListMissing", non_retryable: true) if member_ids.empty?

          send_batch(member_ids.map(&:to_i))
          raise_ended("the seller's newsletter retired") if @stopped_for_retired_newsletter

          position += member_ids.size
          heartbeat.checkpoint(position)
          next if position >= chunk_end

          recheck_sendable!
        end
      end
    end
  end

  private
    def send_batch(member_ids)
      # Resolved here rather than up front: an opened or not-clicked filter scans a Dynamo partition,
      # which mustn't outlast the heartbeat timeout or run while the chunk is told to hold.
      @filters ||= @post.audience_members_filter_params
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

    # The pause switch, or replicas falling behind the primary, holds every running chunk before its
    # next batch. The chunk keeps its slot, so the hold can't let another chunk start in its place.
    def hold_while_told_to
      reason = hold_reason
      return if reason.nil?

      Rails.logger.info("[#{self.class.name}] Blast #{@blast.id} holding: #{reason}")
      loop do
        sleep HOLD_POLL_INTERVAL
        renew_chunk_claim!
        break if hold_reason.nil?
      end
      recheck_sendable!
    end

    def hold_reason
      return "paused" if $redis.exists?(RedisKey.temporal_post_blasts_paused)

      "replicas lagging" if REPLICA_LAG_CHECK.lagging?
    end

    def recheck_sendable!
      @blast.reload
      @post.reload
      ensure_sendable!
    end

    # Temporal can start a retry while the previous attempt still runs, one cut off from the server but
    # not from MySQL, Redis or the providers. Sent rows are written only after a provider accepts, so
    # this claim is what keeps two attempts from emailing the same batch.
    def with_chunk_claim(offset)
      @claim_key = RedisKey.temporal_blast_chunk_claim(@blast.id, offset)
      @claim_token = SecureRandom.uuid
      wait_for_chunk_claim
      yield
    ensure
      $redis.eval(RELEASE_CHUNK_CLAIM_IF_HELD, keys: [@claim_key], argv: [@claim_token])
    end

    def wait_for_chunk_claim
      return if claim_chunk

      Rails.logger.info("[#{self.class.name}] Blast #{@blast.id} waiting for another attempt to let go of #{@claim_key}")
      loop do
        sleep HOLD_POLL_INTERVAL
        stop_if_canceled!
        break if claim_chunk
      end
      recheck_sendable!
    end

    def claim_chunk = $redis.set(@claim_key, @claim_token, nx: true, ex: CLAIM_TTL.to_i)

    def before_provider_call = renew_chunk_claim!

    # Also where a canceled chunk stops short of its next provider call. A claim that lapsed with nobody
    # else taking it is taken back.
    def renew_chunk_claim!
      stop_if_canceled!
      renewed = $redis.eval(RENEW_CHUNK_CLAIM_IF_HELD, keys: [@claim_key], argv: [@claim_token, CLAIM_TTL.to_i]).to_i == 1
      return if renewed || claim_chunk

      raise Temporalio::Error::ApplicationError.new("Blast #{@blast.id} lost #{@claim_key} to another attempt", type: "PostBlastChunkClaimLost")
    end

    # A worker shutting down hands the rest of the chunk to another one straight away, rather than
    # leaving it to the heartbeat timeout.
    def stop_if_canceled!
      raise Temporalio::Error::CanceledError, "Chunk canceled" if @context.cancellation.canceled?
      return unless @context.worker_shutdown_cancellation.canceled?

      raise Temporalio::Error::ApplicationError.new("Worker shutting down", type: "WorkerShutdown", next_retry_delay: 1)
    end
end
