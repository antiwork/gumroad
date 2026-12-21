# frozen_string_literal: true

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

  RESERVE = <<~LUA
    if redis.call('SCARD', KEYS[1]) >= tonumber(ARGV[2]) then
      return math.max(1, redis.call('TTL', KEYS[1]))
    end
    redis.call('SADD', KEYS[1], ARGV[3])
    if redis.call('SCARD', KEYS[1]) == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
    return 0
  LUA

  def self.with_slot(purchase_id, actor:)
    key = "receipt_resend:purchase:#{purchase_id}:#{actor}"
    token = SecureRandom.uuid
    ttl = $redis.eval(RESERVE, keys: [key], argv: [WINDOW.to_i, LIMIT, token])
    raise Exceeded.new(ttl) unless ttl.zero?

    begin
      sent = yield
    ensure
      # A slow failed request must never release a slot from a newer window.
      release(key, token, purchase_id) unless sent
    end
  end

  def self.release(key, token, purchase_id)
    $redis.srem(key, token)
  rescue *REDIS_TRANSPORT_ERRORS => e
    ErrorNotifier.notify(e, purchase_id:)
  end
  private_class_method :release
end
