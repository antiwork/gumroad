# frozen_string_literal: true

# Run once, right after `:annual_high_volume_seller_fee` is turned on (gp#6704), so a seller already
# past $100,000 this year gets the rate now instead of after their next sale:
#
#   Onetime::RefreshAnnualHighVolumeFeeEligibility.process                  # dry run, returns the count
#   Onetime::RefreshAnnualHighVolumeFeeEligibility.process(dry_run: false)
#
# Sales are summed before refunds, so a seller whose marker went stale while the flag was off is
# visited and cleared too. One query per calendar month, so no single query covers the whole year.
module Onetime
  class RefreshAnnualHighVolumeFeeEligibility
    def self.process(dry_run: true)
      ids = candidate_seller_ids
      ids.each { |id| RefreshAnnualHighVolumeSellerFeeEligibilityJob.perform_async(id) } unless dry_run
      ids.size
    end

    def self.candidate_seller_ids
      totals = Hash.new(0)
      month = Time.current.beginning_of_year
      while month <= Time.current
        ReplicaLagWatcher.watch
        Purchase.successful
          .where("purchases.price_cents > 0")
          .where(created_at: month...month.next_month)
          .group(:seller_id)
          .sum(:price_cents)
          .each { |seller_id, cents| totals[seller_id] += cents }
        month = month.next_month
      end
      totals.select { |_, cents| cents >= User::ANNUAL_HIGH_VOLUME_FEE_THRESHOLD_CENTS }.keys.sort
    end
  end
end
