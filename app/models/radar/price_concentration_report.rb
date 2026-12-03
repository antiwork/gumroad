# frozen_string_literal: true

# The last price-concentration report for one seller. It exists so the daily scan names a seller
# once and then stays quiet until something actually changes, instead of posting the same list to
# the risk room every morning. Written and read by AlertOnSellersWithConcentratedPricesJob.
class Radar::PriceConcentrationReport < ApplicationRecord
  self.table_name = "radar_price_concentration_reports"

  # Re-report a seller once their concentration climbs this far past what was last reported. A
  # seller at 80% who reaches 95% is a worse signal than the one we already showed; a seller moving
  # from 81% to 83% is the same seller and does not need a second line.
  RE_REPORT_SHARE_JUMP = 0.15

  # Re-report a seller whose paid-sales base at least doubles — a reseller scaling up is new
  # information even when the share barely moves.
  RE_REPORT_SALES_MULTIPLE = 2

  # Never suppress a seller forever: after this long the report is stale and is sent again, so a
  # seller who keeps a concentrated catalog at a steady share still resurfaces.
  SUPPRESSION_PERIOD = 90.days

  # A seller is suppressed when we reported them recently and nothing material has changed since.
  def suppressed?(seller)
    return false if reported_at < SUPPRESSION_PERIOD.ago
    return false if seller[:share] >= share + RE_REPORT_SHARE_JUMP
    return false if seller[:paid_sales] >= paid_sales * RE_REPORT_SALES_MULTIPLE

    true
  end

  # The reports for the given scan sellers, keyed by seller id, in one read.
  def self.for_sellers(sellers)
    return {} if sellers.empty?

    where(seller_id: sellers.map { |seller| seller[:seller_id] }).index_by(&:seller_id)
  end

  # Upsert the last-reported snapshot for each seller we actually named in the message.
  def self.record!(sellers)
    now = Time.current

    sellers.each do |seller|
      report = find_or_initialize_by(seller_id: seller[:seller_id])
      report.update!(share: seller[:share], paid_sales: seller[:paid_sales], reported_at: now)
    end
  end
end
