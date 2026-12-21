# frozen_string_literal: true

# Bound buyer and seller resends of one receipt across IPs and sessions. Only authorized
# requests reach this counter; a stranger with a purchase ID cannot spend the buyer's budget.
class PurchaseReceiptResendThrottle
  LIMIT = 5
  WINDOW = 24.hours

  class Exceeded < StandardError
    attr_reader :retry_after

    def initialize(retry_after)
      @retry_after = retry_after
      super("Receipt resend limit reached")
    end
  end

  RESERVE_WINDOW = <<~LUA
    local count = tonumber(redis.call('GET', KEYS[1]) or '0')
    if count >= tonumber(ARGV[2]) then return {0, redis.call('TTL', KEYS[1])} end
    count = redis.call('INCR', KEYS[1])
    if count == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
    return {1, redis.call('TTL', KEYS[1])}
  LUA

  def self.check!(purchase_id)
    allowed, ttl = $redis.eval(
      RESERVE_WINDOW,
      keys: ["receipt_resend:purchase:#{purchase_id}"],
      argv: [WINDOW.to_i, LIMIT],
    )
    raise Exceeded.new([ttl.to_i, 1].max) unless allowed.to_i == 1
  end
end
