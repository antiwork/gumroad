# frozen_string_literal: true

# Books the two follow-ups a scheduled Relaunch send gets (gp#5665, part of the Relaunch v1 plan):
# one resend to the recipients who never opened the email, and one last-day note to the recipients
# who opened it and did not click.
#
# Both are re-sends of the seller's OWN approved Relaunch email — the same post, the same words,
# the same offer — to a subset of that send's recipients. That is why nothing new is written here
# and nothing is mailed on the seller's behalf: the seller reviewed this email and picked its
# moment, and the copy already names the sale's end date, so a repeat of it on the last day is
# accurate without a second draft to approve.
#
# Every time comes off the stored schedule (`installment_rule.to_be_published_at`). With no stored
# schedule there is nothing to plan, and a reschedule replaces the plan because each booked job
# carries the rule version it was booked for.
class RelaunchFollowupScheduleService
  # The non-opener resend goes a day after the send, once the open-tracking walk has settled.
  NON_OPENER_RESEND_DELAY = 24.hours

  # The last-day note goes this long before the sale ends: late enough to be the last word, early
  # enough that someone who acts on it still has time to buy before the code stops working.
  LAST_DAY_NOTE_LEAD = 1.day

  # A follow-up whose moment has already passed when the schedule is stored is dropped rather than
  # sent late: a reminder that lands after the sale ended is worse than no reminder.
  MINIMUM_LEAD = 1.hour

  def self.schedule_for(installment, sale_ends_at:)
    new(installment:, sale_ends_at:).schedule
  end

  def initialize(installment:, sale_ends_at:)
    @installment = installment
    @sale_ends_at = sale_ends_at
  end

  # Books one job per follow-up and returns the times it booked, keyed by recipient filter. Keys
  # are the two follow-up kinds, so the caller and its specs read the same names the blast rows use.
  def schedule
    times = planned_times
    return {} if times.empty?

    rule_version = installment.installment_rule.version
    times.each do |kind, run_at|
      job_id = RelaunchFollowupJob.perform_at(run_at, installment.id, kind, rule_version, sale_ends_at.to_i)
      raise "Sidekiq did not book the #{kind} follow-up for post #{installment.id}" if job_id.blank?
    end
    times
  end

  # What it would book, without booking: the times that are still far enough ahead to be worth
  # sending. Public so the plan can be shown or asserted without writing jobs.
  def planned_times
    # An unscheduled post keeps a soft-deleted rule, whose old time must not be followed up on.
    rule = installment.installment_rule
    return {} if rule.nil? || rule.deleted_at.present?

    send_at = rule.to_be_published_at
    return {} if send_at.blank?

    {
      PostEmailBlast::RECIPIENT_FILTER_UNOPENED => send_at + NON_OPENER_RESEND_DELAY,
      PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK => sale_ends_at - LAST_DAY_NOTE_LEAD,
    }.select { _2 > [Time.current, send_at].max + MINIMUM_LEAD }
  end

  private
    attr_reader :installment, :sale_ends_at
end
