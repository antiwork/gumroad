# frozen_string_literal: true

class SendPostBlastEmailsJob
  include Sidekiq::Job
  include ActionView::Helpers::SanitizeHelper
  include PostBlastSending
  include PostBlastPreparation
  include PostBlastQuotaAdmission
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
        enqueue_partition(partition_key, chunks)
        return
      end
    end

    return unless load_recipients
    return mark_blast_as_completed if @members.empty?
    return if expire_stale_quota_deferral

    unless admitted?(@members.size)
      requeue_for_daily_blast_limit(run_at: @recheck_at)
      return
    end

    split_blast? ? enqueue_slice_jobs : send_inline
  end

  private
    # Blasts above this many recipients are split into slice jobs. Small blasts send
    # inline (one short-lived job); large ones must not run for hours as a single unit.
    CHILD_SPLIT_THRESHOLD = 2_000

    # Recipients handed to each slice job. Tunable via Redis so an operator can resize
    # future split attempts without a deploy.
    CHILD_SLICE_SIZE = 2_000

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
end
