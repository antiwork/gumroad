# frozen_string_literal: true

class DeliverSellerPriceConcentrationReportJob
  include Sidekiq::Job
  sidekiq_options retry: 9, queue: :low, lock: :while_executing, lock_timeout: 0,
                  lock_ttl: 10.minutes.to_i, unique_across_queues: true, on_conflict: { server: :reschedule }

  SHARE_RISE_BPS = 500
  BASIS_POINTS_PER_UNIT = 10_000
  PAID_SALES_RISE = 50
  STATE_TTL = 180.days
  ACCEPTED_BATCH_KEY = "risk:price_concentration:accepted_batch"

  # Two batches with different membership can still contain the same seller.
  def self.lock_args(_args) = []

  def perform(scanned_at, batch)
    # Repair an accepted batch before any retry or overlapping scan can send its sellers again.
    flush_accepted_batch
    sellers = batch.map(&:symbolize_keys)
    return if sellers.empty?

    keys = sellers.map { |seller| state_key(seller.fetch(:seller_id)) }
    pending = sellers.zip($redis.mget(*keys)).filter_map do |seller, last|
      seller if last.nil? || worth_reporting?(seller, JSON.parse(last), scanned_at)
    end
    return if pending.empty?

    deliver_report(pending)
    remember_accepted(pending, scanned_at)
  end

  private
    def remember_accepted(sellers, scanned_at)
      receipt = {
        "scanned_at" => scanned_at, "expires_at" => STATE_TTL.from_now.to_i,
        "sellers" => sellers.map { |seller| seller.slice(:seller_id, :share, :paid_sales).stringify_keys },
      }
      write_seller_state(receipt)
    rescue *REDIS_TRANSPORT_ERRORS
      # Keep the accepted batch in the job queue's Redis until the application Redis recovers.
      Sidekiq.redis { |redis| redis.set(ACCEPTED_BATCH_KEY, receipt.to_json, ex: STATE_TTL.to_i) }
      raise
    end

    def worth_reporting?(seller, last, scanned_at)
      return false if last.fetch("scanned_at") >= scanned_at

      gain_bps = (seller.fetch(:share) * BASIS_POINTS_PER_UNIT).round - (last.fetch("share") * BASIS_POINTS_PER_UNIT).round
      gain_bps >= SHARE_RISE_BPS || seller.fetch(:paid_sales) >= last.fetch("paid_sales") + PAID_SALES_RISE
    end

    # Previous keys also included sellers omitted from the email. Only accepted emails write these keys.
    def state_key(seller_id) = "risk:price_concentration:delivered:#{seller_id}"

    def flush_accepted_batch
      payload = Sidekiq.redis { |redis| redis.get(ACCEPTED_BATCH_KEY) }
      return unless payload

      write_seller_state(JSON.parse(payload))
      Sidekiq.redis { |redis| redis.del(ACCEPTED_BATCH_KEY) }
    end

    def write_seller_state(receipt)
      $redis.multi do |transaction|
        receipt.fetch("sellers").each do |seller|
          state = seller.slice("share", "paid_sales").merge("scanned_at" => receipt.fetch("scanned_at"))
          transaction.set(state_key(seller.fetch("seller_id")), state.to_json, exat: receipt.fetch("expires_at"))
        end
      end
    end

    def deliver_report(sellers)
      mail = InternalNotificationMailer.notify(room_name: "risk", sender: "Sellers whose sales concentrate on a few fixed prices", message_text: message_for(sellers))
      mail.raise_delivery_errors = true
      result = mail.deliver_now

      # Action Mailer returns the exception when RescueSmtpErrors handles a provider rejection.
      raise result if result.is_a?(StandardError)
      raise "Risk notification was not delivered" unless result.is_a?(Mail::Message) && result.perform_deliveries
    end

    def message_for(sellers)
      service = Radar::SellerPriceConcentrationScanService

      [
        "#{count_of(sellers.size, "seller")} sold most of their paid sales at a few fixed prices.",
        "",
        *sellers.map { |seller| line_for(seller) },
        "",
        "Each of these had at least #{service::MIN_PAID_SALES} paid sales in the last " \
          "#{(service::LOOKBACK_PERIOD / 1.day).round} days, at least " \
          "#{(service::CONCENTRATION_THRESHOLD * 100).round}% of them on #{service::MAX_DISTINCT_PRICES} or fewer " \
          "distinct prices of $#{service::MIN_PRICE_CENTS / 100} or more, and #{service::MAX_CATALOG_SIZE} or fewer listings.",
        "Nothing has been done to these accounts.",
      ].join("\n")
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
