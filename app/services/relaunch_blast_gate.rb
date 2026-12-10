# frozen_string_literal: true

# A Relaunch send leaves the sending domain that carries receipts, so a bad audience must show up
# on a small part of the list rather than on all of it (gp#5672, the Relaunch v1 plan's
# deliverability guardrail).
#
# The blast therefore goes out in two waves. The first is the share below; the rest waits until
# `RelaunchBlastGateJob` reads the first wave's bounce and complaint rates. Healthy numbers release
# the remainder, bad ones stop the send where it stands, and numbers in between hold it for a
# person. The state lives in one Redis value per blast, written before the first wave is handed to
# the provider, so a kill anywhere leaves a state the next run reads instead of a guess.
class RelaunchBlastGate
  # Share of the audience the first wave reaches. The plan puts it at 10-15%.
  FIRST_WAVE_FRACTION = 0.15

  # Below this many recipients the two waves are one send: a rate over a few dozen addresses is
  # noise, so staging would cost a person's decision and buy no signal. The send still leaves from
  # the relaunch domain.
  MIN_STAGED_AUDIENCE = 200

  # How long the first wave's delivery and bounce callbacks get before the rates are read. A hard
  # bounce reaches us within hours; the delay keeps the gate from reading a wave still in flight.
  GATE_DELAY = 6.hours

  # The wave is a send of its own and a large one is split into slices, so the gate's first read can
  # land while the wave is still going out. It looks again after this long instead of guessing.
  RECHECK_DELAY = 1.hour

  # After this many looks at a wave that never finishes handing off, our own send is what is wrong,
  # not the audience, so the gate asks a person rather than deciding.
  MAX_WAVE_RECHECKS = 6

  # A gate no person has answered asks again no sooner than this.
  REHOLD_DELAY = 24.hours

  # Below these the remainder goes out, above them the send stops. Between the two, a person decides.
  RELEASE_MAX_BOUNCE_RATE = 0.02
  RELEASE_MAX_COMPLAINT_RATE = 0.001
  PAUSE_MAX_BOUNCE_RATE = 0.03
  PAUSE_MAX_COMPLAINT_RATE = 0.001

  # Long enough for a released or paused blast to finish; nothing reads the value afterwards.
  STATE_TTL = AlertOnStalledPostEmailBlastsJob::LOOKBACK

  # `awaiting_gate` = first wave sent, remainder held for the gate to read. `held` = the gate read
  # numbers that neither release nor stop the send, so a person answers. `released` = the remainder
  # may go; the sender reads this to tell a released resume from a first-wave run.
  STATE_AWAITING_GATE = "awaiting_gate"
  STATE_HELD = "held"
  STATE_RELEASED = "released"

  Report = Struct.new(:delivered, :sent, :bounced, :complained, keyword_init: true) do
    # Only purchases get an EmailInfo row, so a follower or affiliate recipient counts in the
    # delivery count and not in the row count. Each rate uses the denominator it can measure.
    def bounce_rate
      return 0.0 if sent.to_i.zero?

      bounced.to_f / sent
    end

    def complaint_rate
      return 0.0 if delivered.to_i.zero?

      complained.to_f / delivered
    end

    def to_s
      format("delivered=%d sent_rows=%d bounced=%d complained=%d bounce_rate=%.4f complaint_rate=%.4f",
             delivered.to_i, sent.to_i, bounced.to_i, complained.to_i, bounce_rate, complaint_rate)
    end
  end

  # The stored state, or nil when this blast has none (a first run) or the value cannot be read.
  # The sender must not read a failed read as "first run" — see `initial?`.
  def self.record(blast)
    raw = $redis.get(RedisKey.blast_relaunch_wave(blast.id))
    return nil if raw.blank?

    parsed = JSON.parse(raw)
    parsed.is_a?(Hash) ? parsed : nil
  rescue JSON::ParserError
    nil
  end

  def self.state(blast)
    record(blast)&.fetch("state", nil)
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: blast.id)
    nil
  end

  # The same read, but a value it cannot read raises instead of answering nil. Callers that WRITE a
  # blast's outcome use this: nil reads as "not staged", and on a write path that means finishing a
  # blast whose remaining recipients the gate still holds, which drops them for good. A retry is
  # the safe answer, so a Redis error or an unreadable value goes up to Sidekiq.
  def self.state!(blast)
    raw = $redis.get(RedisKey.blast_relaunch_wave(blast.id))
    return nil if raw.blank?

    parsed = JSON.parse(raw)
    raise "unreadable relaunch gate state for blast #{blast.id}: #{raw.truncate(200)}" unless parsed.is_a?(Hash)

    parsed.fetch("state", nil)
  end

  # No state yet: this run is the first wave. A read that fails raises instead of answering yes: a
  # retry that re-picked a wave would send to people the gate has not approved.
  def self.initial?(blast)
    $redis.get(RedisKey.blast_relaunch_wave(blast.id)).blank?
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: blast.id)
    raise
  end

  def self.released?(blast)
    state(blast) == STATE_RELEASED
  end

  # The first wave went out and the remainder is held for this gate. Everything that would treat the
  # blast as finished, stalled or resumable asks this first.
  def self.awaiting_gate?(blast)
    [STATE_AWAITING_GATE, STATE_HELD].include?(state(blast))
  end

  # `awaiting_gate?` on a write path: a state it cannot read raises, so a caller about to stamp the
  # blast finished retries instead of treating the gate as absent.
  def self.awaiting_gate!(blast)
    [STATE_AWAITING_GATE, STATE_HELD].include?(state!(blast))
  end

  # The gate's own job runs only on a blast still awaiting its read. A held blast is waiting on a
  # person: deciding it here would release or stop a send nobody has answered for.
  def self.gate_due?(blast)
    state!(blast) == STATE_AWAITING_GATE
  end

  # The gate read numbers it will not decide on. Only a person moves it from here.
  def self.held?(blast)
    state(blast) == STATE_HELD
  end

  # When the gate next reads the wave. nil once released.
  def self.read_at(blast)
    value = record(blast)&.fetch("read_at", nil)
    Time.zone.parse(value) if value.present?
  rescue ArgumentError
    nil
  end

  # The wave still owes recipients to a provider: the sender publishes that count before its first
  # handoff and decrements it after each call returns, so a positive value means the wave is out but
  # not finished. Rates read now would be a verdict on half a wave.
  def self.wave_in_flight?(blast)
    pending = $redis.get(RedisKey.blast_pending_recipients(blast.id))
    pending.present? && pending.to_i.positive?
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: blast.id)
    # Unreadable counts as in flight: the gate looks again rather than deciding blind.
    true
  end

  # The part of the audience the first wave reaches. Ordered by a stable hash of the member rather
  # than by id, so the wave is not always the same slice of the list (the oldest buyers, one
  # product's customers) — which is what makes its rates mean anything.
  def self.first_wave(members)
    members.sort_by { |member| Zlib.crc32("#{member.id}:#{member.email}") }
           .first(first_wave_size(members.size))
  end

  def self.first_wave_size(total)
    (total * FIRST_WAVE_FRACTION).ceil
  end

  # Called before the first wave is handed to the provider: the state and the wave's members are
  # written first, so a kill during the wave still leaves the gate to release or stop the rest and a
  # retry that reaches only the wave's own recipients.
  def self.hold_for_gate!(blast, members:, at: GATE_DELAY.from_now)
    ids = members.map { _1.id.to_s }
    $redis.pipelined do |pipe|
      pipe.set(RedisKey.blast_relaunch_wave(blast.id), gate_json(state: STATE_AWAITING_GATE, read_at: at), ex: STATE_TTL.to_i)
      pipe.del(RedisKey.blast_relaunch_wave_members(blast.id))
      # SADD refuses an empty list, and an empty wave (everyone already emailed, say) still needs the
      # state: the gate then reads it and asks a person, rather than sending to an audience it never saw.
      unless ids.empty?
        pipe.sadd(RedisKey.blast_relaunch_wave_members(blast.id), ids)
        pipe.expire(RedisKey.blast_relaunch_wave_members(blast.id), STATE_TTL.to_i)
      end
    end
    RelaunchBlastGateJob.perform_at(at, blast.id)
  end

  # A wave still handing off when the gate ran: keep the hold and look again later. Returns the
  # number of rechecks this gate has now made. Past MAX_WAVE_RECHECKS it books nothing: the caller
  # asks a person instead, and a job booked here would fire on that held blast an hour later.
  def self.rehold!(blast)
    record = self.record(blast)
    rechecks = record&.fetch("rechecks", 0).to_i + 1
    at = RECHECK_DELAY.from_now
    $redis.set(
      RedisKey.blast_relaunch_wave(blast.id),
      gate_json(state: STATE_AWAITING_GATE, read_at: at, rechecks:),
      ex: STATE_TTL.to_i
    )
    RelaunchBlastGateJob.perform_at(at, blast.id) if rechecks <= MAX_WAVE_RECHECKS
    rechecks
  end

  # Numbers that neither release nor stop the send ask a person. The state stops the gate from
  # deciding again, and the message names the two calls that end it, so nobody has to find them.
  def self.hold!(blast, report:, why:)
    $redis.pipelined do |pipe|
      pipe.set(RedisKey.blast_relaunch_wave(blast.id), gate_json(state: STATE_HELD, read_at: nil), ex: STATE_TTL.to_i)
      pipe.expire(RedisKey.blast_relaunch_wave_members(blast.id), STATE_TTL.to_i)
    end
    InternalNotificationWorker.perform_async(
      "payments",
      "Relaunch send held",
      "Relaunch blast #{blast.id} (post #{blast.post_id}, seller #{blast.seller_id}) sent its first wave " \
        "and is held. #{why} #{report}.\n" \
        "Release it: RelaunchBlastGate.release!(#{blast.id}) then SendPostBlastEmailsJob.perform_async(#{blast.id}). " \
        "Stop it: PostEmailBlast.stop_for_relaunch_gate(#{blast.id}).",
      "red"
    )
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: blast.id)
  end

  # Member ids of the first wave, for a retry that must not reach the held remainder.
  def self.first_wave_member_ids(blast)
    ids = $redis.smembers(RedisKey.blast_relaunch_wave_members(blast.id))
    ids.present? ? ids.to_set : nil
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: blast.id)
    nil
  end

  def self.release!(blast)
    $redis.pipelined do |pipe|
      pipe.set(RedisKey.blast_relaunch_wave(blast.id), gate_json(state: STATE_RELEASED, read_at: nil), ex: STATE_TTL.to_i)
      pipe.unlink(RedisKey.blast_relaunch_wave_members(blast.id))
    end
  end

  # Stops the send where it stands: what went out stays, the remainder does not go.
  def self.pause!(blast)
    stopped = PostEmailBlast.stop_for_relaunch_gate(blast.id)
    return 0 unless stopped.positive?

    $redis.pipelined do |pipe|
      pipe.unlink(RedisKey.blast_relaunch_wave(blast.id))
      pipe.unlink(RedisKey.blast_relaunch_wave_members(blast.id))
      pipe.unlink(RedisKey.installment_email_complaints(blast.post_id))
    end
    stopped
  end

  # Rates for the first wave, which is all that has gone out when the gate reads them. A read that
  # fails raises rather than reporting zeroed counts: `delivered > 0` with `bounced`/`complained` at
  # zero reads as a perfect wave and releases the whole remainder, so the gate must retry instead.
  def self.report_for(blast)
    # The delivery count is buffered in Redis and folded in on completion, and a gated blast never
    # completes; without this flush it would read as zero sends.
    PostEmailBlast.flush_delivery_delta!(blast.id)
    blast.reload
    rows = CreatorContactingCustomersEmailInfo.where(
      installment_id: blast.post_id,
      email_name: EmailEventInfo::PURCHASE_INSTALLMENT_MAILER_METHOD
    )
    Report.new(
      delivered: blast.delivery_count.to_i,
      sent: rows.count,
      bounced: rows.where(state: "bounced").count,
      complained: ($redis.get(RedisKey.installment_email_complaints(blast.post_id)) || 0).to_i
    )
  end

  # :release sends the remainder, :pause stops the send, :hold keeps it held and asks a person.
  def self.decision_for(blast)
    decision_for_report(report_for(blast))
  end

  def self.decision_for_report(report)
    # Nothing reached anyone (no callback yet, or every recipient was skipped): that is not evidence
    # of a healthy audience, so a person decides rather than the gate releasing the whole list.
    return :hold if report.delivered.zero?

    if report.bounce_rate < RELEASE_MAX_BOUNCE_RATE && report.complaint_rate < RELEASE_MAX_COMPLAINT_RATE
      :release
    elsif report.bounce_rate > PAUSE_MAX_BOUNCE_RATE || report.complaint_rate > PAUSE_MAX_COMPLAINT_RATE
      :pause
    else
      :hold
    end
  end

  def self.gate_json(state:, read_at:, rechecks: 0)
    { state:, read_at: read_at&.utc&.iso8601, rechecks: }.to_json
  end
  private_class_method :gate_json
end
