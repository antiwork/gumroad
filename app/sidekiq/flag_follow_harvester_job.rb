# frozen_string_literal: true

# Queues a seller for risk review when its follow requests trip Follower::ConfirmRateGate and it has
# never made a paid sale. Anyone can fill a stranger's form with addresses that never confirm, so
# this rate on its own must not take a new seller down: it flags (flagged_for_fraud, the state the
# review queue reads) and never suspends.
class FlagFollowHarvesterJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default

  AUTHOR_NAME = "follow_harvest_gate"

  def perform(seller_id)
    seller = User.find_by(id: seller_id)
    return if seller.nil?

    # Re-read under lock so a concurrent suspension or human review is not overwritten.
    seller.with_lock do
      return unless seller.account_active?
      return if seller.verified? || seller.compliant? || !seller.can_flag_for_fraud?
      # A paid sale: a free claim of its own product would otherwise be a one-click way out.
      return if Purchase.where(seller_id: seller.id).successful.where("purchases.price_cents > 0").exists?

      # Recount from the database: the gate's figure may be up to its cache TTL old.
      Rails.cache.delete(Follower::ConfirmRateGate.cache_key_for(seller.id))
      gate = Follower::ConfirmRateGate.new(seller)
      return unless gate.closed?

      stats = gate.stats
      seller.flag_for_fraud!(
        author_name: AUTHOR_NAME,
        content: "Flagged for fraud by #{AUTHOR_NAME} on #{Time.current.to_fs(:formatted_date_full_month)}: " \
                 "#{stats.confirmed} of #{stats.requests} follow requests in the last " \
                 "#{Follower::ConfirmRateGate::WINDOW.inspect} confirmed (#{(stats.rate * 100).round(1)}%), " \
                 "and the account has never made a paid sale. The follow form may be sending mail to addresses that never asked."
      )
    end
  end
end
