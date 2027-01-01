# frozen_string_literal: true

class RecordPaypalPayoutResultJob
  include Sidekiq::Job
  sidekiq_options queue: :default, retry: 15

  # PayPal can report payouts out of order. Keep the latest payment ID even after
  # recovery so a delayed failure cannot block offers again.
  RECORD_RESULT = <<~LUA
    local current = tonumber(redis.call("HGET", KEYS[1], "payment_id") or "0")
    if current >= tonumber(ARGV[1]) then return 0 end
    return redis.call("HSET", KEYS[1], "payment_id", ARGV[1], "blocked_until", ARGV[2])
  LUA
  private_constant :RECORD_RESULT

  def self.record(payment_id, result)
    expires_at = 1.day.from_now.to_i
    new.perform(payment_id, result, expires_at)
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e)
    # Redis can still serve stale reads while it refuses writes.
    begin
      Rails.cache.write(RedisKey.paypal_payout_balance_short, payment_id, expires_in: 1.day) if result == "short"
    rescue => cache_error
      ErrorNotifier.notify(cache_error)
    end
    retry_status_write(payment_id, result, expires_at)
  end

  # Sidekiq uses a separate Redis server. Never retry the payout itself.
  def self.retry_status_write(payment_id, result, expires_at)
    perform_async(payment_id, result, expires_at)
  rescue => e
    ErrorNotifier.notify(e)
  end

  def perform(payment_id, result, expires_at)
    blocked_until = result == "short" ? expires_at : 0
    $redis.eval(RECORD_RESULT, keys: [RedisKey.paypal_payout_balance_short], argv: [payment_id, blocked_until])
  end
end
