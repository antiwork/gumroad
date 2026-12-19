# frozen_string_literal: true

# The daily large-blast quota decision for a blast. The includer sets @blast and @post, and reads
# @recheck_at after a refusal.
module PostBlastQuotaAdmission
  extend ActiveSupport::Concern

  private
    # Admission to the daily quota is per blast, once, and recorded when granted: the
    # delivery stamp arrives from the ESP later, so a kill in between must not send a
    # resume back through the quota to claim a second day. Expiry writes this key too (SET NX),
    # so only one of admission and expiry wins.
    def admitted?(recipient_count)
      admitted_key = RedisKey.blast_quota_admitted(@blast.id)
      decision = $redis.get(admitted_key)
      return false if decision == EXPIRED_QUOTA_DECISION

      unless @blast.first_email_delivered_at.present? || decision
        return false if yield_slot_to_earlier_blast?(recipient_count)

        return false unless SellerLargeBlastQuota.allow?(
          seller_id: @post.seller_id,
          kind: "post_blast",
          blast_id: @blast.id,
          recipient_count:
        )
        $redis.set(admitted_key, Time.current.utc.iso8601, nx: true, ex: AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i)
        decision = $redis.get(admitted_key)
        if decision == EXPIRED_QUOTA_DECISION
          # Lost the race to an expiry after claiming: the slot must not stay held by a blast that never sends.
          SellerLargeBlastQuota.release(seller_id: @post.seller_id, blast_id: @blast.id, kind: "post_blast")
          return false
        end
      end
      return false if decision == EXPIRED_QUOTA_DECISION

      $redis.del(RedisKey.blast_quota_deferred_until(@blast.id))
      true
    end

    EXPIRED_QUOTA_DECISION = "expired"

    # Overwrites a marker only once its time has passed. ISO 8601 UTC strings order as times.
    RESERVE_QUOTA_DEFERRAL = <<~LUA
      local current = redis.call("GET", KEYS[1])
      if current and current > ARGV[2] then return 0 end
      redis.call("SET", KEYS[1], ARGV[1], "EX", ARGV[3])
      return 1
    LUA

    # One deferral per blast: false while an earlier attempt's marker is still ahead. The monitor reads
    # the marker as DEFERRED while it is ahead and as a lost sender once it has passed.
    def reserve_quota_deferral(run_at)
      argv = [run_at.utc.iso8601, Time.current.utc.iso8601, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i]
      $redis.eval(RESERVE_QUOTA_DEFERRAL, keys: [RedisKey.blast_quota_deferred_until(@blast.id)], argv:).to_i == 1
    end

    # The slot belongs to the earliest-requested large blast. A later large blast steps aside when an
    # earlier one from the same seller is still waiting: until tomorrow if that one is known to be
    # large, or a few minutes if it is still loading its audience and may turn out small. Sets
    # `@recheck_at` for the second case.
    def yield_slot_to_earlier_blast?(recipient_count)
      @recheck_at = nil
      return false if recipient_count < SellerLargeBlastQuota.threshold

      case SellerLargeBlastQuota.earlier_blast_waiting(blast: @blast)
      when :large
        Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} yielding the daily large-blast slot to an earlier request")
        true
      when :loading
        @recheck_at = SellerLargeBlastQuota::EARLIER_BLAST_RECHECK_DELAY.from_now
        Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} waiting for an earlier request to finish loading before claiming the daily large-blast slot")
        true
      else
        false
      end
    end

    # A deferred copy that runs after the content window must not send a stale email just
    # because its slot is free now. Never-deferred and already-admitted blasts are unaffected.
    def stale_quota_deferral?
      return false if @blast.first_email_delivered_at.present?

      decision = $redis.get(RedisKey.blast_quota_admitted(@blast.id))
      return true if decision == EXPIRED_QUOTA_DECISION
      return false if decision.present? || !$redis.exists?(RedisKey.blast_quota_deferred_until(@blast.id))

      SellerLargeBlastQuota.past_content_window?(requested_at: @blast.requested_at, run_at: Time.current)
    end

    def expire_stale_quota_deferral
      stale_quota_deferral? && expire_past_content_window
    end

    # Another deferral would only delay a stale email, so this ends the blast with a visible
    # reason. The first copy to write the quota decision wins; the loser leaves its state alone.
    def expire_past_content_window
      admitted_key = RedisKey.blast_quota_admitted(@blast.id)
      claimed = $redis.set(admitted_key, EXPIRED_QUOTA_DECISION, nx: true, ex: AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i)
      return false unless claimed || $redis.get(admitted_key) == EXPIRED_QUOTA_DECISION

      rows = PostEmailBlast.expire(@blast.id, reason: PostEmailBlast::EXPIRY_QUOTA)
      if rows.zero? && !PostEmailBlast.where(id: @blast.id).where.not(expired_at: nil).exists?
        # A delivery landed first, so the blast is live. Release the decision instead of blocking it.
        $redis.del(admitted_key) if claimed
        return false
      end

      clear_blast_state(keep_quota_decision: true)
      # A copy that claimed the slot and died before recording admission leaves it named after this blast.
      SellerLargeBlastQuota.release(seller_id: @post.seller_id, blast_id: @blast.id, kind: "post_blast")
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} expired: the daily large-blast quota stayed taken past the content window")
      true
    end
end
