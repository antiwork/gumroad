# frozen_string_literal: true

# Reports sellers whose orders pad a single priced item with free ones. The scan lives in
# Radar::SellerZeroPricePaddingScanService; this job only reports and changes nothing about the accounts.
class AlertOnSellersWithZeroPricePaddingJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  MAX_REPORTED = 25

  def perform
    scan = Radar::SellerZeroPricePaddingScanService.call

    return if scan[:sellers].empty?

    InternalNotificationWorker.perform_async("risk", "Sellers padding orders with free items", message_for(scan))
  end

  private
    def message_for(scan)
      sellers = scan[:sellers]
      lines = sellers.first(MAX_REPORTED).map { |seller| line_for(seller) }
      omitted = sellers.size - lines.size
      service = Radar::SellerZeroPricePaddingScanService

      [
        "#{sellers.size} #{"seller".pluralize(sellers.size)} had repeated orders with free items beside one priced item.",
        "",
        *lines,
        ("…and #{omitted} more." if omitted.positive?),
        "",
        "Each of these had at least #{service::MIN_PADDED_ORDERS} orders in the last " \
          "#{(service::LOOKBACK_PERIOD / 1.day).round} days with #{service::MIN_FREE_ITEMS} or more free items " \
          "and exactly one item of $#{service::MIN_PRICED_ITEM_CENTS / 100} or more. Bundle contents are not counted.",
        "Nothing has been done to these accounts.",
      ].compact.join("\n")
    end

    def line_for(seller)
      prices = seller[:priced_cents].uniq.first(5).map { |cents| format("$%.2f", cents / 100.0) }.join(" / ")

      "• #{seller[:email]} — #{seller[:padded_orders]} padded orders, priced item #{prices}, " \
        "account created #{seller[:created_at]&.to_date}"
    end
end
