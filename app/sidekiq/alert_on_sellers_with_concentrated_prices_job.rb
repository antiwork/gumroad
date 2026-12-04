# frozen_string_literal: true

class AlertOnSellersWithConcentratedPricesJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  SELLERS_PER_EMAIL = 25

  def perform
    scanned_at = Time.current.utc.iso8601(6)
    sellers = Radar::SellerPriceConcentrationScanService.call.fetch(:sellers)

    # Keep the scan results with the delivery job. A seller can leave the activity window before a retry.
    sellers.each_slice(SELLERS_PER_EMAIL) do |batch|
      DeliverSellerPriceConcentrationReportJob.perform_async(scanned_at, batch.as_json)
    end
  end
end
