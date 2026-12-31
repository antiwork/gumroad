# frozen_string_literal: true

# Turns a converted price into one that looks set by hand: €9 instead of €8,53, ₹899 instead
# of ₹897,99, ¥1,500 instead of ¥1,483.
#
# It tries round steps from the widest (…, 100, 50, 10, 5, 1) to the narrowest (0.50, 0.10) and
# takes the first that has a price close enough. A seller who listed a "just below" price
# ($9.99, $49) gets one here too when a near one exists.
#
# Checkout::PagePrice calls this for the product page, the cart and the charge.
# utils/buyerLocalPricing.ts is the browser's copy, driven by .rules_for. Whole numbers only,
# so both give the same cent. spec/fixtures/buyer_local_pricing.json holds the shared cases.
class Checkout::CleanPrice
  # How far a step wider than one unit may move the price. It is small because these steps move
  # a high price by whole units, and Gumroad pays for each one the price goes down.
  WIDE_STEP_MAX_PER_THOUSAND = 15

  # From this many units a price ends in 9, not in .99.
  WHOLE_PRICE_FROM_UNITS = 100

  # `max_down_per_thousand` is what Gumroad's fee can pay for.
  def self.rules_for(currency, max_down_per_thousand:)
    currency = currency.to_s.downcase
    zero_decimal = StripeChargeProcessor::ZERO_DECIMAL_CURRENCIES.include?(currency)
    percent_caps = Checkout::PresentmentRounding::PERCENT_CAPS
    percent_caps = [{ below_minor: nil, max_percent: Checkout::PresentmentRounding::ZERO_DECIMAL_MAX_PERCENT }] if zero_decimal

    {
      percent_caps:,
      wide_step_max_per_thousand: WIDE_STEP_MAX_PER_THOUSAND,
      whole_price_from_units: WHOLE_PRICE_FROM_UNITS,
      max_down_per_thousand:,
    }
  end

  def self.call(exact_cents:, listed_cents:, unit:, whole_units:, rules:)
    new(exact_cents:, listed_cents:, unit:, whole_units:, rules:).call
  end

  # `unit` is the number of charge units in one unit of the currency: 100 for the euro, 1 for the yen.
  def initialize(exact_cents:, listed_cents:, unit:, whole_units:, rules:)
    @exact_cents = exact_cents
    @listed_cents = listed_cents
    @unit = unit
    @whole_only = whole_units || unit == 1
    @rules = rules
  end

  def call
    # Below one unit a round price would be too far away, or under what Stripe can charge.
    return exact_cents if exact_cents < unit || !listed_cents.positive?

    steps.each do |step|
      price = nearest_price(step)
      return price if price
    end
    exact_cents
  end

  private
    attr_reader :exact_cents, :listed_cents, :unit, :whole_only, :rules

    def steps
      wide = []
      step = unit
      while step * 5 <= exact_cents
        wide.unshift(step * 5)
        step *= 10
        wide.unshift(step) if step <= exact_cents
      end
      wide + (whole_only ? [unit] : [unit, unit / 2, unit / 10])
    end

    # A tie goes to the lower price.
    def nearest_price(step)
      slot = exact_cents / step
      (slot..(slot + 2))
        .map { |index| index * step - offset_for(index * step, step) }
        .select { |price| price.positive? && allowed?(price, step) }
        .min_by { |price| [(price - exact_cents).abs, price] }
    end

    def allowed?(price, step)
      move = (price - exact_cents).abs
      return false if price < exact_cents && move > exact_cents * rules[:max_down_per_thousand] / 1000

      move * 1000 <= exact_cents * max_per_thousand(step)
    end

    def max_per_thousand(step)
      return rules[:wide_step_max_per_thousand] if step > unit

      rules[:percent_caps].find { |cap| cap[:below_minor].nil? || exact_cents < cap[:below_minor] }[:max_percent] * 10
    end

    # How far below the round number the price sits: 0.01 for €8,99, 1 for ₹899, 1,000 for Rp159,000.
    # The round number decides, not the exact amount, so two near amounts get the same ending.
    def offset_for(round_number, step)
      return 0 unless listed_just_below_cents? || listed_just_below_units?
      return 1 if listed_just_below_cents? && !whole_only && round_number <= rules[:whole_price_from_units] * unit

      offset = unit
      if round_number > unit * 10_000
        offset *= 10 while offset * 1000 < round_number
      end
      step >= offset * 10 ? offset : 0
    end

    # $9.99, $9.95, ¥1,490
    def listed_just_below_cents?
      listed_cents % 100 >= 90
    end

    # $49, $199
    def listed_just_below_units?
      (listed_cents % 1000) == 900 && listed_cents > 1000
    end
end
