# frozen_string_literal: true

# Reports sellers whose paid sales concentrate on a few fixed prices. The scan lives in
# Radar::SellerPriceConcentrationScanService; this job only reports and changes nothing about the
# accounts. It names a seller once and then stays quiet until Radar::PriceConcentrationReport shows
# the concentration got worse, so a daily run is a delta rather than the same list again.
class AlertOnSellersWithConcentratedPricesJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  # The alert exists to be read. High enough that a first run (nothing suppressed yet) shows the
  # whole backlog the tightened scan finds; later runs are a handful.
  MAX_REPORTED = 100

  def perform
    scan = Radar::SellerPriceConcentrationScanService.call
    sellers = scan[:sellers]

    return if sellers.empty?

    reports = Radar::PriceConcentrationReport.for_sellers(sellers)
    pending = sellers.reject { |seller| reports[seller[:seller_id]]&.suppressed?(seller) }

    return if pending.empty?

    # Send first, then remember: if queueing the alert raises, the job retries and the sellers are
    # still pending, so the report goes out. Recording before sending would mark them reported for
    # 90 days even though nobody ever saw them — the one failure a "dead sensor" fix must not have.
    InternalNotificationWorker.perform_async("risk", "Sellers whose sales concentrate on a few fixed prices", message_for(pending))
    Radar::PriceConcentrationReport.record!(pending.first(MAX_REPORTED))
  end

  private
    def message_for(sellers)
      lines = sellers.first(MAX_REPORTED).map { |seller| line_for(seller) }
      omitted = sellers.size - lines.size
      service = Radar::SellerPriceConcentrationScanService

      [
        "#{count_of(sellers.size, "seller")} sold most of their paid sales at a few fixed prices.",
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
