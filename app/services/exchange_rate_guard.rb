# frozen_string_literal: true

# Every exchange rate from CURRENCY_SOURCE passes through here before it is stored, because
# listed prices are converted to US dollars with it. The source can be wrong for one currency.
#
# A currency that Stripe converts for us is compared with Stripe's own rate. For the others the
# last stored rate is the only thing to compare with.
class ExchangeRateGuard
  extend CurrencyHelper

  class RateRefused < StandardError; end

  MAX_DISTANCE_FROM_STRIPE = BigDecimal("0.05")
  # Stripe's stored rate includes its conversion fee, which puts it this far from the market rate.
  STRIPE_CONVERSION_FEE = BigDecimal("0.012")

  MAX_JUMP = BigDecimal("0.10")
  # A currency without a Stripe rate can really lose this much at once, so a jump is believed
  # after the source has repeated it for this long.
  JUMP_CONFIRMATION_PERIOD = 1.day

  class << self
    # Stores `new_rate`, or the best rate we can trust in its place, and returns what is stored.
    # Rates are units of the currency for one US dollar. Returns nil when there is no usable rate.
    def store(currency, new_rate)
      currency = currency.to_s.upcase
      current = currency_namespace.get(currency)
      expected = stripe_rate(currency)
      accepted = expected ? checked_against_stripe(currency, new_rate, current, expected) : checked_against_last(currency, new_rate, current)

      currency_namespace.set(currency, accepted.to_s) if accepted.present? && accepted.to_s != current
      accepted
    end

    private
      def checked_against_stripe(currency, new_rate, current, expected)
        currency_namespace.del(jump_key(currency))
        return new_rate if near?(new_rate, expected, MAX_DISTANCE_FROM_STRIPE)

        kept = near?(current, expected, MAX_DISTANCE_FROM_STRIPE) ? current : expected.round(6).to_s("F")
        report(currency, new_rate:, current:, kept:, stripe_rate: expected.to_s("F"))
        kept
      end

      def checked_against_last(currency, new_rate, current)
        return (new_rate if positive(new_rate)) if positive(current).nil?

        if near?(new_rate, current, MAX_JUMP) || jump_confirmed?(currency, new_rate)
          currency_namespace.del(jump_key(currency))
          return new_rate
        end

        report(currency, new_rate:, current:, kept: current)
        current
      end

      # Remembers the first rate of a jump and when it came. A source that moves away from that
      # rate has not repeated it, so the wait starts again.
      def jump_confirmed?(currency, new_rate)
        return false if positive(new_rate).nil?

        first_rate, first_seen_at = currency_namespace.get(jump_key(currency)).to_s.split("|")
        return Time.current.to_i - first_seen_at.to_i >= JUMP_CONFIRMATION_PERIOD.to_i if near?(new_rate, first_rate, MAX_JUMP)

        currency_namespace.set(jump_key(currency), "#{new_rate}|#{Time.current.to_i}", ex: (JUMP_CONFIRMATION_PERIOD * 2).to_i)
        false
      end

      def near?(rate, reference, limit)
        rate = positive(rate)
        reference = positive(reference)
        rate.present? && reference.present? && (rate / reference - 1).abs <= limit
      end

      def positive(rate)
        value = BigDecimal(rate.to_s, exception: false)
        value if value&.finite? && value.positive?
      end

      # Stripe quotes US dollars for one unit of the currency.
      def stripe_rate(currency)
        stored = Checkout::PagePrice.stored_rate(currency.downcase)
        (1 - STRIPE_CONVERSION_FEE) / stored if stored
      end

      def jump_key(currency)
        "unconfirmed_jump:#{currency}"
      end

      # The message has no rate in it, so Sentry keeps one issue for each currency.
      def report(currency, **rates)
        ErrorNotifier.notify(RateRefused.new("Refused the new #{currency} exchange rate"), currency:, **rates.transform_values(&:to_s))
      end
  end
end
