# frozen_string_literal: true

# Proof that this browser already passed the CAPTCHA while saving a card, so the order that follows
# does not ask for a second one. A reCAPTCHA token is single-use, so the card setup and the order
# cannot both verify the same token (gumroad-private#6926).
#
# One pass covers a few card attempts, so a declined buyer can try another card, and one order paid
# with a card that was set up under it. It expires a fixed time after the CAPTCHA, however often it is used.
class CheckoutRecaptchaPass
  FEATURE = :checkout_recaptcha_pass
  ENFORCE_FEATURE = :checkout_recaptcha_pass_enforced
  TTL = 15.minutes
  MAX_CARD_ATTEMPTS = 3
  # What the CAPTCHA was solved for. The membership page always verifies against the challenge key,
  # so its passes must not let a checkout buyer around the score key.
  CHECKOUT = "checkout"
  SUBSCRIPTION = "subscription"
  PURPOSES = [CHECKOUT, SUBSCRIPTION].freeze

  # Both scripts check the pass is still live in the same step that writes to it. A plain write that
  # lands after the pass was spent or expired would bring it back with fresh counters.
  COUNT_USE_IF_LIVE = <<~LUA
    if redis.call('EXISTS', KEYS[1]) == 0 then return 0 end
    if tonumber(redis.call('HGET', KEYS[1], ARGV[1]) or 0) >= tonumber(ARGV[2]) then return 0 end
    if ARGV[3] then redis.call('HSET', KEYS[1], ARGV[3], '1') end
    return redis.call('HINCRBY', KEYS[1], ARGV[1], 1)
  LUA
  ALLOW_CARD_IF_LIVE = <<~LUA
    if redis.call('EXISTS', KEYS[1]) == 0 then return 0 end
    redis.call('HSET', KEYS[1], ARGV[1], '1')
    return 1
  LUA
  private_constant :COUNT_USE_IF_LIVE, :ALLOW_CARD_IF_LIVE

  attr_reader :token

  class << self
    def enabled?(user) = Feature.active?(FEATURE, user)

    # Pages rendered without the feature never run the CAPTCHA early, so enforcing alone would refuse everyone.
    def enforced?(user) = enabled?(user) && Feature.active?(ENFORCE_FEATURE, user)

    # Nil when the pass cannot be stored; the order then asks for its own CAPTCHA.
    def issue(browser_guid:, purpose:)
      raise ArgumentError, "Unknown purpose: #{purpose}" unless PURPOSES.include?(purpose)
      return if browser_guid.blank?

      pass = new(SecureRandom.urlsafe_base64(32))
      pass.store(browser_guid:, purpose:)
      pass
    rescue *REDIS_TRANSPORT_ERRORS => e
      ErrorNotifier.notify(e)
      nil
    end

    def find(token, browser_guid:, purpose:)
      return if browser_guid.blank? || !token.is_a?(String) || token.blank?

      pass = new(token)
      pass if pass.issued_for?(browser_guid:, purpose:)
    rescue *REDIS_TRANSPORT_ERRORS => e
      ErrorNotifier.notify(e)
      nil
    end
  end

  def initialize(token)
    @token = token
  end

  def store(browser_guid:, purpose:)
    $redis.multi do |transaction|
      transaction.hset(key, "browser_guid", browser_guid, "purpose", purpose)
      transaction.expire(key, TTL.to_i)
    end
  end

  def issued_for?(browser_guid:, purpose:)
    $redis.hmget(key, "browser_guid", "purpose") == [browser_guid, purpose]
  end

  # Counted before the card reaches Stripe, so parallel requests cannot exceed the limit.
  def spend_card_attempt(payment_method_id)
    attempts = count_use("card_attempts", allow_card: payment_method_id)
    return false if attempts.zero?

    @card_attempts = attempts
    true
  end

  def card_attempts_left
    [MAX_CARD_ATTEMPTS - @card_attempts.to_i, 0].max
  end

  def allow_card(payment_method_id)
    card_id?(payment_method_id) && $redis.eval(ALLOW_CARD_IF_LIVE, keys: [key], argv: [card_field(payment_method_id)]) == 1
  end

  # DEL returning 1 means this request is the one that spent the pass, so concurrent orders cannot share it.
  def redeem_for_order(payment_method_id)
    card_id?(payment_method_id) && $redis.hexists(key, card_field(payment_method_id)) && spend
  end

  # Checkout also submits the order when the card setup failed, to record the failure. The pass stays
  # alive for the buyer's next card, unless the order still delivers something: free products succeed
  # whatever happened to the card.
  def redeem_for_failed_card(delivers_free_products:)
    delivers_free_products ? spend : count_use("failed_orders").positive?
  end

  private
    def spend = $redis.del(key) == 1

    # The number of uses so far, or 0 when the pass is gone or already used up.
    def count_use(counter, allow_card: nil)
      argv = [counter, MAX_CARD_ATTEMPTS]
      argv << card_field(allow_card) if card_id?(allow_card)
      $redis.eval(COUNT_USE_IF_LIVE, keys: [key], argv:)
    end

    def card_id?(payment_method_id) = payment_method_id.is_a?(String) && payment_method_id.present?

    def key = RedisKey.checkout_recaptcha_pass(token)

    def card_field(payment_method_id) = "card:#{payment_method_id}"
end
