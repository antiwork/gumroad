# frozen_string_literal: true

# Tells a seller that the follow form Follower::ConfirmRateGate closed is open again. The form reopens
# by itself when old requests leave the window, so no request or event marks that moment: this looks
# once a day at every seller FlagFollowHarvesterJob told about a closure.
#
# A REOPENED_AUTHOR_NAME note marks the mail. A form that would close again after a few more
# unconfirmed requests waits, and at most one mail goes out per WINDOW, so a form that hovers around
# the gate's line does not mail the seller each time it opens.
class FollowFormReopenedNoticeJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  REOPENED_AUTHOR_NAME = "follow_harvest_gate_reopened"
  FEATURE = :follow_form_reopened_email
  # A closure lasts at most one WINDOW, and a mail can wait one more WINDOW for the limit above.
  LOOKBACK = Follower::ConfirmRateGate::WINDOW * 2

  def perform
    return unless Feature.active?(FEATURE)

    seller_ids = Comment.where(
      commentable_type: User.name,
      comment_type: Comment::COMMENT_TYPE_NOTE,
      author_name: FlagFollowHarvesterJob::NOTICE_AUTHOR_NAME,
      created_at: LOOKBACK.ago..
    ).distinct.pluck(:commentable_id)

    User.where(id: seller_ids).find_each do |seller|
      notify_if_reopened(seller)
    rescue ActiveRecord::QueryAborted
      # An unfinished count does not show that the form is open. The next run asks again.
      Rails.logger.warn("FollowFormReopenedNoticeJob skipped seller #{seller.id}: the count was cut off")
    end
  end

  private
    def notify_if_reopened(seller)
      notify = false
      seller.with_lock do
        next if !seller.account_active? || seller.flagged?
        next if told?(seller)

        gate = Follower::ConfirmRateGate.new(seller)
        gate.recount!
        next if gate.closed_or_about_to_close?

        seller.comments.create!(
          author_name: REOPENED_AUTHOR_NAME,
          comment_type: Comment::COMMENT_TYPE_NOTE,
          content: "Follow form found open again after the confirm-rate gate closed it, on " \
                   "#{Time.current.to_fs(:formatted_date_full_month)}. The seller was emailed."
        )
        notify = true
      end

      # After the commit, so a rolled-back note never leaves a sent email behind.
      ContactingCreatorMailer.follow_form_reopened(seller.id).deliver_later if notify
    end

    def told?(seller)
      closed_at = seller.comments.where(author_name: FlagFollowHarvesterJob::NOTICE_AUTHOR_NAME).maximum(:created_at)
      since = [closed_at, Follower::ConfirmRateGate::WINDOW.ago].compact.min
      seller.comments.where(author_name: REOPENED_AUTHOR_NAME, created_at: since..).exists?
    end
end
