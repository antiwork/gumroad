# frozen_string_literal: true

# Staff override for a post blast that is waiting for the seller's daily large-email slot.
# Records the quota decision the way the job does (SET NX), removes the copy the quota deferred
# to the overnight window, and enqueues the send now. The slot key itself is left alone.
class PostBlastQuotaOverride
  class NotOverridable < StandardError; end

  def initialize(blast:)
    @blast = blast
  end

  # Returns { removed_scheduled_copies: n, wake_confirmed: bool }. Raises NotOverridable with a reason message.
  def perform!
    refuse_unless_waiting!

    admitted_key = RedisKey.blast_quota_admitted(@blast.id)
    unless @waking_again
      claimed = $redis.set(admitted_key, Time.current.utc.iso8601, nx: true, ex: AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i)
      raise NotOverridable, "the blast already has a quota decision" unless claimed
    end

    removed = remove_scheduled_copies
    begin
      PostBlastSender.resume(@blast)
    rescue TemporalClient::TimedOut
      # The wake may have landed and the blast be sending on this decision, so it stays. If it didn't,
      # the workflow finds the decision when its wait ends.
      return { removed_scheduled_copies: removed, wake_confirmed: false }
    rescue *TemporalClient::ERRORS => e
      # Undone so the override can be tried again: the waiting workflow would otherwise find the
      # decision only when its wait ends.
      $redis.del(admitted_key) unless @waking_again
      raise NotOverridable, "Temporal didn't take the wake (#{e.message}); nothing changed, try again in a few minutes"
    end
    { removed_scheduled_copies: removed, wake_confirmed: true }
  end

  private
    def refuse_unless_waiting!
      @blast.reload
      raise NotOverridable, "the blast is already completed" if @blast.completed_at.present?
      raise NotOverridable, "the blast is expired (#{@blast.expiry_reason || "quota"})" if @blast.expired_at.present?
      raise NotOverridable, "the blast has already started delivering" if @blast.first_email_delivered_at.present?
      @waking_again = waiting_for_wake?
      raise NotOverridable, "the blast already has a quota decision" if $redis.exists?(RedisKey.blast_quota_admitted(@blast.id)) && !@waking_again
      raise NotOverridable, "the blast is not waiting for the daily limit" unless deferred_until&.future?
    end

    # An earlier override whose wake timed out leaves its decision while the workflow may still sleep, so
    # trying again sends only the wake. Admission clears the deferral marker, so once a wake has landed
    # the check below refuses.
    def waiting_for_wake?
      decision = $redis.get(RedisKey.blast_quota_admitted(@blast.id))
      @blast.sender == PostEmailBlast::TEMPORAL && decision.present? && decision != PostBlastQuotaAdmission::EXPIRED_QUOTA_DECISION
    end

    def deferred_until
      raw = $redis.get(RedisKey.blast_quota_deferred_until(@blast.id))
      Time.zone.parse(raw) if raw.present?
    end

    # The deferral marker names the run time, so only that slice of the zset is read.
    def remove_scheduled_copies
      run_at = deferred_until
      return 0 if run_at.nil?

      entries = Sidekiq::ScheduledSet.new.fetch((run_at.to_f - 2)..(run_at.to_f + 2))
      entries.select { _1.klass == SendPostBlastEmailsJob.name && _1.args == [@blast.id] }.each(&:delete).size
    end
end
