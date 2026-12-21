# frozen_string_literal: true

# The buyer's per-purchase IP limit does not stop a seller from resending one receipt for
# each of thousands of old sales. Count seller-initiated resends across the catalog.
class ReceiptResendThrottle
  LIMIT = 30
  WINDOW = 24.hours

  class Exceeded < StandardError
    attr_reader :retry_after

    def initialize(retry_after)
      @retry_after = retry_after
      hours, minutes = [(retry_after / 60.0).ceil, 1].max.divmod(60)
      wait = []
      wait << "#{hours} hour#{'s' unless hours == 1}" if hours.positive?
      wait << "#{minutes} minute#{'s' unless minutes == 1}" if minutes.positive?
      super("Receipt resend limit reached. Try again in #{wait.join(' and ')}.")
    end
  end

  OPEN_WINDOW = <<~LUA
    local now = tonumber(ARGV[1])
    local window = tonumber(ARGV[2])
    redis.call('ZREMRANGEBYSCORE', KEYS[1], '-inf', now - window)
    if redis.call('ZCARD', KEYS[1]) >= tonumber(ARGV[3]) then
      local oldest = tonumber(redis.call('ZRANGE', KEYS[1], 0, 0, 'WITHSCORES')[2])
      return {0, math.max(1, math.ceil(oldest + window - now))}
    end
    redis.call('ZADD', KEYS[1], now, ARGV[4])
    redis.call('EXPIRE', KEYS[1], window)
    return {1, 0}
  LUA

  def self.check!(seller_id)
    token = SecureRandom.uuid
    allowed, retry_after = $redis.eval(
      OPEN_WINDOW,
      keys: [RedisKey.receipt_resend_seller_window(seller_id)],
      argv: [Time.current.to_f, WINDOW.to_i, LIMIT, token]
    )
    raise Exceeded.new(retry_after.to_i) unless allowed.to_i == 1

    token
  rescue *REDIS_TRANSPORT_ERRORS => e
    # The cap guards against abuse; the receipt queue is a separate Redis. When the cache
    # Redis is down, send the receipt uncounted rather than fail the seller's request.
    Rails.logger.warn("Receipt resend cap skipped for seller #{seller_id}: #{e.class}")
    nil
  end

  def self.with_slot(seller_id)
    token = check!(seller_id)
    yield
  rescue StandardError
    if token
      begin
        $redis.zrem(RedisKey.receipt_resend_seller_window(seller_id), token)
      rescue StandardError => release_error
        Rails.logger.warn("Receipt resend slot release failed: #{release_error.class}")
      end
    end
    raise
  end
end
