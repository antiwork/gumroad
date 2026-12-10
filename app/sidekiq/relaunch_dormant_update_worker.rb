# frozen_string_literal: true

# The monthly dormant variant of the Monday weekly update (gp#5666).
#
# It walks the nightly lifecycle table instead of the week's sellers, because the sellers it serves
# are exactly the ones SellerUpdatesWorker has nothing to say to. The service applies the rest of
# the gate (flag, frozen coin, consent, 30-day and three-per-cycle caps), so this worker stays a
# loop and can be rerun without mailing anyone twice.
class RelaunchDormantUpdateWorker
  include Sidekiq::Job
  include RecurringLockTtl

  sidekiq_options retry: 1, queue: :default, lock: :until_executed
  # One pass over the relaunchable sellers takes minutes; a lock held longer means the previous run
  # died mid-pass, and a second one would only double the sends it is trying to avoid.
  recurring_lock_ttl max_attempt: 6.hours

  def perform
    SellerLifecycleDaily.relaunchable.reachable.find_each do |row|
      seller = User.find_by(id: row.user_id)
      next if seller.nil?

      RelaunchDormantUpdateService.call(seller)
    end
  end
end
