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
# `included` and `rejected` mean what they mean in Serr::Lodgment#write: sellers that would go into
# the lodgment, and sellers left out of it.
#
# The directory holds seller ids and missing field names — no names, emails or bank details. It
# must be one that every job of the run can reach: a job that lands on a container without the
# earlier files starts again at the first seller.
class Serr::DryRun
  STATE_FILE = "state.json"
  REJECTED_CSV_NAME = "rejected_sellers.csv"
  LOCK_FILE = "lock"

  def initialize(period_start:, aud_per_usd_by_quarter:, platform:)
    @period_start = period_start
    @aud_per_usd_by_quarter = aud_per_usd_by_quarter
    @builder = Serr::ReportBuilder.new(platform:, period_start:, period_end: period_start.advance(months: 6) - 1.day)
  end

  def run(directory, max_sellers:)
    dir = Pathname.new(directory)
    dir.mkpath
    # Two jobs on one directory would read the same cursor and write the same sellers twice.
    File.open(dir.join(LOCK_FILE), File::RDWR | File::CREAT) do |lock|
      raise ArgumentError, "Another dry run is writing to #{dir}" unless lock.flock(File::LOCK_EX | File::LOCK_NB)

      run_chunk(dir, max_sellers:)
    end
  end

  private
    def run_chunk(dir, max_sellers:)
      state = load_state(dir)
      csv_path = dir.join(REJECTED_CSV_NAME)
      # A chunk killed part-way leaves rows the state never counted. Cut the file back to where the
      # last finished chunk left it, so the rerun of that chunk does not write them twice.
      File.truncate(csv_path, state["csv_bytes"]) if csv_path.exist?

      records = Serr::SellerRecords.new(period_start: @period_start, aud_per_usd_by_quarter: @aud_per_usd_by_quarter)
      finished = true

      CSV.open(csv_path, "a") do |csv|
        csv << ["Seller ID", "Missing"] if state["csv_bytes"].zero?

        finished = records.each(after_user_id: state["cursor"].zero? ? nil : state["cursor"],
                                max_sellers:) do |seller|
          reasons = @builder.missing_fields(seller)
          if reasons.empty?
            state["included"] += 1
            next
          end

          state["rejected"] += 1
          reasons.each { |reason| state["rejection_reasons"][reason] = state["rejection_reasons"].fetch(reason, 0) + 1 }
          csv << [seller.id, reasons.join("; ")]
        end
      end

      state["cursor"] = records.last_user_id if records.last_user_id
      state["csv_bytes"] = csv_path.size
      state["done"] = finished
      save_state(dir, state)

      { done: finished, cursor: state["cursor"], included: state["included"], rejected: state["rejected"],
        rejection_reasons: state["rejection_reasons"] }
    end

    def load_state(dir)
      path = dir.join(STATE_FILE)
      csv_path = dir.join(REJECTED_CSV_NAME)
      unless path.exist?
        # Serr::Lodgment#write uses the same file name; never cut back a file this run did not start.
        raise ArgumentError, "#{csv_path} exists without a #{STATE_FILE}" if csv_path.exist?

        state = { "period_start" => @period_start.iso8601, "cursor" => 0, "csv_bytes" => 0, "included" => 0,
                  "rejected" => 0, "rejection_reasons" => {}, "done" => false }
        # Saved before the first row, so a first chunk that is killed leaves a directory the rerun accepts.
        save_state(dir, state)
        return state
      end

      state = JSON.parse(path.read)
      if state["period_start"] != @period_start.iso8601
        raise ArgumentError, "#{dir} holds a dry run for the period starting #{state["period_start"]}"
      end
      if (csv_path.exist? ? csv_path.size : 0) < state["csv_bytes"]
        raise ArgumentError, "#{csv_path} is shorter than #{STATE_FILE} recorded; rows of a finished chunk are lost"
      end
      state
    end

    # Renamed into place, so a job killed mid-write leaves the previous state rather than half a file.
    def save_state(dir, state)
      temporary = dir.join("#{STATE_FILE}.tmp")
      File.write(temporary, JSON.pretty_generate(state))
      File.rename(temporary, dir.join(STATE_FILE))
    end
end
