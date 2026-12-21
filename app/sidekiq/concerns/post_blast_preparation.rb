# frozen_string_literal: true

# Ends a blast whose post can no longer send, and loads its recipients into @members.
# The includer also includes PostBlastSending, and sets @blast, @post and @resume_without_snapshot.
module PostBlastPreparation
  extend ActiveSupport::Concern
  include DatabaseRoleRouting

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

    # Per statement, for up to three wider-audience counts that run before the first email. Kept well
    # under the recipient load's cap: a timeout withholds, which is the safe side. Tunable in Redis
    # because a large audience can need longer.
    BEHAVIOR_DECISION_TIMEOUT = 5.minutes

    # Returns false once the send has ended because the audience fell below the behavior floor.
    def load_recipients
      @filters = @post.audience_members_filter_params
      # The caller's `started_at` write lands microseconds before this, so the proxy's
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

      return false if below_behavior_floor? && expire_below_behavior_floor

      # A parent retry reloads the same stale rows a prior attempt already charged
      # and recorded as skipped. Drop them before publishing pending, or the new
      # count includes people no later slice will decrement.
      @members = drop_members_already_skipped_from_audience(@members)
      true
    end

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
    # replace: false keeps a list another attempt already put in place.
    def write_audience_snapshot(snapshot_key, members, replace: true)
      return if members.empty?

      write_then_rename(snapshot_key, members.map(&:id), :rpush, replace:)
    end

    # Each write has its own temporary key, so attempts writing at once can't mix their slices, and
    # every slice sets its TTL, so a writer killed midway leaves nothing behind for long.
    def write_then_rename(key, values, command, replace: true)
      tmp_key = "#{key}:tmp:#{SecureRandom.uuid}"
      values.each_slice(REDIS_WRITE_SLICE_SIZE) do |slice|
        $redis.pipelined do |pipeline|
          pipeline.public_send(command, tmp_key, slice)
          pipeline.expire(tmp_key, AUDIENCE_SNAPSHOT_TTL.to_i)
        end
      end
      if replace
        $redis.rename(tmp_key, key)
      elsif !$redis.renamenx(tmp_key, key)
        $redis.del(tmp_key)
      end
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

      write_then_rename(checkpoint_key, emails, :sadd)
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
end
