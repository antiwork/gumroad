# frozen_string_literal: true

# Recomputes the cached month-to-date GMV flag used by the 5%-after-$20k fee.
# Per-seller on each successful sale; nightly with no args to drop sellers who fell below.
class RefreshHighVolumeSellerFeeEligibilityJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  def perform(seller_id = nil)
    if seller_id.present?
      User.find_by(id: seller_id)&.refresh_high_volume_fee_eligibility!
      return
    end

    seller_ids_to_refresh.each { |id| self.class.perform_async(id) }
  end

  private
    # Threshold-crossers can only appear via new paid sales, but the per-sale hook can
    # be missed (dead job, flag ramped after the sales landed), so recompute the full
    # qualifying set from purchases each night instead of only yesterday's sellers.
    #
    # The same one query also finds the sellers to drop. Eligibility is month-keyed
    # (User#high_volume_fee_eligible?), so only a marker for the current month can grant
    # the rate, and a seller could only earn it by crossing the threshold this month.
    # Summing this month's successful sales before refunds therefore returns every
    # seller who qualifies now plus every one a refund took back below it, without
    # scanning users.json_data. A marker left from an earlier month grants nothing
    # and is cleared by that seller's next sale.
    def seller_ids_to_refresh
      Purchase.successful
        .where("purchases.price_cents > 0")
        .where("purchases.created_at >= ?", Time.current.beginning_of_month)
        .group(:seller_id)
        .having("SUM(purchases.price_cents) >= ?", User::HIGH_VOLUME_FEE_THRESHOLD_CENTS)
        .pluck(:seller_id)
    end
end
