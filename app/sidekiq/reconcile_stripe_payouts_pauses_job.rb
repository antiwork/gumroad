# frozen_string_literal: true

# Queues a re-check of every seller whose payouts Stripe has paused. Only the `account.updated`
# webhook clears that pause, so a missed delivery would otherwise leave it stuck.
#
# Each check reads from Stripe, and checkout shares that rate limit, so the checks are spread out.
# Sellers with a balance go first, to be checked before the day's payout runs, then the newest
# pauses: Stripe rarely lifts an old one.
class ReconcileStripePayoutsPausesJob
  include Sidekiq::Job
  sidekiq_options queue: :low, lock: :until_executed, retry: 2
  include RecurringLockTtl
  recurring_lock_ttl max_attempt: 30.minutes

  BATCH_SIZE = 1_000
  CHECKS_PER_SECOND = 10

  def perform
    seller_ids = paused_seller_ids
    return if seller_ids.empty?

    first_check_at = Time.current.to_f
    Sidekiq::Client.push_bulk(
      "class" => ReconcileStripePayoutsPauseForSellerJob,
      "args" => seller_ids.zip,
      "at" => seller_ids.each_index.map { |index| first_check_at + index.fdiv(CHECKS_PER_SECOND) }
    )
  end

  private
    def paused_seller_ids
      with_balance = []
      without_balance = []

      seller_ids_by_newest_pause.each_slice(BATCH_SIZE) do |ids|
        paused_ids = ids & User.payouts_paused_internally
                               .where(id: ids)
                               .where("json_data->>'$.payouts_paused_by' = ?", User::PAYOUT_PAUSE_SOURCE_STRIPE)
                               .ids
        ids_with_balance = paused_ids & Balance.unpaid
                                               .where(user_id: paused_ids)
                                               .group(:user_id)
                                               .having("SUM(amount_cents) > 0")
                                               .pluck(:user_id)

        with_balance.concat(ids_with_balance)
        without_balance.concat(paused_ids - ids_with_balance)
      end

      with_balance + without_balance
    end

    # From the pause comments rather than `users.flags`, which has no index. Sorted here because with
    # ORDER BY id MySQL leaves the index on comment_type, walks the primary key and times out.
    def seller_ids_by_newest_pause
      Comment.alive
             .with_type_payouts_paused
             .where(commentable_type: "User")
             .where(author_name: StripeMerchantAccountManager::STRIPE_PAYOUTS_SYNC_COMMENT_AUTHOR)
             .pluck(:id, :commentable_id)
             .sort.reverse.map(&:last).uniq
    end
end
