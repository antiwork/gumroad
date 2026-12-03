# frozen_string_literal: true

# Reports sellers whose paid sales concentrate on a few fixed prices. The scan lives in
# Radar::SellerPriceConcentrationScanService; this job only reports and changes nothing about the accounts.
class AlertOnSellersWithConcentratedPricesJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  MAX_REPORTED = 25
  # The daily delta is the point of this report: a seller is reported once, and again only when the
  # concentration got worse, so the same accounts do not headline the room every morning.
  SHARE_RISE = 0.05
  PAID_SALES_RISE = 50
  STATE_TTL = 180.days

  def perform
    scan = Radar::SellerPriceConcentrationScanService.call
    sellers = new_or_worse(scan[:sellers])

    return if sellers.empty?

    remember(sellers)
    InternalNotificationWorker.perform_async("risk", "Sellers whose sales concentrate on a few fixed prices", message_for(sellers))
  end

  private
    def new_or_worse(sellers)
      sellers.select { |seller| worth_reporting?(seller, last_report(seller[:seller_id])) }
    end

    def worth_reporting?(seller, last)
      return true if last.nil?

      seller[:share].to_f >= last["share"].to_f + SHARE_RISE ||
        seller[:paid_sales].to_i >= last["paid_sales"].to_i + PAID_SALES_RISE
    end

    def last_report(seller_id)
      report = $redis.get(state_key(seller_id))
      report ? JSON.parse(report) : nil
    rescue *REDIS_TRANSPORT_ERRORS, JSON::ParserError
      nil
    end

    def remember(sellers)
      sellers.each do |seller|
        $redis.set(state_key(seller[:seller_id]),
                   { share: seller[:share], paid_sales: seller[:paid_sales] }.to_json, ex: STATE_TTL.to_i)
      end
    rescue *REDIS_TRANSPORT_ERRORS => e
      Rails.logger.warn("AlertOnSellersWithConcentratedPricesJob: could not record the reported sellers (#{e.class})")
    end

    def state_key(seller_id)
      "alert_on_sellers_with_concentrated_prices:#{seller_id}"
    end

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
