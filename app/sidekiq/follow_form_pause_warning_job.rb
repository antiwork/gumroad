# frozen_string_literal: true

# Runs when Follower::ConfirmRateGate reads :warning on a follow request (at most once an hour per
# seller): the form is still open, but its confirm rate is close to the line that closes it.
#
# Only a seller FlagFollowHarvesterJob would not flag is warned (a paid sale, or a person cleared
# it). A seller that never sold may exist only to make us send mail, and a warning would tell it
# to slow down; the gate and the review queue handle that seller.
#
# Once per window: a WARNING_AUTHOR_NAME note marks the warning, and no second warning goes out
# while a warning or a closure notice from the last WINDOW exists.
class FollowFormPauseWarningJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default

  WARNING_AUTHOR_NAME = "follow_harvest_gate_warning"

  def perform(seller_id)
    seller = User.find_by(id: seller_id)
    return if seller.nil?

    notify = false
    seller.with_lock do
      return unless seller.account_active?
      return unless cleared?(seller)
      return if told_in_this_window?(seller)

      # Recount from the database: the gate's figure may be up to its cache TTL old.
      Rails.cache.delete(Follower::ConfirmRateGate.cache_key_for(seller.id))
      gate = Follower::ConfirmRateGate.new(seller)
      return unless gate.warning?

      stats = gate.stats
      seller.comments.create!(
        author_name: WARNING_AUTHOR_NAME,
        comment_type: Comment::COMMENT_TYPE_NOTE,
        content: "Warned that the follow form may pause, on #{Time.current.to_fs(:formatted_date_full_month)}: " \
                 "#{stats.confirmed} of #{stats.requests} follow requests in the last " \
                 "#{Follower::ConfirmRateGate::WINDOW.inspect} confirmed (#{(stats.rate * 100).round(1)}%). The form is still open."
      )
      notify = true
    end

    # After the commit, so a rolled-back note never leaves a sent email behind.
    ContactingCreatorMailer.follow_form_pause_warning(seller.id).deliver_later if notify
  end

  private
    def cleared?(seller)
      seller.verified? || seller.compliant? ||
        Purchase.where(seller_id: seller.id).successful.where("purchases.price_cents > 0").exists?
    end

    def told_in_this_window?(seller)
      seller.comments.where(
        author_name: [WARNING_AUTHOR_NAME, FlagFollowHarvesterJob::NOTICE_AUTHOR_NAME],
        created_at: Follower::ConfirmRateGate::WINDOW.ago..
      ).exists?
    end
end
