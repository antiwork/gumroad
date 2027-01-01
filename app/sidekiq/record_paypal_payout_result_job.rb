# frozen_string_literal: true

class RecordPaypalPayoutResultJob
  include Sidekiq::Job
  sidekiq_options queue: :default, retry: 15

  # PayPal can report payouts out of order. Keep the latest payment ID even after
  # recovery so a delayed failure cannot block offers again.
  RECORD_RESULT = <<~LUA
    local current = tonumber(redis.call("HGET", KEYS[1], "payment_id") or "0")
    if current >= tonumber(ARGV[1]) then return 0 end
    redis.call("HSET", KEYS[1], "payment_id", ARGV[1], "result", ARGV[2])
    return redis.call("EXPIRE", KEYS[1], ARGV[3])
  LUA
  private_constant :RECORD_RESULT

  def self.record(payment_id, result)
    expires_at = 1.day.from_now.to_i
    new.perform(payment_id, result, expires_at)
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e)
    # Sidekiq uses a separate Redis server. Retry only the status write.
    begin
      perform_async(payment_id, result, expires_at)
    rescue => enqueue_error
      ErrorNotifier.notify(enqueue_error)
    end
  end

  def perform(payment_id, result, expires_at)
    ttl = expires_at - Time.current.to_i
    return if ttl <= 0

    $redis.eval(RECORD_RESULT, keys: [RedisKey.paypal_payout_balance_short], argv: [payment_id, result, ttl])
  end
end
