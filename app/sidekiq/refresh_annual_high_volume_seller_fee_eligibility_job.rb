# frozen_string_literal: true

# Recomputes one seller's cached year-to-date GMV flag, used by the 5%-after-$100k-a-year fee.
# until_executing, not until_executed: a sale or refund that commits while the job runs must be
# able to queue the next one.
class RefreshAnnualHighVolumeSellerFeeEligibilityJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low, lock: :until_executing

  def perform(seller_id)
    seller = User.find_by(id: seller_id)
    return if seller.nil?
    return unless Feature.active?(:annual_high_volume_seller_fee, seller)

    seller.refresh_annual_high_volume_fee_eligibility!
  end
end
