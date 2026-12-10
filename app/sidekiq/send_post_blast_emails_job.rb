# frozen_string_literal: true

class SendPostBlastEmailsJob
  include Sidekiq::Job
  include ActionView::Helpers::SanitizeHelper
  include PostBlastSending
  include DatabaseRoleRouting
  # Deliberately no `lock: :until_executed`. The digest keys on the blast id, and every caller
  # creates a fresh blast row before enqueuing, so it never deduplicated anything — but a hard-killed
  # worker skips its release, and the held digest then drops every later `perform_async` for that
  # blast silently, which is what made the documented recovery a no-op (gumroad-private#1816).
  sidekiq_options retry: 10, queue: :default

  # True when the sender has already handed every recipient it picked to an ESP.
  #
  # The sender publishes how many recipients it still owes (see `start_pending_recipients`),
  # and only decrements after the provider call returns — so a kill anywhere before the
  # handoff leaves a positive count. A missing key means "unknown", not "delivered": the
  # caller falls back to resuming, exactly as it did before this existed.
  def self.fully_delivered?(blast)
    return false if blast.completed_at.present?

    pending = $redis.get(RedisKey.blast_pending_recipients(blast.id))
    pending.present? && pending.to_i <= 0
  end

  def perform(blast_id)
    @blast = PostEmailBlast.find(blast_id)
    @post = @blast.post
    Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} post_id=#{@post.id}")
    return unless @blast.completed_at.nil? && @blast.expired_at.nil?
    return end_if_post_unsendable unless @post.alive? && @post.published? && @post.send_emails?
    # A retired newsletter now sends through Feature announcements; product and customer posts are unaffected.
    return if stop_for_retired_newsletter?

    # Captured before the stamp: a first-run crash and a late resume both arrive without a snapshot.
    @resume_without_snapshot = @blast.started_at.present?
    @blast.update!(started_at: Time.current) if @blast.started_at.nil?

    # A retry that finds a live partition re-enqueues its stored chunks as-is; loading and
    # revalidating the whole audience first would only be thrown away. An active key whose
    # chunk list has expired still falls through — repartitioning needs the members.
    partition_key = active_slice_partition_key
    if partition_key.present?
      chunks = load_slice_partition(partition_key)
      if chunks.present?
        # A released Relaunch send must cut a fresh partition over the whole list; resuming the
        # wave's own would only revisit recipients the wave already reached (gp#5672).
        unless discard_staged_wave_partition(partition_key)
          enqueue_partition(partition_key, chunks)
          return
        end
      end
    end

    @filters = @post.audience_members_filter_params
    # The `started_at` write above lands microseconds before this, so the proxy's
    # recent-write window would put the whole audience scan on the primary. These
    # are the most expensive queries in the job and they tolerate lag — the mailer
    # re-checks every recipient at send time — so keep them on the replica. Ends
    # before the first write below; the reading role would reject one anyway.
    with_replica_database do
      @members = load_audience_members
      remove_members_without_email
      # Before anyone already emailed is dropped: the floor applies to the audience, not to the rest.
      @audience_size = @members.size
      @delivery_counts_withheld = delivery_counts_withheld_at_send

      if @blast.resend?
        keep_emails = load_resend_emails
        @members.select! { keep_emails.include?(_1.email.downcase) }
        remove_members_already_sent_in_this_blast
      else
        # We will check each batch of emails to see if they were already messaged,
        # but we can already remove all of the ones we know have already been emailed, ahead of time (faster).
        # This check is only useful if the post has been published twice, or if this job is being retried.
        remove_already_emailed_members
      end
    end

    unless @delivery_counts_withheld.nil?
      @post.delivery_counts_withheld = @delivery_counts_withheld
      # Validation re-counts the audience, and a send already under way must not fail on it.
      @post.save!(validate: false)
    end

    return if below_behavior_floor? && expire_below_behavior_floor

    # A parent retry reloads the same stale rows a prior attempt already charged
    # and recorded as skipped. Drop them before publishing pending, or the new
    # count includes people no later slice will decrement.
    @members = drop_members_already_skipped_from_audience(@members)
    return mark_blast_as_completed if @members.empty?
    return if expire_stale_quota_deferral

    # Admission first, and against the whole audience: accepting the slot then deferring would leave
    # a staged blast whose first wave never went out, and `stage_relaunch_send` narrows `@members` to
    # the wave, which would understate a large send's size to the quota. A deferred blast writes no
    # gate state and books no gate job, so its next run stages from scratch.
    unless admitted?
      requeue_for_daily_blast_limit(run_at: @recheck_at)
      return
    end

    return unless stage_relaunch_send

    split_blast? ? enqueue_slice_jobs : send_inline
  end

  private
    # How long the audience snapshot survives in Redis. Covers the stalled-blast scan window
    # so every retry and auto-resume in it takes the PK-bound path instead of rescanning the
    # seller's audience. Once it is gone, `load_audience_members` rebuilds from MySQL.
    AUDIENCE_SNAPSHOT_TTL = AlertOnStalledPostEmailBlastsJob::LOOKBACK

    # A resume older than this, or one that already owes recipients, cannot be a first-run crash.
    AUDIENCE_SNAPSHOT_GRACE = 1.day

    # How many snapshotted member ids to revalidate per statement. Small on purpose:
    # MySQL's range optimizer silently drops the PK plan once an `IN (...)` list blows
    # its memory budget, and looks the rows up through (seller_id, email) instead —
    # a six-figure audience then scans that seller's whole membership per statement.
    # Measured on the 350k-member audience: `range`/`PRIMARY` holds to 6,000 ids and
    # has flipped to `ref`/seller_id_and_email by 6,500, with no error. 1,000 leaves
    # ~6x headroom; wall time is the same (work tracks the audience, not the slice).
    REVALIDATION_SLICE_SIZE = 1_000

    # Redis list/set writes only — no SQL — so this can stay large.
    REDIS_WRITE_SLICE_SIZE = 10_000

    # Filter params `AudienceMember.filter(as_of:)` cannot rewind: each reads state outside the
    # dated purchase, follow or affiliation (a live counter, a variant swap, a refund, an added
    # product affiliation, today's openers), or the absence of one.
    UNREBUILDABLE_FILTER_KEYS = %i[
      minimum_license_uses active_customers_only bought_variant_ids not_bought_product_ids not_bought_variant_ids affiliate_product_ids
      include_emails not_purchased_since
    ].freeze

    # Blasts above this many recipients are split into slice jobs. Small blasts send
    # inline (one short-lived job); large ones must not run for hours as a single unit.
    CHILD_SPLIT_THRESHOLD = 2_000

    # Recipients handed to each slice job. Tunable via Redis so an operator can resize
    # future split attempts without a deploy.
    CHILD_SLICE_SIZE = 2_000

    # Per statement, for up to three wider-audience counts that run before the first email. Kept well
    # under the recipient load's cap: a timeout withholds, which is the safe side. Tunable in Redis
    # because a large audience can need longer.
    BEHAVIOR_DECISION_TIMEOUT = 5.minutes

    # Decided before anyone gets the email, against the audience it goes to, so the Published page
    # and the API read a stored flag instead of resolving the behavior filter per row. The wider
    # audiences are counted by the query that loaded the recipients: a lagging Elasticsearch count
    # would be kept for good. A failed count withholds.
    def delivery_counts_withheld_at_send
      return if @blast.resend? || @blast.first_email_delivered_at.present? || !@post.behavior_filtered?

      WithMaxExecutionTime.timeout_queries(seconds: behavior_decision_timeout_seconds) do
        @post.behavior_count_withheld?(@audience_size, @filters) do |wider_params|
          # Nothing narrowed the recipients (a not-clicked post nobody clicked), so they are the wider audience.
          next @audience_size if wider_params == @filters

          AudienceMember.filter(seller_id: @post.seller_id, params: wider_params, as_of: @blast.started_at).count
        end
      end
    rescue WithMaxExecutionTime::QueryTimeoutError => e
      Rails.logger.warn("SendPostBlastEmailsJob: withholding counts of post #{@post.id} after #{e.message}")
      true
    rescue StandardError => e
      ErrorNotifier.notify(e)
      true
    end

    def behavior_decision_timeout_seconds
      ($redis.get(RedisKey.behavior_decision_max_execution_time_seconds) || BEHAVIOR_DECISION_TIMEOUT).to_i
    end

    # The audience can shrink between publishing or scheduling and the send. Once someone may have
    # got the email, finishing the send reveals nothing the started one has not.
    def below_behavior_floor?
      !@blast.resend? && @blast.first_email_delivered_at.nil? && @post.behavior_filtered? &&
        @audience_size < Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE &&
        !$redis.exists?(RedisKey.blast_pending_recipients(@blast.id))
    end

    # True when the send should stop. A blast that may have sent already, and that no other copy
    # has expired or completed, is finished instead.
    def expire_below_behavior_floor
      if PostEmailBlast.expire(@blast.id, reason: PostEmailBlast::EXPIRY_TOO_FEW_RECIPIENTS, never_sent: true).zero?
        return !PostEmailBlast.where(id: @blast.id, completed_at: nil, expired_at: nil).exists?
      end

      clear_blast_state
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} expired: the behavior-filtered audience fell below the floor")
      true
    end

    # A post deleted, unpublished or with its emails turned off between the request and this run
    # has no send left. This job is the only writer that ever revisits the blast, so returning here
    # would leave the row unfinished until the stalled-blast scan gives up on it days later.
    def end_if_post_unsendable
      # A copy that loses the stop leaves the state to the writer that ended the row, including an
      # expired quota decision kept as a fence.
      return unless PostEmailBlast.stop_for_removed_post(@blast.id).positive?

      clear_blast_state
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} expired: the post can no longer send")
    end

    # A Relaunch send goes out in two stages, because its audience is the coldest one we mail and it
    # leaves from its own domain (gp#5672). The first run picks the wave and books the gate before
    # anything goes out; a retry while the gate holds sends to the wave's own recipients and nobody
    # else; a released gate sends the remainder. False means this run may send nothing, which is a
    # wave whose member set is gone: sending would reach people the gate has not approved.
    def stage_relaunch_send
      return true unless @post.relaunch?
      return true if @audience_size < RelaunchBlastGate::MIN_STAGED_AUDIENCE

      if RelaunchBlastGate.initial?(@blast)
        @members = RelaunchBlastGate.first_wave(@members)
        RelaunchBlastGate.hold_for_gate!(@blast, members: @members)
        Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} staged the first wave (#{@members.size} of #{@audience_size})")
        return true
      end

      return true if RelaunchBlastGate.released?(@blast)
      return false unless RelaunchBlastGate.awaiting_gate?(@blast)

      wave_ids = RelaunchBlastGate.first_wave_member_ids(@blast)
      return false if wave_ids.nil?

      @members = @members.select { wave_ids.include?(_1.id.to_s) }
      true
    end

    def send_inline
      start_pending_recipients
      send_members(@members)
      mark_blast_as_completed unless @stopped_for_retired_newsletter
    end

    def split_blast?
      @members.size > child_split_threshold
    end

    # Only reached without live stored chunks — `perform` re-enqueues those directly —
    # so this always cuts a fresh partition from @members.
    def enqueue_slice_jobs
      slice_size = child_slice_size
      member_ids = @members.map(&:id)
      partition_key = slice_partition_key(member_ids, slice_size)
      chunks = member_ids.each_slice(slice_size).to_a
      partition_to_enqueue = nil
      chunks_to_enqueue = nil

      with_slice_partition_lock do
        unless @blast.reload.completed_at.present?
          active_partition_key = active_slice_partition_key
          active_chunks = active_partition_key.present? ? load_slice_partition(active_partition_key) : []

          if active_chunks.present?
            partition_to_enqueue = active_partition_key
            chunks_to_enqueue = active_chunks
          else
            write_slice_partition(partition_key, chunks)
            $redis.set(RedisKey.blast_active_slice_partition(@blast.id), partition_key, ex: SLICE_DONE_TTL.to_i)
            # Named, so the released send can tell this wave's partition from its own and drop only this one.
            if @post.relaunch? && RelaunchBlastGate.awaiting_gate?(@blast)
              $redis.set(RedisKey.blast_relaunch_wave_partition(@blast.id), partition_key, ex: SLICE_DONE_TTL.to_i)
            end
            start_pending_recipients
            partition_to_enqueue = partition_key
            chunks_to_enqueue = chunks
          end
        end
      end
      return if partition_to_enqueue.blank?

      enqueue_partition(partition_to_enqueue, chunks_to_enqueue)
    end

    def enqueue_partition(partition_key, chunks)
      total = chunks.size
      chunks.each_with_index do |member_ids, index|
        SendPostBlastEmailsSliceJob.perform_async(@blast.id, partition_key, index, total, member_ids)
      end
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} split #{chunks.sum(&:size)} recipients into #{total} slice jobs")
    end

    def active_slice_partition_key
      $redis.get(RedisKey.blast_active_slice_partition(@blast.id))
    end

    # True when the stored partition is the first wave's and the gate has released the rest. The
    # wave is over by the time a gate releases, so its partition, chunk list and record all go; the
    # caller falls through and partitions the full list instead. A released send's own partition is
    # never recorded as the wave's, so its retries resume it normally.
    def discard_staged_wave_partition(partition_key)
      return false unless @post.relaunch? && RelaunchBlastGate.released?(@blast)
      return false unless $redis.get(RedisKey.blast_relaunch_wave_partition(@blast.id)) == partition_key

      $redis.del(RedisKey.blast_slice_partition_chunks(@blast.id, partition_key))
      $redis.del(RedisKey.blast_active_slice_partition(@blast.id))
      $redis.del(RedisKey.blast_relaunch_wave_partition(@blast.id))
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} dropping the first wave's partition; the gate released the rest")
      true
    end

    def load_slice_partition(partition_key)
      $redis.lrange(RedisKey.blast_slice_partition_chunks(@blast.id, partition_key), 0, -1).map { JSON.parse(_1) }
    end

    def write_slice_partition(partition_key, chunks)
      key = RedisKey.blast_slice_partition_chunks(@blast.id, partition_key)
      $redis.del(key)
      $redis.rpush(key, chunks.map(&:to_json))
      $redis.expire(key, SLICE_DONE_TTL.to_i)
    end

    def slice_partition_key(member_ids, slice_size)
      Digest::SHA256.hexdigest("#{slice_size}:#{member_ids.join(",")}")
    end

    # Tunable via Redis so a stuck blast can be unblocked without a deploy.
    def child_split_threshold
      ($redis.get(RedisKey.blast_child_split_threshold) || CHILD_SPLIT_THRESHOLD).to_i
    end

    # Tunable via Redis so an operator can resize split blasts mid-flight without a deploy.
    def child_slice_size
      ($redis.get(RedisKey.blast_child_slice_size) || CHILD_SLICE_SIZE).to_i.clamp(1..1_000_000)
    end

    # Filter query can blow the 5-minute statement cap and a mid-run kill loses it.
    # Raised (Redis-tunable) timeout, then snapshot member ids in Redis by blast id.
    # A retry of the SAME blast re-runs the original filter restricted to those ids
    # (PK-bound), so eligibility changes drop and members added after the first
    # attempt are not picked up — fine for a send already mid-flight.
    def load_audience_members
      snapshot_key = RedisKey.blast_audience_snapshot(@blast.id)
      snapshotted_ids = $redis.lrange(snapshot_key, 0, -1)
      @audience_as_of = snapshotted_ids.empty? ? @blast.started_at : nil

      if snapshotted_ids.empty?
        # Fully delivered: nothing left to send, so skip the scan and let `perform` stamp it.
        pending = $redis.get(RedisKey.blast_pending_recipients(@blast.id))
        return [] if pending.present? && pending.to_i <= 0

        if stale_resume?(pending)
          # The per-blast sent set is a resend's only dedupe; SentPostEmail rows belong to the original send.
          if @blast.resend? && !$redis.exists?(RedisKey.blast_sent_emails(@blast.id))
            raise "missing audience snapshot and sent set for non-opener resend #{@blast.id}; refusing to rebuild"
          end
          if @filters.values_at(*UNREBUILDABLE_FILTER_KEYS).any?(&:present?)
            raise "missing audience snapshot for blast #{@blast.id}; its filter's eligibility cannot be rebuilt"
          end
        end

        # Bounded to `started_at`: a resume days later must not reach people who joined after the send.
        members = WithMaxExecutionTime.timeout_queries(seconds: audience_load_timeout_seconds) do
          AudienceMember.filter(seller_id: @post.seller_id, params: @filters, with_ids: true, as_of: @audience_as_of)
            .select(:id, :email, :purchase_id, :follower_id, :affiliate_id).to_a
        end
        write_audience_snapshot(snapshot_key, members)
        members
      else
        Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} resuming from audience snapshot (#{snapshotted_ids.size} members)")
        $redis.expire(snapshot_key, AUDIENCE_SNAPSHOT_TTL.to_i)
        revalidate_snapshotted_members(snapshotted_ids.map(&:to_i))
      end
    end

    # A first-run crash may still rebuild the live audience; a resume that delivered, owes
    # recipients, or is past the grace window has an original audience the rebuild must respect.
    def stale_resume?(pending)
      @resume_without_snapshot &&
        (@blast.first_email_delivered_at.present? || (pending.present? && pending.to_i.positive?) || @blast.started_at < AUDIENCE_SNAPSHOT_GRACE.ago)
    end

    # Existence of the audience_members row is not enough: a customer who also
    # follows KEEPS the row after unsubscribing, so a follower blast would still
    # email them from a stale snapshot. Re-run the original filter on the
    # snapshotted ids (`ids:`) for fresh rows and every original criterion.
    def revalidate_snapshotted_members(snapshotted_ids)
      # Audience filter still joins large tables; a six-figure slice can exceed
      # the default statement cap. Every RETRY takes this path, so use the same
      # raised Redis-tunable cap as the fresh load or retries dead-set.
      members = WithMaxExecutionTime.timeout_queries(seconds: audience_load_timeout_seconds) do
        snapshotted_ids.each_slice(REVALIDATION_SLICE_SIZE).flat_map do |ids_slice|
          AudienceMember.filter(seller_id: @post.seller_id, params: @filters, with_ids: true, ids: ids_slice)
            .select(:id, :email, :purchase_id, :follower_id, :affiliate_id).to_a
        end
      end

      dropped = snapshotted_ids.size - members.size
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} dropped #{dropped} snapshotted members no longer in the audience") if dropped > 0
      members
    end

    # Writes the snapshot to a temporary key first, then atomically renames it into
    # place. The retry path treats ANY non-empty list at the real key as the complete
    # audience, so a worker killed partway through the slice-by-slice write must never
    # leave a partial list there — that would make a retry send to a fraction of the
    # audience and mark the blast completed. With the rename, the real key either
    # doesn't exist (retry re-runs the filter) or is complete with its TTL already set.
    def write_audience_snapshot(snapshot_key, members)
      return if members.empty?

      tmp_key = "#{snapshot_key}:tmp"
      $redis.del(tmp_key)
      members.each_slice(REDIS_WRITE_SLICE_SIZE) do |slice|
        $redis.rpush(tmp_key, slice.map(&:id))
      end
      $redis.expire(tmp_key, AUDIENCE_SNAPSHOT_TTL.to_i)
      $redis.rename(tmp_key, snapshot_key)
    end

    # Recipient emails for a resend blast. Checkpointed in Redis by blast id — the open-tracking
    # walk is too slow to redo after a kill. Point-in-time: someone who opens (or clicks) after the
    # checkpoint may still get the resend.
    def load_resend_emails
      checkpoint_key = RedisKey.blast_resend_emails(@blast.id)
      if $redis.exists?(checkpoint_key)
        emails = $redis.smembers(checkpoint_key).to_set
        $redis.expire(checkpoint_key, AUDIENCE_SNAPSHOT_TTL.to_i) if emails.present?
        Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} resuming from resend checkpoint (#{@blast.recipient_filter}, #{emails.size} emails)")
        return emails
      end

      # The underlying queries read in primary-key-bounded batches, but the raised,
      # Redis-tunable statement cap stays as a second line of defence: it covers the
      # audience-filter query inside the same phase and any single batch that is slower
      # than expected on a heavily loaded replica.
      emails = WithMaxExecutionTime.timeout_queries(seconds: audience_load_timeout_seconds) do
        (@blast.to_opened_non_clickers? ? @post.opened_non_clicker_emails : @post.unopened_recipient_emails).to_set
      end
      write_resend_checkpoint(checkpoint_key, emails)
      emails
    end

    # Same atomic write as the audience snapshot: build the set under a temporary key and
    # rename it into place, so an attempt killed partway through the write can never
    # leave a partial set that a later attempt would mistake for the complete answer and
    # send to a fraction of the resend's recipients.
    def write_resend_checkpoint(checkpoint_key, emails)
      return if emails.empty?

      tmp_key = "#{checkpoint_key}:tmp"
      $redis.del(tmp_key)
      emails.each_slice(REDIS_WRITE_SLICE_SIZE) do |slice|
        $redis.sadd(tmp_key, slice)
      end
      $redis.expire(tmp_key, AUDIENCE_SNAPSHOT_TTL.to_i)
      $redis.rename(tmp_key, checkpoint_key)
    end

    # A blank-email member reaches the provider slice and raises there, and every retry re-reads
    # the same audience and dies on the same slice — ten retries later the blast is in the dead
    # set with the rest of the audience never emailed (gumroad-private#2338).
    def remove_members_without_email
      before = @members.size
      @members.select! { _1.email.present? }
      dropped = before - @members.size
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} dropped #{dropped} members without an email") if dropped > 0
    end

    # Tunable via Redis so a stuck blast can be unblocked without a deploy.
    def audience_load_timeout_seconds
      ($redis.get(RedisKey.audience_member_load_max_execution_time_seconds) || 1.hour).to_i
    end

    # Admission to the daily quota is per blast, once, and recorded when granted: the
    # delivery stamp arrives from the ESP later, so a kill in between must not send a
    # resume back through the quota to claim a second day. Expiry writes this key too (SET NX),
    # so only one of admission and expiry wins.
    def admitted?
      admitted_key = RedisKey.blast_quota_admitted(@blast.id)
      decision = $redis.get(admitted_key)
      return false if decision == EXPIRED_QUOTA_DECISION

      unless @blast.first_email_delivered_at.present? || decision
        return false if yield_slot_to_earlier_blast?

        return false unless SellerLargeBlastQuota.allow?(
          seller_id: @post.seller_id,
          kind: "post_blast",
          blast_id: @blast.id,
          recipient_count: @members.size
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

    # The slot belongs to the earliest-requested large blast. A later large blast steps aside when an
    # earlier one from the same seller is still waiting: until tomorrow if that one is known to be
    # large, or a few minutes if it is still loading its audience and may turn out small. Sets
    # `@recheck_at` for the second case.
    def yield_slot_to_earlier_blast?
      @recheck_at = nil
      return false if @members.size < SellerLargeBlastQuota.threshold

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

    # Overwrites a marker only once its time has passed. ISO 8601 UTC strings order as times.
    RESERVE_QUOTA_DEFERRAL = <<~LUA
      local current = redis.call("GET", KEYS[1])
      if current and current > ARGV[2] then return 0 end
      redis.call("SET", KEYS[1], ARGV[1], "EX", ARGV[3])
      return 1
    LUA

    # One deferred copy per blast: the marker is reserved before the enqueue, so concurrent
    # attempts that meet the same closed quota cannot each schedule the blast. The monitor
    # reads the marker as DEFERRED while it is ahead and as a lost job once it has passed.
    def requeue_for_daily_blast_limit(run_at: nil)
      # A copy that lost the race to an expiry must not re-create the marker it cleared.
      return if $redis.get(RedisKey.blast_quota_admitted(@blast.id)) == EXPIRED_QUOTA_DECISION

      deferred_key = RedisKey.blast_quota_deferred_until(@blast.id)
      run_at ||= SellerLargeBlastQuota.deferred_run_at
      return expire_past_content_window if SellerLargeBlastQuota.past_content_window?(requested_at: @blast.requested_at, run_at:)

      argv = [run_at.utc.iso8601, Time.current.utc.iso8601, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i]
      unless $redis.eval(RESERVE_QUOTA_DEFERRAL, keys: [deferred_key], argv:).to_i == 1
        Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} already deferred until #{$redis.get(deferred_key)} by the daily large-blast quota")
        return
      end

      job_id = begin
        self.class.perform_at(run_at, @blast.id)
      rescue StandardError
        $redis.del(deferred_key)
        raise
      end
      if job_id.blank?
        $redis.del(deferred_key)
        raise "Sidekiq did not requeue the blast for the daily limit"
      end
      Rails.logger.info("[#{self.class.name}] blast_id=#{@blast.id} deferred until #{run_at.utc.iso8601} by the daily large-blast quota")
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
