# frozen_string_literal: true

# Suspends a seller that uses the follow form as a mail relay: its follow requests trip
# Follower::ConfirmRateGate and it has never made a sale. Such an account exists only to
# make Gumroad send its lure to addresses that never asked (gumroad-private#1465).
#
# Sellers with a paid sale, verified sellers, and sellers a human marked compliant are only
# gated, never suspended here: a person looks at those.
class SuspendFollowHarvesterJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default

  AUTHOR_NAME = "follow_harvest_gate"

  def perform(seller_id)
    seller = User.find_by(id: seller_id)
    return if seller.nil? || !seller.account_active?
    return if seller.verified? || seller.compliant? || !seller.can_suspend_for_fraud?
    # A paid sale: a free claim of its own product would otherwise be a one-click way out.
    return if Purchase.where(seller_id: seller.id).successful.where("purchases.price_cents > 0").exists?

    # Recount from the database: the gate's figure may be up to its cache TTL old.
    Rails.cache.delete(Follower::ConfirmRateGate.cache_key_for(seller.id))
    gate = Follower::ConfirmRateGate.new(seller)
    return unless gate.closed?

    stats = gate.stats
    seller.suspend_for_fraud!(
      author_name: AUTHOR_NAME,
      content: "Suspended for fraud by #{AUTHOR_NAME} on #{Time.current.to_fs(:formatted_date_full_month)}: " \
               "#{stats.confirmed} of #{stats.requests} follow requests in the last " \
               "#{Follower::ConfirmRateGate::WINDOW.inspect} confirmed (#{(stats.rate * 100).round(1)}%), " \
               "and the account has never made a paid sale. The follow form was being used to send mail to addresses that never asked."
    )
  end
end
