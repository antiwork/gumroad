# frozen_string_literal: true

class RelaunchBlastGate < ApplicationRecord
  belongs_to :post_email_blast
  has_many :recipients, class_name: "RelaunchBlastRecipient"

  MIN_STAGED_AUDIENCE = 200
  FIRST_WAVE_PERCENT = 15
  MINIMUM_WAVE_PERCENT = 10
  BATCH_SIZE = 100
  GATE_DELAY = 6.hours
  RECHECK_DELAY = 1.hour
  MAX_HANDOFF_TIME = 12.hours
  RELEASE_UNDELIVERED_RATE = 0.02
  STOP_UNDELIVERED_RATE = 0.03
  COMPLAINT_RATE = 0.001

  enum :state, %w[sending awaiting held released stopped].index_by(&:itself), prefix: false
  scope :holding_remainder, -> { where(state: %w[sending awaiting held]) }

  def self.stage(blast, members:)
    blast.with_lock do
      return if blast.completed_at? || blast.expired_at?
      existing = find_by(post_email_blast_id: blast.id)
      return existing if existing || members.size < MIN_STAGED_AUDIENCE

      gate = create!(post_email_blast: blast, audience_size: members.size, state: :sending, check_at: Time.current)
      wave = members.min_by((members.size * FIRST_WAVE_PERCENT).fdiv(100).ceil) { |member| Zlib.crc32("#{member.id}:#{member.email}") }
      wave.each_slice(BATCH_SIZE).with_index do |batch, index|
        gate.recipients.insert_all!(batch.map { |member| { audience_member_id: member.id, batch_number: index } })
      end
      gate
    end
  end

  def self.release!(blast_id)
    gate = find_by!(post_email_blast_id: blast_id)
    gate.with_lock do
      raise ArgumentError, "The send is not held" unless gate.held? || gate.released?
      gate.update!(state: :released, check_at: Time.current) if gate.held?
    end
    gate.advance!
  end

  def self.stop!(blast_id)
    gate = find_by!(post_email_blast_id: blast_id)
    gate.with_lock do
      raise ArgumentError, "The remainder is already released" if gate.released?
      gate.stop_send! unless gate.stopped?
    end
  end

  def stop_send!(reason = PostEmailBlast::EXPIRY_RELAUNCH_GATE)
    PostEmailBlast.stop_and_release_unused_quota(post_email_blast, reason)
    update!(state: :stopped, check_at: nil)
  end

  # The recurring job reads this deadline after an enqueue failure or worker exit.
  def advance!
    with_lock do
      return unless check_at && check_at <= Time.current
      blast = post_email_blast
      if blast.completed_at? || blast.expired_at?
        update!(check_at: nil)
      elsif blast.post&.relaunch_offer_ended?
        stop_send!(PostEmailBlast::EXPIRY_RELAUNCH_OFFER)
      elsif sending?
        batches = recipients.where(processed: false).distinct.pluck(:batch_number)
        if batches.empty?
          await_callbacks!
        elsif created_at <= MAX_HANDOFF_TIME.ago
          hold!("The first wave did not finish.")
        else
          batches.each { |batch| SendRelaunchWaveJob.perform_async(id, batch) || raise("Could not enqueue Relaunch wave") }
          update!(check_at: next_check(RECHECK_DELAY.from_now))
        end
      elsif awaiting?
        outcomes = report
        case outcomes.decision
        when :release then dispatch_remainder!
        when :stop then stop_send!
        when :hold then hold!("Check the first wave's delivery, bounce and complaint counts.", outcomes)
        end
      elsif released?
        dispatch_remainder!
      end
    end
  end

  def finish_wave!
    with_lock { await_callbacks! if sending? && !recipients.where(processed: false).exists? }
  end

  Report = Struct.new(:audience_size, :planned, :accepted, :delivered, :bounced, :failed, :complained, keyword_init: true) do
    def decision
      return :hold if accepted.zero?
      undelivered = bounced + failed
      return :stop if undelivered.fdiv(accepted) > STOP_UNDELIVERED_RATE
      return :stop if complained.positive? && (delivered.zero? || complained.fdiv(delivered) > COMPLAINT_RATE)
      # The wave targets 15% of the original audience. Live opt-outs can reduce it to 10%.
      return :hold if accepted * 100 < audience_size * MINIMUM_WAVE_PERCENT
      return :hold if delivered.zero? || delivered + undelivered != accepted
      return :release if undelivered.fdiv(accepted) < RELEASE_UNDELIVERED_RATE && complained.fdiv(delivered) < COMPLAINT_RATE

      :hold
    end
  end

  def report
    # A later bounce supersedes a delivery. A callback also proves provider acceptance.
    counts = recipients.pick(
      Arel.sql("COUNT(*)"), Arel.sql("SUM(accepted OR delivered OR bounced OR failed OR complained)"),
      Arel.sql("SUM(delivered AND NOT bounced AND NOT failed)"), Arel.sql("SUM(bounced)"),
      Arel.sql("SUM(failed AND NOT bounced)"), Arel.sql("SUM(complained)")
    ).map(&:to_i)
    Report.new(audience_size:, **%i[planned accepted delivered bounced failed complained].zip(counts).to_h)
  end

  private
    def await_callbacks!
      update!(state: :awaiting, check_at: next_check(GATE_DELAY.from_now))
    end

    def next_check(time)
      [time, post_email_blast.post&.relaunch_offer_deadline].compact.min
    end

    def hold!(reason, outcomes = report)
      InternalNotificationWorker.perform_async(
        "payments", "Relaunch send held",
        "Blast #{post_email_blast_id}: #{reason} #{outcomes.to_h}. " \
          "Release with RelaunchBlastGate.release!(#{post_email_blast_id}) or stop with RelaunchBlastGate.stop!(#{post_email_blast_id}).", "red"
      ) || raise("Could not enqueue Relaunch alert")
      update!(state: :held, check_at: next_check(nil))
    end

    def dispatch_remainder!
      update!(state: :released, check_at: nil)
      # The sender takes a shared lock on this row before acting on the release.
      SendPostBlastEmailsJob.perform_async(post_email_blast_id) || raise("Could not enqueue Relaunch remainder")
    end
end
