# frozen_string_literal: true

# One price in the buyer's currency for the product page, the cart and the charge.
#
# Two things used to make them disagree. The page converted with an hourly market rate while
# the checkout used Stripe's live rate, which includes Stripe's conversion fee. And the page
# showed the plain converted price while the checkout moved the cart TOTAL to the seller's
# price ending. Here both sides convert with one hourly Stripe rate, and each product's own
# price is made clean (Checkout::CleanPrice). The checkout adds up prices the buyer has seen.
#
# utils/buyerLocalPricing.ts is the browser's copy of #amount_cents, driven by #as_json, so
# option and discount prices follow the same steps. Both use plain doubles on purpose: the
# same input gives the same cent. spec/fixtures/buyer_local_pricing.json holds the shared cases.
class Checkout::PagePrice
  extend CurrencyHelper

  FEATURE_NAME = :buyer_currency_page_price_matches_checkout

  # Longer than the hourly refresh, so one failed run changes nothing. After that the page and
  # the checkout both go back to their own rates.
  RATE_TTL = 3.hours

  # Gumroad's fee pays for a price that is rounded down. The checkout also has to cover the
  # move of the live rate since the last refresh, so this part of the fee is kept for it.
  RATE_DRIFT_HEADROOM_PER_THOUSAND = 10

  # Where the tax is inside the listed price (docs/taxes.md), the fee is a share of the price
  # without it. The page cannot know the tax a buyer will owe, so every price leaves room for the
  # highest VAT there is, 27% in Hungary.
  HIGHEST_INCLUDED_TAX_RATE = BigDecimal("0.27")

  # Each unit of a cart line is rounded on its own, so the line can end a little further below its
  # exact price than one unit may.
  UNIT_ROUNDING_PER_THOUSAND = 10

  Ending = Struct.new(:max_down_per_thousand, keyword_init: true)

  class << self
    def enabled_for?(seller)
      seller.present? &&
        seller_feature_active?(FEATURE_NAME, seller) &&
        Checkout::BuyerCurrencyEligibility.seller_enabled?(seller)
    end

    def sign_exchange_rate(currency, rate)
      Rails.application.message_verifier(:checkout_page_rate).generate(rate, purpose: currency.to_s.downcase, expires_in: RATE_TTL)
    end

    def verified_exchange_rate(currency, token)
      return unless token.is_a?(String) && token.present?

      Rails.application.message_verifier(:checkout_page_rate).verified(token, purpose: currency.to_s.downcase)
    end

    def store_rate(currency, fx_rate)
      currency_namespace.set(rate_key(currency), fx_rate.to_d.to_s("F"), ex: RATE_TTL.to_i)
    end

    # US dollars for one unit of `currency`, as Stripe quoted it at the last hourly refresh.
    def stored_rate(currency)
      request_lookup(:checkout_page_rate, currency.to_s.downcase) do
        rate = currency_namespace.get(rate_key(currency)).presence&.to_d
        rate if rate&.positive?
      end
    rescue *CurrencyHelper::REDIS_TRANSPORT_ERRORS
      nil
    end

    # nil means "keep the older behaviour". The page and the checkout both ask here, so they
    # turn on and off together.
    def for(product:, merchant_account:, buyer_currency:, native_eur:)
      seller = product.user
      buyer_currency = buyer_currency.to_s.downcase
      return if buyer_currency == Currency::USD
      return unless enabled_for?(seller)
      return unless StripeChargeProcessor.charge_minor_units_compatible?(buyer_currency)

      fx_rate = fx_rate_for(buyer_currency, native_eur:)
      return if fx_rate.blank?

      # Already in the buyer's currency, in a cart that is quoted because of another product.
      # The listed price is the price.
      if product.price_currency_type.to_s.casecmp?(buyer_currency)
        return new(
          currency: buyer_currency,
          fx_rate:,
          exchange_rate: 1.0,
          rate: StripeChargeProcessor.charge_subunit_to_unit(buyer_currency).fdiv(subunit_to_unit(buyer_currency)),
          ending: nil
        )
      end

      listed_rate = cached_usd_rate(product.price_currency_type)
      return if listed_rate.blank?

      new(
        currency: buyer_currency,
        fx_rate:,
        # The same figure the cart uses to turn a listed price into US dollars.
        exchange_rate: listed_rate.to_f / (is_currency_type_single_unit?(product.price_currency_type) ? 100 : 1),
        rate: usd_cent_rate(buyer_currency, fx_rate),
        ending: ending_for(product:, merchant_account:)
      )
    end

    # One-time EUR sales that skip Stripe's conversion are charged at the hourly market rate,
    # which the page already shows. Stripe's rate would only make them dearer.
    def fx_rate_for(currency, native_eur:)
      return buyer_local_currency_rate(from_currency: currency, to_currency: Currency::USD) if native_eur

      stored_rate(currency)
    end

    # Charge units of `currency` for one US dollar cent.
    def usd_cent_rate(currency, fx_rate)
      (BigDecimal(StripeChargeProcessor.charge_subunit_to_unit(currency)) / (subunit_to_unit(Currency::USD) * fx_rate)).to_f
    end

    private
      def rate_key(currency)
        "CHECKOUT_PAGE_#{currency.to_s.upcase}"
      end

      # A buyer types a pay-what-you-want amount, so it is never moved. A preorder or a
      # commission takes money more than once from one price, and those charges are not rounded.
      def ending_for(product:, merchant_account:)
        return unless Checkout::PresentmentRounding.enabled_for?(product.user)
        return if product.has_customizable_price_option?
        return if product.is_in_preorder_state? || product.native_type == Link::NATIVE_TYPE_COMMISSION

        fee_per_thousand = Checkout::PresentmentRounding.absorbable_gumroad_cents(
          seller: product.user,
          canonical_price_and_tip_cents: (1000 / (1 + HIGHEST_INCLUDED_TAX_RATE)).floor,
          merchant_account:
        )
        Ending.new(max_down_per_thousand: [fee_per_thousand - RATE_DRIFT_HEADROOM_PER_THOUSAND, 0].max)
      end
  end

  attr_reader :currency, :fx_rate, :exchange_rate, :rate, :ending

  def initialize(currency:, fx_rate:, exchange_rate:, rate:, ending:)
    @currency = currency
    @fx_rate = fx_rate
    @exchange_rate = exchange_rate
    @rate = rate
    @ending = ending
  end

  def with_exchange_rate(value)
    self.class.new(currency:, fx_rate:, exchange_rate: value, rate:, ending:)
  end

  # What one unit costs, in the units Stripe charges. `listed_cents` is in the seller's currency.
  #
  # `undiscounted_cents` is the listed price before a discount. `units` is for a discount that
  # does not divide into equal unit prices: both amounts are then for that many units together.
  def amount_cents(listed_cents, undiscounted_cents: listed_cents, units: 1, exchange_rate: self.exchange_rate)
    exact_cents = exact_cents_for(listed_cents, exchange_rate)
    return exact_cents if ending.nil?

    if undiscounted_cents > listed_cents
      full_cents = units * amount_cents(undiscounted_cents / units, exchange_rate:)
      return round_discounted((full_cents * listed_cents).fdiv(undiscounted_cents), exact_cents:)
    end

    Checkout::CleanPrice.call(exact_cents:, listed_cents:, unit: charge_unit, whole_units: whole_units?, rules: ending_rules)
  end

  # The least a whole cart line may cost, whatever its units and discount are said to be.
  def lowest_line_cents(listed_cents, exchange_rate: self.exchange_rate)
    lowest_cents(exact_cents_for(listed_cents, exchange_rate), max_down_per_thousand: ending&.max_down_per_thousand.to_i + UNIT_ROUNDING_PER_THOUSAND)
  end

  # The same amount in the units Gumroad stores and formats (they differ for the won).
  def display_cents(listed_cents, undiscounted_cents: listed_cents)
    StripeChargeProcessor.money_subunits_from_charge_amount(amount_cents(listed_cents, undiscounted_cents:), currency)
  end

  # Units of the buyer's currency for one unit of the listed currency, before any ending.
  def display_rate(product_currency)
    self.class.subunit_to_unit(product_currency) * rate / exchange_rate / charge_unit
  end

  def as_json(*)
    {
      exchange_rate:,
      rate:,
      subunit_to_unit: charge_unit,
      whole_units: whole_units?,
      ending: ending_rules,
    }
  end

  private
    def exact_cents_for(listed_cents, exchange_rate)
      StripeChargeProcessor.align_charge_amount_cents(((listed_cents / exchange_rate).round * rate).round, currency)
    end

    # A discount is taken from the clean price, as the buyer would work it out: 10% off €9 is
    # €8.10. Made clean on its own, the discounted price could end where the full price does.
    # Rounded down, so that a percentage is never less than it says, but not below what
    # Gumroad's fee can pay for.
    def round_discounted(cents, exact_cents:)
      step = cents < ending_rules[:whole_price_from_units] * charge_unit ? smallest_step : charge_unit

      [(cents / step).floor * step, lowest_cents(exact_cents, max_down_per_thousand: ending.max_down_per_thousand)].max
    end

    def lowest_cents(exact_cents, max_down_per_thousand:)
      (exact_cents - exact_cents * max_down_per_thousand / 1000).fdiv(smallest_step).ceil * smallest_step
    end

    def smallest_step
      whole_units? ? charge_unit : 1
    end

    def charge_unit
      StripeChargeProcessor.charge_subunit_to_unit(currency)
    end

    def whole_units?
      StripeChargeProcessor::AMOUNT_DIVISIBLE_BY_100_CURRENCIES.include?(currency)
    end

    def ending_rules
      return if ending.nil?

      @ending_rules ||= Checkout::CleanPrice.rules_for(currency, max_down_per_thousand: ending.max_down_per_thousand)
    end
end
