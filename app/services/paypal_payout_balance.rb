# frozen_string_literal: true

class PaypalPayoutBalance
  RESULT_FIELDS = %w[payment_id blocked_until].freeze

  # PayPal can report payouts out of order. Keep the latest payment ID even after
  # recovery so a delayed failure cannot block offers again.
  RECORD_RESULT = <<~LUA
    local current = tonumber(redis.call("HGET", KEYS[1], "payment_id") or "0")
    if current >= tonumber(ARGV[1]) then return 0 end
    return redis.call("HSET", KEYS[1], "payment_id", ARGV[1], "blocked_until", ARGV[2])
  LUA
  private_constant :RECORD_RESULT

  def self.record(payment_id, result)
    blocked_until = result == "short" ? 1.day.from_now.to_i : 0
    key = RedisKey.paypal_payout_balance_short
    $redis.eval(RECORD_RESULT, keys: [key], argv: [payment_id, blocked_until])
  rescue *REDIS_TRANSPORT_ERRORS => e
    ErrorNotifier.notify(e)

    # The application Redis can serve stale reads while it refuses writes.
    # Save the result on Sidekiq's separate Redis without resending the payout.
    begin
      Sidekiq.redis { |redis| redis.call("EVAL", RECORD_RESULT, 1, key, payment_id, blocked_until) }
    rescue => fallback_error
      ErrorNotifier.notify(fallback_error)
      PaypalPayoutFallback.record(payment_id, blocked_until)
    end
  end

  def self.early_payouts_blocked?
    key = RedisKey.paypal_payout_balance_short
    primary = $redis.hmget(key, *RESULT_FIELDS)
    fallback = Sidekiq.redis { |redis| redis.call("HMGET", key, *RESULT_FIELDS) }
    results = [primary, fallback, PaypalPayoutFallback.latest].compact
    _, blocked_until = results.max_by { |id, _| id.to_i }
    blocked_until.to_i > Time.current.to_i
  rescue *REDIS_TRANSPORT_ERRORS, ConnectionPool::TimeoutError, ActiveRecord::ActiveRecordError => e
    ErrorNotifier.notify(e)
    true
  end
end
