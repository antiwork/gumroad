# frozen_string_literal: true

# Reads the first wave of a staged Relaunch send and decides the rest of the list (gp#5672).
#
# It is booked by `RelaunchBlastGate.hold_for_gate!` before the wave goes out, at a time far enough
# past the wave for its bounces to have come back. A healthy wave releases the remainder through the
# same sender that sent the wave; a bad one stops the send where it stands; numbers in between go to
# a person, because releasing a whole list and stopping it are both wrong on a coin flip.
class RelaunchBlastGateJob
  include Sidekiq::Job
  sidekiq_options retry: 10, queue: :default

  def perform(blast_id)
    blast = PostEmailBlast.find_by(id: blast_id)
    return if blast.nil?
    return unless blast.completed_at.nil? && blast.expired_at.nil?
    # Released, stopped, never staged — or held for a person: nothing for this job to decide. A
    # held blast must not be decided here, or a job booked before the hold could release or stop a
    # send waiting on a human's answer.
    return unless RelaunchBlastGate.gate_due?(blast)

    # The wave is a send of its own and may be split into slices still handing off. Rates read now
    # would judge half of it, so look again once it owes nothing. A wave that never settles is our
    # bug, not the audience's, and goes to a person after a bounded number of looks.
    if RelaunchBlastGate.wave_in_flight?(blast)
      if RelaunchBlastGate.rehold!(blast) > RelaunchBlastGate::MAX_WAVE_RECHECKS
        RelaunchBlastGate.hold!(blast, report: RelaunchBlastGate.report_for(blast), why: "Its first wave never finished handing off.")
      end
      return
    end

    # One reading for both the decision and the message: two reads could disagree.
    report = RelaunchBlastGate.report_for(blast)
    decision = RelaunchBlastGate.decision_for_report(report)

    case decision
    when :release
      RelaunchBlastGate.release!(blast)
      # The same sender sends the rest: it drops everyone the wave already reached and reads the
      # released state as permission for the full list.
      SendPostBlastEmailsJob.perform_async(blast.id)
      Rails.logger.info("[#{self.class.name}] blast_id=#{blast.id} released (#{report})")
    when :pause
      RelaunchBlastGate.pause!(blast)
      Rails.logger.warn("[#{self.class.name}] blast_id=#{blast.id} stopped by the gate (#{report})")
    else
      RelaunchBlastGate.hold!(blast, report:, why: "Its bounce and complaint rates fell between the release and the stop thresholds.")
    end
  end
end
