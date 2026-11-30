# frozen_string_literal: true

# Reports sellers taking real money on listings with nothing to deliver. The scan lives in
# Radar::SellerZeroFileSalesScanService; this job only reports and changes nothing about the accounts.
class AlertOnSellersWithZeroFileSalesJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  MAX_REPORTED = 25

  def perform
    scan = Radar::SellerZeroFileSalesScanService.call

    return if scan[:sellers].empty?

    InternalNotificationWorker.perform_async("risk", "Sellers taking sales on listings with no files", message_for(scan))
  end

  private
    def message_for(scan)
      sellers = scan[:sellers]
      lines = sellers.first(MAX_REPORTED).map { |seller| line_for(seller) }
      omitted = sellers.size - lines.size
      service = Radar::SellerZeroFileSalesScanService

      [
        "#{count_of(sellers.size, "seller")} sold on listings that deliver no files or content.",
        "",
        *lines,
        (omitted.positive? ? "…and #{omitted} more." : nil),
        "",
        "Each of these had at least #{service::MIN_PAID_SALES} paid sales in the last " \
          "#{(service::LOOKBACK_PERIOD / 1.day).round} days on listings of $#{service::MIN_PRICE_CENTS / 100} or more " \
          "with no files, no rich content, no license key and no shipment (memberships, calls, coffee and commissions excluded).",
        "Nothing has been done to these accounts.",
      ].compact.join("\n")
    end

    def line_for(seller)
      "• #{seller[:email]} — #{seller[:paid_sales]} paid sales on #{count_of(seller[:listings], "listing")}, " \
        "account created #{seller[:created_at]&.to_date}"
    end

    def count_of(count, noun)
      "#{count} #{noun.pluralize(count)}"
    end
end
