# frozen_string_literal: true

# Reports sellers whose paid sales concentrate on a few fixed prices. The scan lives in
# Radar::SellerPriceConcentrationScanService; this job only reports and changes nothing about the accounts.
class AlertOnSellersWithConcentratedPricesJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  MAX_REPORTED = 25

  def perform
    scan = Radar::SellerPriceConcentrationScanService.call

    return if scan[:sellers].empty?

    InternalNotificationWorker.perform_async("risk", "Sellers whose sales concentrate on a few fixed prices", message_for(scan))
  end

  private
    def message_for(scan)
      sellers = scan[:sellers]
      lines = sellers.first(MAX_REPORTED).map { |seller| line_for(seller) }
      omitted = sellers.size - lines.size
      service = Radar::SellerPriceConcentrationScanService

      [
        "#{scan[:truncated] ? "At least " : ""}#{count_of(sellers.size, "seller")} sold most of their paid sales at a few fixed prices.",
        ("The scan stopped at #{service::MAX_CANDIDATES} sellers, so others in this window are not counted here." if scan[:truncated]),
        "",
        *lines,
        ("…and #{omitted} more." if omitted.positive?),
        "",
        "Each of these had at least #{service::MIN_PAID_SALES} paid sales in the last " \
          "#{(service::LOOKBACK_PERIOD / 1.day).round} days, at least " \
          "#{(service::CONCENTRATION_THRESHOLD * 100).round}% of them on #{service::MAX_DISTINCT_PRICES} or fewer " \
          "distinct prices of $#{service::MIN_PRICE_CENTS / 100} or more, and #{service::MAX_CATALOG_SIZE} or fewer listings.",
        "Nothing has been done to these accounts.",
      ].compact.join("\n")
    end

    def line_for(seller)
      prices = seller[:prices_cents].map { |cents| format("$%.2f", cents / 100.0) }.join(" / ")

      "• #{seller[:email]} — #{seller[:concentrated_sales]} of #{seller[:paid_sales]} paid sales " \
        "(#{(seller[:share] * 100).round(1)}%) at #{prices}, #{count_of(seller[:listings], "listing")}, " \
        "account created #{seller[:created_at]&.to_date}"
    end

    def count_of(count, noun)
      "#{count} #{noun.pluralize(count)}"
    end
end
