# frozen_string_literal: true

# Emails Australian sellers whose SERR record is missing a mandatory field, asking them to complete
# their payment settings so the next lodgment can include them.
#
# It walks the reportable sellers of every half-year period from the one that holds `since` up to
# the current one, using the same records and the same checks as Serr::Lodgment, so a seller is
# asked for exactly the fields that would leave them out of a lodgment. A seller who sold in
# several of those periods gets one email per run.
#
# Only sellers in Australia are asked. A period before July 2025 also reports foreign sellers for
# their sales to buyers in Australia; they are not based in Australia, so this email is not for them.
#
# Building a seller's record takes a few hundred milliseconds, so each job handles one chunk of a
# period and enqueues the next chunk with its cursor.
#
# The yearly schedule runs it with no arguments, which looks back one year. To ask sellers of
# earlier periods, run it with an earlier date:
#
#   Serr::SendMissingInfoRemindersJob.perform_async("2024-07-01")
class Serr::SendMissingInfoRemindersJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  CHUNK_SIZE = 500
  LOOKBACK = 1.year
  # Fields a seller cannot add in their settings, or that do not need asking for.
  NOT_ASKED = ["email", "transactions"].freeze
  SENT_KEY_TTL = 60.days

  def perform(since = nil, period_start = nil, after_user_id = nil, run_id = nil)
    # The first job of a run has no run id yet. Its jid is the same on every Sidekiq retry, so a
    # first chunk that fails partway does not email the sellers it already reached a second time.
    run_id ||= jid || SecureRandom.hex(8)
    period_start = period_start.present? ? Date.parse(period_start) : self.class.half_year_start(since.present? ? Date.parse(since) : LOOKBACK.ago.to_date)
    return if period_start > self.class.half_year_start(Date.current)

    records = Serr::SellerRecords.new(period_start:, aud_per_usd_by_quarter: placeholder_rates(period_start), residents_only: true)
    builder = Serr::ReportBuilder.new(platform: nil, period_start:, period_end: period_start.advance(months: 6) - 1.day)

    finished = records.each(after_user_id:, max_sellers: CHUNK_SIZE) do |seller|
      missing = builder.missing_fields(seller) - NOT_ASKED
      next if missing.empty?

      user_id = User.find_by_external_id!(seller.id).id
      next unless $redis.set(sent_key(run_id, user_id), "1", nx: true, ex: SENT_KEY_TTL.to_i)

      ContactingCreatorMailer.serr_missing_info(user_id, missing).deliver_later(queue: "low")
    end

    if finished
      self.class.perform_async(since, period_start.advance(months: 6).iso8601, nil, run_id)
    else
      self.class.perform_async(since, period_start.iso8601, records.last_user_id, run_id)
    end
  end

  def self.half_year_start(date)
    Date.new(date.year, date.month <= 6 ? 1 : 7, 1)
  end

  private
    # The amounts are not used here, only which fields are missing, so any rate will do.
    def placeholder_rates(period_start)
      [0, 3].to_h { |offset| [period_start.advance(months: offset), 1] }
    end

    def sent_key(run_id, user_id)
      "serr_missing_info_reminder:#{run_id}:#{user_id}"
    end
end
