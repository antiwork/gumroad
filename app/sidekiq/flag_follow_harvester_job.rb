# frozen_string_literal: true

# Runs when Follower::ConfirmRateGate refuses a follow request (at most once an hour per seller).
#
# A seller that has never made a paid sale is queued for risk review. Anyone can fill a stranger's
# form with addresses that never confirm, so this rate on its own must not take a new seller down:
# it flags (flagged_for_fraud, the state the review queue reads) and never suspends.
#
# A seller we do not review (a paid sale, or a person already cleared it) is a harvest ring's
# target, not its tool, and the gate still shuts its form. That seller is told once per closure:
# a NOTICE_AUTHOR_NAME note marks the closure, and since a closure ends once the window drains,
# no second email goes out while a note from the last WINDOW exists.
class FlagFollowHarvesterJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default

  AUTHOR_NAME = "follow_harvest_gate"
  NOTICE_AUTHOR_NAME = "follow_harvest_gate_notice"

  def perform(seller_id)
    seller = User.find_by(id: seller_id)
    return if seller.nil?

    notify = false
    # Re-read under lock so a concurrent suspension or human review is not overwritten.
    seller.with_lock do
      return unless seller.account_active?

      # A paid sale: a free claim of its own product would otherwise be a one-click way out.
      cleared = seller.verified? || seller.compliant? ||
                Purchase.where(seller_id: seller.id).successful.where("purchases.price_cents > 0").exists?
      return if !cleared && !seller.can_flag_for_fraud?
      return if cleared && notice_given_for_this_closure?(seller)

      # Recount from the database: the gate's figure may be up to its cache TTL old.
      Rails.cache.delete(Follower::ConfirmRateGate.cache_key_for(seller.id))
      gate = Follower::ConfirmRateGate.new(seller)
      return unless gate.closed?

      evidence = evidence_for(gate.stats)
      if cleared
        seller.comments.create!(
          author_name: NOTICE_AUTHOR_NAME,
          comment_type: Comment::COMMENT_TYPE_NOTE,
          content: "Follow form closed by the confirm-rate gate on #{Time.current.to_fs(:formatted_date_full_month)}: " \
                   "#{evidence}. Not flagged, since the account has a paid sale or a review cleared it; the seller was emailed."
        )
        notify = true
      else
        seller.flag_for_fraud!(
          author_name: AUTHOR_NAME,
          content: "Flagged for fraud by #{AUTHOR_NAME} on #{Time.current.to_fs(:formatted_date_full_month)}: " \
                   "#{evidence}, and the account has never made a paid sale. The follow form may be sending mail to addresses that never asked."
        )
      end
    end

    # After the commit, so a rolled-back note never leaves a sent email behind.
    ContactingCreatorMailer.follow_form_paused(seller.id).deliver_later if notify
  end

  private
    def notice_given_for_this_closure?(seller)
      # A seller we told the form is open again must hear about the next closure, also within WINDOW.
      reopened_at = seller.comments.where(author_name: FollowFormReopenedNoticeJob::REOPENED_AUTHOR_NAME).maximum(:created_at)
      since = [Follower::ConfirmRateGate::WINDOW.ago, reopened_at].compact.max
      seller.comments.where(author_name: NOTICE_AUTHOR_NAME, created_at: since..).exists?
    end

    def evidence_for(stats)
      "#{stats.confirmed} of #{stats.requests} follow requests in the last " \
        "#{Follower::ConfirmRateGate::WINDOW.inspect} confirmed (#{(stats.rate * 100).round(1)}%)"
    end
end
