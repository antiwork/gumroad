# frozen_string_literal: true

# Proof that this browser already passed the CAPTCHA while saving a card, so the order that follows
# does not ask for a second one. A reCAPTCHA token is single-use, so the card setup and the order
# cannot both verify the same token (gumroad-private#6926).
#
# One pass covers a few card attempts, so a declined buyer can try another card, and one order paid
# with a card that was set up under it.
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
    write { _1.hset(key, "browser_guid", browser_guid, "purpose", purpose) }
  end

  def issued_for?(browser_guid:, purpose:)
    $redis.hmget(key, "browser_guid", "purpose") == [browser_guid, purpose]
  end

  # Counted before the card reaches Stripe, so parallel requests cannot exceed the limit.
  def spend_card_attempt(payment_method_id)
    @card_attempts = write { _1.hincrby(key, "card_attempts", 1) }
    return false if @card_attempts > MAX_CARD_ATTEMPTS

    allow_card(payment_method_id)
    true
  end

  def card_attempts_left
    [MAX_CARD_ATTEMPTS - @card_attempts.to_i, 0].max
  end

  def allow_card(payment_method_id)
    return unless payment_method_id.is_a?(String) && payment_method_id.present?

    write { _1.hset(key, card_field(payment_method_id), "1") }
  end

  # DEL returning 1 means this request is the one that spent the pass, so concurrent orders cannot share it.
  def redeem_for_order(payment_method_id)
    return false unless payment_method_id.is_a?(String) && $redis.hexists(key, card_field(payment_method_id))

    $redis.del(key) == 1
  end

  # Checkout also submits the order when the card setup failed, to record the failure. That order
  # charges nothing, so it leaves the pass alive for the buyer's next card.
  def redeem_for_failed_card
    write { _1.hincrby(key, "failed_orders", 1) } <= MAX_CARD_ATTEMPTS
  end

  private
    # Every write sets the expiry, so one that lands just after the pass expired cannot leave a permanent key.
    def write
      $redis.multi do |transaction|
        yield transaction
        transaction.expire(key, TTL.to_i)
      end.first
    end

    def key = RedisKey.checkout_recaptcha_pass(token)

    def card_field(payment_method_id) = "card:#{payment_method_id}"
end
