# frozen_string_literal: true

# Reports sellers who crossed a lifetime-sales milestone without a fresh review. The scan lives in
# Radar::SellerSalesMilestoneScanService; this job only reports and changes nothing about the accounts.
class AlertOnSellersCrossingSalesMilestonesJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  MAX_REPORTED = 25

  def perform
    scan = Radar::SellerSalesMilestoneScanService.call

    return if scan[:sellers].empty?

    InternalNotificationWorker.perform_async("risk", "Sellers due a sales-milestone re-review", message_for(scan))
  end

  private
    def message_for(scan)
      sellers = scan[:sellers]
      lines = sellers.first(MAX_REPORTED).map { |seller| line_for(seller) }
      omitted = sellers.size - lines.size
      milestones = Radar::SellerSalesMilestoneScanService::MILESTONES.map { |m| m.to_s.reverse.scan(/\d{1,3}/).join(",").reverse }

      [
        "#{count_of(sellers.size, "seller")} crossed a lifetime-sales milestone without a review since the previous one.",
        "",
        *lines,
        (omitted.positive? ? "…and #{omitted} more." : nil),
        "",
        "Milestones are #{milestones.to_sentence} successful sales, counted when the milestone sale landed in the last " \
          "#{(Radar::SellerSalesMilestoneScanService::CROSSING_WINDOW / 1.day).round} days.",
        "Nothing has been done to these accounts.",
      ].compact.join("\n")
    end

    def line_for(seller)
      reviewed = seller[:last_reviewed_at] ? "last risk decision #{seller[:last_reviewed_at].to_date}" : "never reviewed"

      "• #{seller[:email]} — #{count_of(seller[:milestone], "sale")} crossed (#{seller[:lifetime_sales]} lifetime, " \
        "#{seller[:recent_sales]} in the last #{(Radar::SellerSalesMilestoneScanService::RAMP_WINDOW / 1.day).round} days, " \
        "#{format("$%.2f", seller[:lifetime_gross_cents] / 100.0)} gross), #{reviewed}, account created #{seller[:created_at]&.to_date}"
    end

    def count_of(count, noun)
      "#{count} #{noun.pluralize(count)}"
    end
end
