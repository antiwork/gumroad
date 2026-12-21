# frozen_string_literal: true

# The per-purchase IP limit does not stop a seller from resending one receipt for each of
# thousands of old sales. Count across the seller's entire catalog before queueing the email.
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
      super("We can't resend this receipt right now. Try again in #{wait.join(' and ')}.")
    end
  end

  OPEN_WINDOW = <<~LUA
    local count = redis.call('INCR', KEYS[1])
    if count == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
    return {count, redis.call('TTL', KEYS[1])}
  LUA

  def self.check!(seller_id)
    count, ttl = $redis.eval(OPEN_WINDOW, keys: [RedisKey.receipt_resend_seller_window(seller_id)], argv: [WINDOW.to_i])
    raise Exceeded.new([ttl.to_i, 0].max) if count.to_i > LIMIT
  end
end
