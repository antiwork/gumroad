# frozen_string_literal: true

class PostEmailBlast < ApplicationRecord
  # requested_at:
  #   Time when a user clicked on "Publish now".
  #   For a scheduled post, it is when the post was scheduled for.
  # started_at:
  #   Time when we start the process of finding recipients to send the emails to.
  # first_email_delivered_at:
  #   Time when the first email was delivered.
  # last_email_delivered_at:
  #   Time the latest email was delivered. Not final until the blast is complete.
  # delivery_count:
  #   Number of emails that were delivered. Not final until the blast is complete.
  # expired_at:
  #   Time we gave up on a blast that never sent anything (slot never freed, send job lost, or a
  #   behavior-filtered audience below the floor), or stopped one whose newsletter retired, which may
  #   already have delivered.
  # expiry_reason:
  #   Why it expired. Nil reads as quota, for rows from before reasons were recorded.

  # recipient_filter:
  #   nil               => normal blast, sent to the full computed audience.
  #   "unopened"        => resend targeting only original recipients who have not opened the post yet.
  #   "opened_no_click" => follow-up to the original recipients who opened the post and never clicked it.
  RECIPIENT_FILTER_UNOPENED = "unopened"
  RECIPIENT_FILTER_OPENED_NO_CLICK = "opened_no_click"
  RESEND_RECIPIENT_FILTERS = [RECIPIENT_FILTER_UNOPENED, RECIPIENT_FILTER_OPENED_NO_CLICK].freeze

  belongs_to :post, class_name: "Installment"
  belongs_to :seller, class_name: "User"

  before_validation -> { self.seller = post.seller }, on: :create

  validates :recipient_filter, inclusion: { in: RESEND_RECIPIENT_FILTERS }, allow_nil: true

  EXPIRY_QUOTA = "quota"
  EXPIRY_ABANDONED = "abandoned"
  EXPIRY_NEWSLETTER_RETIRED = "newsletter_retired"
  EXPIRY_TOO_FEW_RECIPIENTS = "too_few_recipients"
  EXPIRY_POST_REMOVED = "post_removed"
  EXPIRY_RELAUNCH_GATE = "relaunch_gate"

  scope :to_non_openers, -> { where(recipient_filter: RECIPIENT_FILTER_UNOPENED) }
  scope :resends, -> { where(recipient_filter: RESEND_RECIPIENT_FILTERS) }

  scope :expirable, -> { where(completed_at: nil, expired_at: nil, first_email_delivered_at: nil) }

  # `first_email_delivered_at` can be missing for a blast that did send, so `sent_post_emails`
  # rows are the second check. They name the post, not the blast: a row counts only until the
  # post's next original blast, and welcome or workflow sends also write them, so this errs
  # toward keeping a blast. Non-opener resends write none, so they are excluded.
  scope :never_sent, -> {
    expirable.where(recipient_filter: nil)
      .where(<<~SQL.squish)
        NOT EXISTS (
          SELECT 1 FROM sent_post_emails
          WHERE sent_post_emails.post_id = post_email_blasts.post_id
            AND sent_post_emails.created_at >= post_email_blasts.requested_at
            AND sent_post_emails.created_at < COALESCE(
              (SELECT MIN(later.requested_at) FROM post_email_blasts later
               WHERE later.post_id = post_email_blasts.post_id
                 AND later.recipient_filter IS NULL
                 AND later.requested_at > post_email_blasts.requested_at),
              '9999-12-31'))
      SQL
  }

  # Re-checks `expirable` at write time, so a blast that completed or delivered meanwhile stays live.
  # `never_sent: true` also re-reads the `sent_post_emails` signal just before the write. That read
  # is not atomic with the UPDATE, so it narrows the race rather than closing it.
  def self.expire(ids, reason:, never_sent: false)
    ids = Array(ids)
    ids = self.never_sent.where(id: ids).ids if never_sent
    return 0 if ids.empty?

    now = Time.current
    expirable.where(id: ids).update_all(expired_at: now, expiry_reason: reason, updated_at: now)
  end

  # Ends a blast that has nothing left to send. Unlike `expire`, it applies after delivery
  # started: the delivery columns keep what was already sent.
  def self.stop(id, reason)
    now = Time.current
    where(id:, completed_at: nil, expired_at: nil).update_all(expired_at: now, expiry_reason: reason, updated_at: now)
  end
  private_class_method :stop

  def self.stop_for_retired_newsletter(id) = stop(id, EXPIRY_NEWSLETTER_RETIRED)

  # The Relaunch gate read unhealthy numbers on the first wave and stopped the rest (gp#5672).
  # A wave always precedes this stop, so the day's large-send slot is normally spent; it is given
  # back only when nothing was handed over, which is what a wave that was entirely withheld leaves.
  def self.stop_for_relaunch_gate(id)
    blast = find_by(id:)
    return 0 if blast.nil?

    stopped = stop(id, EXPIRY_RELAUNCH_GATE)
    return stopped unless stopped.positive?

    blast.reload
    if blast.first_email_delivered_at.nil? && blast.delivery_count.to_i.zero? && !handoff_may_be_in_flight?(id)
      SellerLargeBlastQuota.release(seller_id: blast.seller_id, blast_id: id, kind: "post_blast")
    end
    stopped
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: id)
    stopped
  end

  # Its post was deleted, unpublished, or had its emails turned off before the send finished, from
  # whichever copy of the job noticed first. A blast that never delivered gives back the day's
  # large-send slot it claimed; one that did, or may have, keeps it, because the slot was spent on real sends.
  def self.stop_for_removed_post(id)
    blast = find_by(id:)
    return 0 if blast.nil?

    # Stage creation locks the blast. Once a gate exists, its lock admits provider handoffs.
    gate = blast.with_lock do
      existing = RelaunchBlastGate.find_by(post_email_blast_id: id)
      return stop_removed_blast(blast) unless existing
      existing
    end
    gate.with_lock do
      stopped = stop_removed_blast(blast)
      gate.update!(state: :stopped, check_at: nil) if stopped.positive?
      stopped
    end
  end

  def self.stop_removed_blast(blast)
    id = blast.id
    stopped = stop(id, EXPIRY_POST_REMOVED)
    return stopped unless stopped.positive?

    # Re-read after the stop: a delivery that landed in between means the slot was spent. The pending
    # count is written before the first provider handoff, so its presence covers one still in flight.
    blast.reload
    if blast.first_email_delivered_at.nil? && !handoff_may_be_in_flight?(id)
      SellerLargeBlastQuota.release(seller_id: blast.seller_id, blast_id: id, kind: "post_blast")
    end
    # No later run revisits a stopped row, so nothing after the stop may raise: a raise would skip the
    # caller's cleanup for good and, in the stalled-blast scan, that tick's alert for every other row.
    begin
      $redis.del(RedisKey.blast_quota_deferred_until(id))
    rescue Redis::BaseError, RedisClient::Error => e
      ErrorNotifier.notify(e, blast_id: id)
    end
    stopped
  end

  private_class_method :stop_removed_blast

  # An unreadable count counts as in flight, keeping the slot until the day ends, which is what a
  # failed `SellerLargeBlastQuota.release` leaves too. Releasing after a handoff would allow a second large send.
  def self.handoff_may_be_in_flight?(id)
    $redis.exists?(RedisKey.blast_pending_recipients(id))
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: id)
    true
  end
  private_class_method :handoff_may_be_in_flight?

  def to_non_openers?
    recipient_filter == RECIPIENT_FILTER_UNOPENED
  end

  def to_opened_non_clickers?
    recipient_filter == RECIPIENT_FILTER_OPENED_NO_CLICK
  end

  # Both resend kinds follow the sending rules of a resend rather than of a fresh send: dedupe
  # through this blast's own sent set instead of the post-wide SentPostEmail rows, and no behavior
  # floor or withheld counts, because the recipients are the original send's own, not a new query.
  def resend?
    recipient_filter.in?(RESEND_RECIPIENT_FILTERS)
  end

  # Seller-facing state of this send. A zero pending count reads as "sent": every recipient
  # reached the ESP and only the completion stamp is missing (SendPostBlastEmailsJob.fully_delivered?).
  def delivery_status
    return "sent" if completed_at.present?
    # Ahead of the pending count: a chunk mid-call when the newsletter retired can still settle into it.
    return "stopped" if expired_at.present? && expiry_reason == EXPIRY_NEWSLETTER_RETIRED
    return "paused" if expired_at.present? && expiry_reason == EXPIRY_RELAUNCH_GATE
    if !expired_at? && post&.relaunch?
      case RelaunchBlastGate.where(post_email_blast_id: id).pick(:state)
      when "sending" then return "sending"
      when "awaiting" then return "awaiting_release"
      when "held" then return "on_hold"
      end
    end
    return "sent" if remaining_recipient_count&.<=(0)
    return "too_few_recipients" if expired_at.present? && expiry_reason == EXPIRY_TOO_FEW_RECIPIENTS
    return (expiry_reason == EXPIRY_ABANDONED ? "abandoned" : "expired") if expired_at.present?
    return "waiting" if quota_deferred_until&.future?
    return "sending" if [requested_at, last_email_delivered_at].compact.max > AlertOnStalledPostEmailBlastsJob::EMAIL_ACTIVITY_THRESHOLD.ago

    "incomplete"
  end

  def ended_unsent? = delivery_status.in?(%w[expired abandoned])

  # Recipients the sender still owes, from its pending count; nil once that key is gone.
  def remaining_recipient_count
    return @remaining_recipient_count if defined?(@remaining_recipient_count)

    pending = $redis.get(RedisKey.blast_pending_recipients(id))
    @remaining_recipient_count = pending.present? ? pending.to_i : nil
  end

  def quota_deferred_until
    return @quota_deferred_until if defined?(@quota_deferred_until)

    deferred_until = $redis.get(RedisKey.blast_quota_deferred_until(id))
    @quota_deferred_until = deferred_until.present? ? Time.zone.parse(deferred_until) : nil
  end

  scope :aggregated, -> {
    select(
      "DATE(requested_at) AS date",
      "COUNT(*) AS total",
      "SUM(delivery_count) AS total_delivery_count",
      "AVG(TIMESTAMPDIFF(SECOND, requested_at, started_at)) AS average_start_latency",
      "AVG(TIMESTAMPDIFF(SECOND, requested_at, first_email_delivered_at)) AS average_first_email_delivery_latency",
      "AVG(TIMESTAMPDIFF(SECOND, requested_at, last_email_delivered_at)) AS average_last_email_delivery_latency",
      "AVG(delivery_count / TIMESTAMPDIFF(SECOND, first_email_delivered_at, last_email_delivered_at) * 60) AS average_deliveries_per_minute"
    ).group("DATE(requested_at)").order("date DESC")
  }

  # How many seconds it took to start the blast.
  def start_latency
    return if requested_at.nil? || started_at.nil?
    started_at - requested_at
  end

  # How many seconds between the moment the blast was requested and the first email was delivered.
  def first_email_delivery_latency
    return if requested_at.nil? || first_email_delivered_at.nil?
    first_email_delivered_at - requested_at
  end

  # How many seconds between the moment the blast was requested and the last email was delivered.
  # When the blast is complete, this is the overall latency.
  def last_email_delivery_latency
    return if requested_at.nil? || last_email_delivered_at.nil?
    last_email_delivered_at - requested_at
  end

  # How many emails were delivered per minute, on average, between the first and last email.
  def deliveries_per_minute
    return if first_email_delivered_at.nil? || last_email_delivered_at.nil?
    delivery_count / (last_email_delivered_at - first_email_delivered_at) * 60.0
  end

  # The delivery counters are buffered in Redis and folded into one UPDATE per blast per flush
  # (FlushBlastDeliveryDeltasJob, every minute), the shape Installment#increment_total_delivered
  # already uses. A provider call carries at most 100 (Resend) or 1,000 (SendGrid) recipients, so
  # a 488k-recipient blast wrote this one row about 4,900 times, each a row lock and a binlog
  # fsync; on 2026-12-09 that held the primary at 14,867 of its 16,000 provisioned ReadIOPS for
  # the length of the send (gumroad-private#5607).
  #
  # A blast's FIRST delivery still writes through at once. `first_email_delivered_at` gates the
  # daily blast quota, the behavior-filter floor, the stalled-blast resume decision and the staff
  # quota override, so a minute of lag there changes a decision rather than only a number. Every
  # delivery after it is buffered, and the sender flushes once more when the blast ends.
  def self.acknowledge_email_delivery(blast_id, by: 1)
    by = by.to_i
    return if by <= 0

    now = Time.current
    started_key = RedisKey.blast_delivery_started(blast_id)
    begin
      first_delivery = $redis.set(started_key, "1", nx: true, ex: DELIVERY_DELTA_TTL)
      buffer_delivery_delta(blast_id, by:, at: now) unless first_delivery
      return unless first_delivery
    rescue Redis::BaseError, RedisClient::Error => e
      ErrorNotifier.notify(e, blast_id:)
    end

    begin
      write_delivery_delta!(blast_id, count: by, first_at: now, last_at: now)
    rescue StandardError
      # The write-through did not land, so let the next attempt make it rather than leave this
      # delivery buffered behind an "already started" flag the row does not agree with.
      $redis.del(started_key)
      raise
    end
  end

  # Microseconds since the epoch, zero-padded to a fixed width, so a plain Redis string compare is
  # a time compare. A UTC ISO8601 string is not: this app writes the offset form, and MySQL does
  # not read the trailing `Z` a `.utc.iso8601` would add.
  DELIVERY_STAMP_WIDTH = 20

  def self.delivery_stamp(time) = format("%0#{DELIVERY_STAMP_WIDTH}d", (time.to_r * 1_000_000).to_i)
  def self.time_from_delivery_stamp(stamp) = Time.zone.at(stamp.to_i / 1_000_000.0)

  # Merges one delivery into the blast's buffer in one script: `f` the earliest delivery since the
  # last flush, `l` the latest, `c` the count. One script rather than MULTI, so the count and the
  # set membership that makes it discoverable cannot come apart and strand deliveries no flush
  # ever sees.
  BUFFER_DELIVERY_DELTA = <<~LUA
    local at = ARGV[1]
    local first = redis.call('HGET', KEYS[1], 'f')
    if first == false or at < first then redis.call('HSET', KEYS[1], 'f', at) end
    local last = redis.call('HGET', KEYS[1], 'l')
    if last == false or last < at then redis.call('HSET', KEYS[1], 'l', at) end
    redis.call('HINCRBY', KEYS[1], 'c', ARGV[2])
    redis.call('SADD', KEYS[2], ARGV[3])
    redis.call('EXPIRE', KEYS[1], ARGV[4])
    return 1
  LUA

  # Claims the whole hash at once. A delivery that lands during the UPDATE starts a new hash and
  # keeps the id in the set, so the next flush finds it; the drain check below then leaves that id.
  CLAIM_DELIVERY_DELTA = <<~LUA
    local values = redis.call('HGETALL', KEYS[1])
    if #values == 0 then return {} end
    redis.call('DEL', KEYS[1])
    return values
  LUA

  REMOVE_DELIVERY_DELTA_IF_DRAINED = <<~LUA
    if redis.call('HLEN', KEYS[1]) == 0 then
      redis.call('SREM', KEYS[2], ARGV[1])
      return 1
    end
    return 0
  LUA

  # Puts a claimed delta back after a failed UPDATE, so the next flush is not short.
  RESTORE_DELIVERY_DELTA = <<~LUA
    local first, last = ARGV[1], ARGV[2]
    if first ~= '' then
      local held = redis.call('HGET', KEYS[1], 'f')
      if held == false or first < held then redis.call('HSET', KEYS[1], 'f', first) end
    end
    if last ~= '' then
      local held = redis.call('HGET', KEYS[1], 'l')
      if held == false or held < last then redis.call('HSET', KEYS[1], 'l', last) end
    end
    redis.call('HINCRBY', KEYS[1], 'c', ARGV[3])
    redis.call('SADD', KEYS[2], ARGV[4])
    redis.call('EXPIRE', KEYS[1], ARGV[5])
    return 1
  LUA

  # Two days covers the stalled-blast scan window (AlertOnStalledPostEmailBlastsJob::LOOKBACK).
  DELIVERY_DELTA_TTL = 2.days.to_i

  def self.buffer_delivery_delta(blast_id, by:, at:)
    $redis.eval(
      BUFFER_DELIVERY_DELTA,
      keys: [RedisKey.blast_delivery_delta(blast_id), RedisKey.blast_delivery_delta_ids],
      argv: [delivery_stamp(at), by, blast_id, DELIVERY_DELTA_TTL]
    )
  end

  # Folds every buffered blast into one UPDATE each. Redis trouble leaves the buffer for the next
  # run, so a cron flush never raises.
  def self.flush_delivery_deltas!
    ids = $redis.smembers(RedisKey.blast_delivery_delta_ids)
    return if ids.blank?

    ids.each { |blast_id| flush_delivery_delta!(blast_id) }
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e)
    nil
  end

  # The sender calls this as its blast ends, so the counters settle at the same moment the row is
  # marked complete rather than up to a minute later.
  def self.flush_delivery_delta!(blast_id)
    key = RedisKey.blast_delivery_delta(blast_id)
    values = $redis.eval(CLAIM_DELIVERY_DELTA, keys: [key]).to_a
    return if values.empty?

    fields = values.each_slice(2).to_h
    begin
      write_delivery_delta!(
        blast_id,
        count: fields["c"].to_i,
        first_at: fields["f"] && time_from_delivery_stamp(fields["f"]),
        last_at: fields["l"] && time_from_delivery_stamp(fields["l"])
      )
    rescue StandardError
      restore_delivery_delta!(blast_id, fields)
      raise
    end

    $redis.eval(REMOVE_DELIVERY_DELTA_IF_DRAINED,
                keys: [key, RedisKey.blast_delivery_delta_ids], argv: [blast_id])
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id:)
    nil
  end

  def self.write_delivery_delta!(blast_id, count:, first_at:, last_at:)
    updates = {}
    updates[:delivery_count] = Arel.sql("delivery_count + ?", count.to_i) if count.to_i.positive?
    updates[:first_email_delivered_at] = Arel.sql("COALESCE(first_email_delivered_at, ?)", first_at) if first_at
    # GREATEST, not a plain overwrite: a delivery recorded after the last flush's claim began can
    # be older than the one that flush wrote, and a blast's last delivery must not move backwards.
    if last_at
      updates[:last_email_delivered_at] = Arel.sql("GREATEST(COALESCE(last_email_delivered_at, ?), ?)", last_at, last_at)
    end
    return if updates.empty?

    where(id: blast_id).update_all(updates)
  end
  private_class_method :write_delivery_delta!

  def self.restore_delivery_delta!(blast_id, fields)
    $redis.eval(
      RESTORE_DELIVERY_DELTA,
      keys: [RedisKey.blast_delivery_delta(blast_id), RedisKey.blast_delivery_delta_ids],
      argv: [fields["f"].to_s, fields["l"].to_s, fields["c"].to_i, blast_id, DELIVERY_DELTA_TTL]
    )
  rescue Redis::BaseError, RedisClient::Error => e
    # The claimed count is already short a row; do not lose its replacement too.
    ErrorNotifier.notify(e, blast_id:)
    nil
  end
  private_class_method :restore_delivery_delta!

  def self.format_datetime(time_with_zone)
    return if time_with_zone.nil?
    time_with_zone.to_fs(:db).delete_suffix(" UTC")
  end
end
