# frozen_string_literal: true

# Detects email blasts that were requested and never finished sending (gumroad-private#1750) and,
# behind :auto_resume_stalled_post_blasts, resumes the safe ones itself (gumroad-private#2106).
#
# A stranded blast keeps `completed_at` nil forever — retries exhaust into the dead set, or the
# enqueue never reached Redis — while the seller's dashboard shows a plausible non-zero delivered
# count, so the only detection channel was a seller who knew their own audience size writing in.
# 11 blasts / ~1.6M undelivered emails accrued that way over ten days before anyone noticed.
# A hard-killed job is not reliable to resurrect: super_fetch's cleanup_the_dead can retire a
# process while its private queue still holds jobs, stranding them in no Sidekiq set
# (gumroad-private#2352).
#
# Auto-resume is deliberately conservative: only DEAD/UNACCOUNTED blasts still inside
# AUTO_RESUME_WINDOW (unless recipients are still owed), not more than once per STALL_THRESHOLD,
# and never a non-opener resend while UNACCOUNTED — its dedupe set is written only after
# delivery, so a duplicate racing a live sender the snapshots missed would double-deliver.
# A blast that emailed inside EMAIL_ACTIVITY_THRESHOLD is treated as running even when
# Sidekiq::Workers does not list it — a still-sending blast at observed throughput stamps
# last_email every few seconds, so a short quiet window covers a missed Workers scan
# without burning the resume marker. Four hours of that window left a mid-send kill
# looking "running" until the next cron past the stall threshold.
#
# The six-hourly scan only looks at blasts requested more than STALL_THRESHOLD ago, so a blast
# killed mid-send waited four to ten hours for it. The quick scan (`perform("quick")`, every
# 15 minutes) closes that gap for the one shape that is cheap to prove: a blast that started
# delivering, has been silent for EMAIL_ACTIVITY_THRESHOLD, and has no visible sender. It shares
# the guards and the once-per-blast marker below, never emails, and leaves every held row and
# every blast that never delivered (a lost enqueue, a quota deferral) to the full scan.
#
# The exception is a blast whose sender handed every recipient over and then died before
# stamping `completed_at` (gumroad-private#2250). Resuming that one cannot double-send, so it
# skips the guards above — see `resolve_action`.
class AlertOnStalledPostEmailBlastsJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  # Candidate window: blasts requested more recently than this are still allowed to be in
  # their first send or a quota deferral, so the scan does not page them.
  STALL_THRESHOLD = 4.hours

  # Silence longer than this, with no visible sender, is a dead blast — not a slow one.
  # Above SendPostBlastEmailsSliceJob::CHUNK_LOAD_TIMEOUT (20 min): a live slice can be
  # quiet that long while loading members, but only while its worker is busy, which
  # already counts as :running.
  EMAIL_ACTIVITY_THRESHOLD = 30.minutes

  # Blasts older than this were already stalled before this alert existed; re-reporting the same
  # historical rows every run buries the new ones the alert exists to catch.
  LOOKBACK = 14.days

  # Report at most this many. The alert exists to be read.
  MAX_REPORTED = 25

  # The bound on the work: incomplete rows past this stay unscanned and the report says so rather
  # than presenting its count as the total.
  MAX_CANDIDATES_SCANNED = 500

  # A blast this recent is still worth delivering; past it, late delivery may be worse than none
  # (time-boxed sales), so the resume decision goes back to a human.
  AUTO_RESUME_WINDOW = 24.hours

  # Time between scans (the cron fires at 05:40, 11:40, 17:40 and 23:40 UTC). Eligibility shown
  # to sellers is evaluated one scan ahead, so a blast that leaves a window before the next scan
  # is never promised a retry.
  SCAN_INTERVAL = 6.hours

  # Rows the run acted on (or would have) are the audit trail. `message_for` reports them after
  # the HELD rows, so they keep their slots only while the held rows leave room.
  AUDITED_ACTIONS = [:resumed, :resumed_to_complete, :would_resume, :would_complete, :skipped_reappeared, :ended_unsendable_post].freeze

  # Both the parent distributor and its slice jobs carry the blast id as args[0], so a
  # mid-send split blast must be recognized as a live sender by the scans below or it would
  # read as UNACCOUNTED and be auto-resumed into duplicate enqueues (gumroad-private#2353).
  BLAST_SENDER_CLASSES = %w[SendPostBlastEmailsJob SendPostBlastEmailsSliceJob].freeze

  def post_blast_sender?(klass)
    klass.in?(BLAST_SENDER_CLASSES)
  end

  # Whether the next scan can still resume this blast on its own. The seller-facing page uses
  # it to decide whether to promise a retry, so it must never be more generous than
  # `resolve_action`. Windows are checked as of the next scan; the lookback keeps a second
  # scan in reserve because a resume marker holds a blast for one stall window.
  def self.auto_resume_eligible?(blast)
    return false unless Feature.active?(:auto_resume_stalled_post_blasts)
    return false if blast.completed_at.present? || blast.expired_at.present? || blast.requested_at.nil? || blast.resend?
    return false unless blast.requested_at > (LOOKBACK - 2 * SCAN_INTERVAL).ago

    blast.requested_at > (AUTO_RESUME_WINDOW - SCAN_INTERVAL).ago || recipients_still_owed?(blast)
  end

  # Whether a sender for this blast is busy, queued or retrying right now. Three Sidekiq scans.
  def self.sender_visible?(blast)
    new.send(:sender_visible_now?, blast)
  end

  def self.recipients_still_owed?(blast)
    pending = $redis.get(RedisKey.blast_pending_recipients(blast.id))
    pending.present? && pending.to_i.positive?
  end

  QUICK_MODE = "quick"

  # Acted-on outcomes of the quick scan. Anything else (held, running, deferred) is the full
  # scan's to report, so the quick scan adds no mail and no new reason to page.
  QUICK_RESUME_ACTIONS = [:resumed, :resumed_to_complete, :ended_unsendable_post].freeze

  def perform(mode = nil)
    return perform_quick if mode == QUICK_MODE

    begin
      expire_abandoned_blasts
    rescue => e
      # Housekeeping must not take the alert down with it.
      ErrorNotifier.notify(e)
    end
    scan = scan_for_stalled_blasts
    return if scan[:stalled].empty? && !scan[:truncated]

    live = Feature.active?(:auto_resume_stalled_post_blasts)
    scan[:stalled].each { |entry| entry[:action] = resolve_action(entry, live:) }

    return unless notify?(scan, live:)

    InternalNotificationWorker.perform_async("payments", "Stalled post email blasts", message_for(scan, live:))
  end

  private
    def perform_quick
      started_at = Time.current
      slices = []
      queued = queued_blast_ids(slices:)
      busy = busy_blast_ids(slices:)
      QueuedPostBlastSlices.replace(slices, since: started_at)
      return unless Feature.active?(:auto_resume_stalled_post_blasts)

      silent_since = EMAIL_ACTIVITY_THRESHOLD.ago
      candidates = PostEmailBlast
        .includes(:post)
        .where(completed_at: nil, expired_at: nil)
        .where(requested_at: AUTO_RESUME_WINDOW.ago..silent_since)
        .where(last_email_delivered_at: ...silent_since)
        .order(requested_at: :desc)
        .limit(MAX_CANDIDATES_SCANNED)
        .to_a
      return if candidates.empty?

      dispositions_for(candidates, queued:, busy:).each do |entry|
        next unless entry[:disposition].in?([:dead, :unaccounted])

        action = resolve_action(entry, live: true)
        next unless action.in?(QUICK_RESUME_ACTIONS)

        Rails.logger.info("AlertOnStalledPostEmailBlastsJob quick scan: #{action} blast #{entry[:blast].id}")
      end
    end

    # The scan below stops at LOOKBACK, so a blast that lost its job and aged past it would stay
    # unfinished forever. Older blasts were ended once by Onetime::ExpireAbandonedPostEmailBlasts.
    def expire_abandoned_blasts
      PostEmailBlast.expire(
        PostEmailBlast.never_sent
          .where(requested_at: (2 * LOOKBACK).ago...LOOKBACK.ago)
          .order(requested_at: :desc)
          .limit(MAX_CANDIDATES_SCANNED)
          .ids,
        reason: PostEmailBlast::EXPIRY_ABANDONED,
        never_sent: true
      )
    end

    # Windowed on `requested_at`, which is indexed (through post_id it is not — the standalone
    # window read still walks the index-less columns, but requested_at is set at creation and NOT
    # NULL for every real blast) and, unlike `started_at`, is present even when the send job never
    # ran at all — a blast whose enqueue was lost is precisely the row this alert must not skip.
    def scan_for_stalled_blasts
      candidates = PostEmailBlast
        .includes(:post)
        .where(completed_at: nil, expired_at: nil)
        .where(requested_at: LOOKBACK.ago..STALL_THRESHOLD.ago)
        .order(requested_at: :desc)
        .limit(MAX_CANDIDATES_SCANNED + 1)
        .to_a
      truncated = candidates.size > MAX_CANDIDATES_SCANNED
      candidates = candidates.first(MAX_CANDIDATES_SCANNED)
      return { stalled: [], truncated: } if candidates.empty?

      { stalled: dispositions_for(candidates), truncated: }
    end

    def dispositions_for(candidates, queued: nil, busy: nil)
      @dead_entries = dead_blast_entries
      busy ||= busy_blast_ids
      retrying = retrying_blast_ids
      queued ||= queued_blast_ids

      candidates.map do |blast|
        disposition =
          if last_email_recent?(blast) || busy.include?(blast.id) || workflow_running?(blast) then :running
          elsif queued.include?(blast.id) then :queued
          elsif retrying.include?(blast.id) then :retrying
          elsif quota_deferred_until(blast)&.future? then :deferred
          elsif @dead_entries.key?(blast.id) then :dead
          else :unaccounted
          end

        { blast:, disposition: }
      end
    end

    # Held rows still need a human, and while the flag is live are the ONLY reason this job
    # emails (`notify?`) — so `message_for` leads with them and never truncates them away.
    # Prefix-matched, like `resolve_action` and `line_for`, rather than a list kept in sync.
    def held_action?(action)
      action.to_s.start_with?("held_")
    end

    # Live auto-resume already handles DEAD/UNACCOUNTED rows. Email only when a
    # human (now: Gumclaw, via finance@ + ALWAYS_CC) still has to look — HELD
    # rows or a truncated scan. Silent ticks are the path to deleting this mail.
    def notify?(scan, live:)
      return true if scan[:truncated]
      return true unless live

      scan[:stalled].any? { |entry| held_action?(entry[:action]) }
    end

    def resolve_action(entry, live:)
      blast = entry[:blast]
      return nil unless entry[:disposition].in?([:dead, :unaccounted])

      # The sender handed every recipient it picked to an ESP and then died before stamping
      # `completed_at` (gumroad-private#2250). A resume cannot double-send here: the resumed
      # job filters all of them out — `sent_post_emails` for a regular blast, the per-blast
      # sent set for a non-opener resend — finds nothing left, and stamps the blast itself.
      # That is why this skips the guards below, all of which exist to bound double-sending:
      # the 24h window, the once-per-blast marker, and the non-opener hold. It still respects
      # the flag, which is the kill switch for this job enqueueing anything at all.
      if SendPostBlastEmailsJob.fully_delivered?(blast)
        return :would_complete unless live
        return :skipped_reappeared if sender_visible_now?(blast)

        return resume_action(resume(entry, marker: RedisKey.stalled_blast_completion_resumed(blast.id)), resumed: :resumed_to_complete)
      end

      # Nothing can be delivered from a post that was deleted, unpublished or had its emails turned
      # off, so a resume would only spend the blast's one auto-resume marker to end it again. End it
      # here, where a lost enqueue is the only thing left that would otherwise strand the row.
      return :ended_unsendable_post if end_if_post_unsendable(blast)

      # A DEAD entry proves its attempt chain ended; UNACCOUNTED can hide a live sender, and a
      # concurrent duplicate double-delivers a non-opener resend.
      return :held_non_opener if entry[:disposition] == :unaccounted && blast.resend?
      # Recipients still owed cannot double-send (SentPostEmail unique / per-blast sent set),
      # so a late resume is the remaining delivery, not a time-boxed surprise.
      # A deferral whose time has passed means the scheduled job is late or lost. The quota
      # gate sits before any send, so resuming cannot double-send either.
      return :held_past_window if blast.requested_at < AUTO_RESUME_WINDOW.ago && !recipients_still_owed?(blast) && !quota_deferred_until(blast)&.past?
      return :held_already_resumed if $redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))
      return :would_resume unless live
      # Re-read the live sets at action time — the scan's snapshots are already stale by now.
      # Checked before the NX claim so a skip does not burn the once-per-blast marker.
      return :skipped_reappeared if sender_visible_now?(blast)

      resume_action(resume(entry), resumed: :resumed)
    end

    def resume_action(result, resumed:)
      case result
      when true then resumed
      when :temporal_refused then :held_temporal_refused
      else :held_already_resumed
      end
    end

    # Three full Sidekiq scans per call, so memoize: `resolve_action` runs once per candidate and
    # the scan is bounded at MAX_CANDIDATES_SCANNED. One read per run is still "at action time" —
    # the point is that it is later than the dispositions taken in `scan_for_stalled_blasts`.
    def last_email_recent?(blast)
      emailed_at = blast.last_email_delivered_at
      emailed_at.present? && emailed_at > EMAIL_ACTIVITY_THRESHOLD.ago
    end

    # A quota-deferred blast waits in the scheduled set, which none of the scans read.
    def quota_deferred_until(blast)
      deferred_until = $redis.get(RedisKey.blast_quota_deferred_until(blast.id))
      Time.zone.parse(deferred_until) if deferred_until.present?
    end

    def recipients_still_owed?(blast)
      self.class.recipients_still_owed?(blast)
    end

    # Ends a blast whose post was deleted, unpublished or had its emails turned off: nothing can be
    # delivered, so no scan should spend its one auto-resume on it. False when the row was already
    # terminal (another copy ended it, or it delivered after the scan read it).
    def end_if_post_unsendable(blast)
      post = blast.post
      # A post row that is gone outright counts too — it can never send again, and the alternative
      # is leaving the blast unfinished for good.
      return false if post.present? && post.alive? && post.published? && post.send_emails?

      PostEmailBlast.stop_for_removed_post(blast.id).positive?
    end

    # A job moves between the retry set, the queue and a worker in both directions, so a single
    # pass can miss one that moved between two scans. Two passes in opposite orders see a job
    # that moved once, whichever way it went.
    def sender_visible_now?(blast)
      @live_blast_ids ||= begin
        forward = retrying_blast_ids + queued_blast_ids + busy_blast_ids
        backward = busy_blast_ids + queued_blast_ids + retrying_blast_ids
        (forward + backward).to_set
      end
      @live_blast_ids.include?(blast.id) || workflow_running?(blast)
    end

    # A running workflow owns its blast whether it is sending, sleeping through a deferral or
    # waiting out an activity retry. One that failed reads as UNACCOUNTED and is resumed as a new run.
    # While Temporal doesn't answer, the blast reads as running: it stays on Temporal either way, and
    # resuming it needs the server. After one such answer the rest of the run doesn't ask again.
    def workflow_running?(blast)
      return false unless blast.sender == PostEmailBlast::TEMPORAL
      return true if @temporal_unavailable

      PostBlastSender.workflow_running?(blast.id)
    rescue *TemporalClient::ERRORS => e
      @temporal_unavailable = true
      Rails.logger.warn("[#{self.class.name}] blast_id=#{blast.id} workflow state unknown: #{e.message}")
      true
    end

    def resume(entry, marker: RedisKey.stalled_blast_auto_resumed(entry[:blast].id))
      blast = entry[:blast]
      # Atomic NX claim, written before the resume: overlapping runs cannot both claim the same
      # blast, and a crash between claim and resume holds the blast for a human instead of risking
      # a second automated resume of a blast in an unknown state.
      # TTL is the stall window, not the 14-day lookback: a resume that dies in minutes
      # must be eligible again on the next scan instead of held for the rest of LOOKBACK.
      claimed = $redis.set(marker, Time.current.iso8601, nx: true, ex: STALL_THRESHOLD.to_i)
      return false unless claimed

      # `retry` would re-push the dead entry's own jid, and super_fetch counts orphan recoveries
      # per jid: a blast its poison-pill guard already dead-set has no budget left, so that job is
      # killed again before it delivers (gumroad-private#2338). Drop the entry only after the
      # enqueue — losing it without a replacement leaves an UNACCOUNTED blast, which is never
      # auto-resumed when it is a non-opener resend.
      begin
        PostBlastSender.resume(blast)
      rescue *TemporalClient::ERRORS => e
        $redis.del(marker)
        Rails.logger.warn("[#{self.class.name}] blast_id=#{blast.id} not resumed, Temporal refused: #{e.class}: #{e.message}")
        return :temporal_refused
      end
      @dead_entries.fetch(blast.id).delete if entry[:disposition] == :dead
      true
    end

    def dead_blast_entries
      entries = {}
      BLAST_SENDER_CLASSES.each do |klass|
        Sidekiq::DeadSet.new.scan(klass) do |job|
          entries[job.args[0]] = job if job.klass == klass
        end
      end
      entries
    end

    def retrying_blast_ids
      ids = []
      BLAST_SENDER_CLASSES.each do |klass|
        Sidekiq::RetrySet.new.scan(klass) do |job|
          ids << job.args[0] if job.klass == klass
        end
      end
      ids
    end

    def queued_blast_ids(slices: nil)
      # Check both queues for slices until jobs from older releases drain.
      BLAST_SENDER_CLASSES.map { |klass| klass.constantize.get_sidekiq_options["queue"].to_s }.uniq.flat_map do |queue|
        Sidekiq::Queue.new(queue).filter_map do |job|
          next unless post_blast_sender?(job.klass)

          slices << [job.args[0], job.args[1], job.jid] if slices && job.klass == SendPostBlastEmailsSliceJob.name
          job.args[0]
        end
      end
    end

    def busy_blast_ids(slices: nil)
      ids = []
      Sidekiq::Workers.new.each do |_process_id, _thread_id, work|
        # Sidekiq 7 hands the payload back as a JSON string here, not a parsed hash.
        payload = work["payload"]
        payload = JSON.parse(payload) if payload.is_a?(String)
        next unless payload && post_blast_sender?(payload["class"])

        ids << payload["args"][0]
        if slices && payload["class"] == SendPostBlastEmailsSliceJob.name
          slices << [payload["args"][0], payload["args"][1], payload["jid"]]
        end
      rescue JSON::ParserError
        next
      end
      ids
    end

    def message_for(scan, live:)
      stalled = scan[:stalled]
      # Held rows first: while the flag is live they are the whole reason this mail exists, so
      # an afternoon of auto-resumed rows must never crowd them out of the report. The acted
      # rows and then the informational ones fill what is left of MAX_REPORTED, so only the
      # tail line's count is ever omitted.
      held, rest = stalled.partition { |entry| held_action?(entry[:action]) }
      acted, informational = rest.partition { |entry| entry[:action].in?(AUDITED_ACTIONS) }
      reported = held + (acted + informational).first([MAX_REPORTED - held.size, 0].max)
      lines = reported.map { |entry| line_for(entry) }
      omitted = stalled.size - lines.size

      [
        headline(stalled.size, scan[:truncated]),
        (scan[:truncated] ? "The scan stopped at #{MAX_CANDIDATES_SCANNED} incomplete blasts, so others are not counted here." : nil),
        (live ? nil : "Auto-resume is DRY RUN (:auto_resume_stalled_post_blasts is off) — WOULD RESUME rows were not touched."),
        "",
        *lines,
        (omitted.positive? ? "…and #{omitted} more." : nil),
        "",
        "RUNNING/QUEUED may just be a very large blast mid-pass. DEFERRED is waiting for the seller's " \
          "next daily large-blast slot. DEAD/UNACCOUNTED blasts requested " \
          "within #{AUTO_RESUME_WINDOW.inspect} are resumed automatically, once per blast " \
          "(gumroad-private#2106) — except UNACCOUNTED non-opener resends, which a concurrent " \
          "duplicate sender would double-deliver. A blast whose post was deleted, unpublished or had " \
          "its emails turned off is ENDED rather than resumed — a resume could only end it again. " \
          "UNACCOUNTED usually means a lost enqueue or a job stranded in a retired process's " \
          "private queue that " \
          "no resurrection pass has reached — super_fetch does not reliably resurrect hard-killed " \
          "jobs (gumroad-private#2352). HELD " \
          "rows need a human: confirm with the seller (time-boxed blasts may be worse late than " \
          "never), then `PostBlastSender.resume(PostEmailBlast.find(blast_id))` — for a DEAD row too. " \
          "Never `job.retry` a dead blast: it reuses the jid super_fetch has already spent its " \
          "orphan budget on, so it is killed again before it delivers (gumroad-private#2338). " \
          "A blast whose sender finished delivering but died before the " \
          "completion stamp is resumed regardless of those limits — the resumed job has nothing " \
          "left to send and just stamps it (gumroad-private#2250). See gumroad-private#1750 for " \
          "a worked run.",
      ].compact.join("\n")
    end

    def line_for(entry)
      blast = entry[:blast]
      hours = ((Time.current - blast.requested_at) / 1.hour).round(1)
      started = blast.started_at ? "" : " [never started]"
      action =
        case entry[:action]
        when :resumed then " → RESUMED"
        when :resumed_to_complete then " → RESUMED (already fully delivered; the send job stamps it)"
        when :would_resume then " → WOULD RESUME (dry run)"
        when :would_complete then " → WOULD RESUME TO COMPLETE (dry run: already fully delivered)"
        when :held_past_window then " → HELD (past #{AUTO_RESUME_WINDOW.inspect} resume window)"
        when :held_already_resumed then " → HELD (already auto-resumed once)"
        when :held_temporal_refused then " → HELD (Temporal sends it and didn't take the resume; check its workflow)"
        when :held_non_opener then " → HELD (non-opener resend: a duplicate sender double-delivers)"
        when :skipped_reappeared then " → SKIPPED (sender reappeared at resume time)"
        when :ended_unsendable_post then " → ENDED (its post can no longer send)"
        else ""
        end
      "• blast #{blast.id} (post #{blast.post_id}, seller #{blast.seller_id}) — " \
        "requested #{hours}h ago#{started}, #{blast.delivery_count} delivered, #{entry[:disposition].to_s.upcase}#{action}"
    end

    def headline(count, truncated)
      return "No incomplete blast qualified on the scanned page, but the scan was truncated, so this is not evidence that none did." if count.zero?

      "#{truncated ? "At least " : ""}#{count} email blast#{"s" if count != 1} " \
        "requested more than #{STALL_THRESHOLD.inspect} ago #{count == 1 ? "has" : "have"} not completed."
    end
end
