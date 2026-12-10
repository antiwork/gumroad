# frozen_string_literal: true

# Fires one booked Relaunch follow-up (gp#5665): a resend to the recipients who never opened the
# seller's Relaunch email, or the last-day note to the ones who opened it and did not click.
#
# Booked by RelaunchFollowupScheduleService off the seller's stored schedule, and it re-checks
# everything that can change between booking and firing:
# - the Relaunch flag still reaches this seller (a holdout seller is never mailed),
# - the post is still alive, published and still asks to email,
# - the stored schedule is the one this job was booked for (a reschedule books its own),
# - the original send actually happened (a follow-up to a send that never went out is meaningless),
# - the seller has not already resent to those recipients since that send, and
# - this follow-up has not already fired.
#
# The last check is a Redis marker set with SET NX, so two workers racing on one booked job cannot
# both create a blast. The blast itself is an ordinary resend row, so the existing send path, its
# per-blast dedupe and its throttle all apply unchanged.
class RelaunchFollowupJob
  include Sidekiq::Job
  include DatabaseRoleRouting
  sidekiq_options retry: 5, queue: :low

  # The marker outlives the longest sale a relaunch can run (7 days) by a wide margin, so a job
  # replayed by Sidekiq well after its time cannot fire a second follow-up.
  FIRED_MARKER_TTL = 30.days

  def perform(installment_id, kind, rule_version = nil, sale_ends_at = nil)
    @installment_id = installment_id
    @kind = kind.to_s

    with_primary_database do
      return unless PostEmailBlast::RESEND_RECIPIENT_FILTERS.include?(@kind)

      post = Installment.find_by(id: installment_id)
      return if post.nil?
      return unless post.alive? && post.published? && post.send_emails?
      return if post.relaunch_offer_ended?
      return unless RelaunchDraftService.enabled_for?(post.seller)

      rule = post.installment_rule
      return if rule.nil? || rule.deleted_at.present?
      # A reschedule stores a new rule version and books its own follow-ups; this job's moment is
      # no longer the seller's.
      return if rule_version.present? && rule.version != rule_version
      # A follow-up repeats an email that was actually sent. If the original send never delivered,
      # there is nobody who opened or did not open, and nothing to follow up.
      regular = post.latest_regular_blast
      return if regular.nil? || regular.expired_at? || (sale_ends_at && Time.current.to_i >= sale_ends_at)
      if post.relaunch? && !regular.completed_at?
        recheck_at = 15.minutes.from_now
        if sale_ends_at && recheck_at.to_i < sale_ends_at
          self.class.perform_at(recheck_at, installment_id, kind, rule_version, sale_ends_at) || raise("Could not rebook Relaunch follow-up")
        end
        return
      end
      return unless regular.first_email_delivered_at?
      # One resend of a kind is the plan. The seller can already have resent to the non-openers by
      # hand, and a second copy of the same email on the same day reads as a bug to the audience.
      return if post.blasts.resends.where(recipient_filter: @kind).where(requested_at: regular.requested_at..).exists?

      return unless claim(@kind)

      book(post, @kind)
    end
  end

  private
    def book(post, kind)
      blast = PostEmailBlast.create!(post:, requested_at: Time.current, recipient_filter: kind)
      SendPostBlastEmailsJob.perform_async(blast.id)
    rescue => e
      # The marker was claimed for a blast that does not exist. Release it so a retry can book the
      # follow-up rather than losing it for a month.
      $redis.del(RedisKey.relaunch_followup_fired(post.id, kind))
      raise e
    end

    # SET NX, so a duplicate or replayed job cannot book a second blast for the same follow-up.
    def claim(kind)
      $redis.set(RedisKey.relaunch_followup_fired(@installment_id, kind), Time.current.to_i, nx: true, ex: FIRED_MARKER_TTL.to_i)
    rescue Redis::BaseError, RedisClient::Error => e
      # Without the marker a retry could send twice, so a Redis failure means do not send.
      ErrorNotifier.notify(e, installment_id: @installment_id, followup: kind)
      false
    end
end
