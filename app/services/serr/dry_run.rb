# frozen_string_literal: true

# Counts, for one SERR reporting period, which sellers would be left out of the lodgment and why,
# in chunks that each fit a production console's one-hour job.
#
# Building one seller's record costs a few hundred milliseconds, so a period's worth of sellers is
# hours of work and no single `Serr::Lodgment#write` call can produce it. This walks the sellers a
# chunk at a time, resuming after the last candidate id it examined, and APPENDS to the files in
# the directory it is given: run it again and again until #run says it is done.
#
#   dry_run = Serr::DryRun.new(period_start:, aud_per_usd_by_quarter:, platform:)
#   dry_run.run(Rails.root.join("tmp/serr-dry-run-2024-07-01"), max_sellers: 4_000)
#
#   { done: false, cursor: 123456, included: 3_900, rejected: 512, rejection_reasons: {...} }
#
# The directory holds seller ids and missing field names — no names, emails or bank details.
class Serr::DryRun
  STATE_FILE = "state.json"

  def initialize(period_start:, aud_per_usd_by_quarter:, platform:)
    @period_start = period_start
    @aud_per_usd_by_quarter = aud_per_usd_by_quarter
    @builder = Serr::ReportBuilder.new(platform:, period_start:, period_end: period_start.advance(months: 6) - 1.day)
  end

  def run(directory, max_sellers:)
    dir = Pathname.new(directory)
    dir.mkpath
    state = load_state(dir)

    records = Serr::SellerRecords.new(period_start: @period_start, aud_per_usd_by_quarter: @aud_per_usd_by_quarter)
    finished = true

    CSV.open(dir.join("rejected_sellers.csv"), "a") do |csv|
      csv << ["Seller ID", "Missing"] if state["cursor"].zero?

      finished = records.each(after_user_id: state["cursor"].zero? ? nil : state["cursor"],
                              max_sellers:) do |seller|
        state["included"] += 1
        reasons = @builder.missing_fields(seller)
        next if reasons.empty?

        state["rejected"] += 1
        reasons.each { |reason| state["rejection_reasons"][reason] = state["rejection_reasons"].fetch(reason, 0) + 1 }
        csv << [seller.id, reasons.join("; ")]
      end
    end

    state["cursor"] = records.last_user_id if records.last_user_id
    state["done"] = finished
    File.write(dir.join(STATE_FILE), JSON.pretty_generate(state))

    { done: finished, cursor: state["cursor"], included: state["included"], rejected: state["rejected"],
      rejection_reasons: state["rejection_reasons"] }
  end

  private
    def load_state(dir)
      path = dir.join(STATE_FILE)
      return { "cursor" => 0, "included" => 0, "rejected" => 0, "rejection_reasons" => {}, "done" => false } unless path.exist?

      JSON.parse(path.read)
    end
end
