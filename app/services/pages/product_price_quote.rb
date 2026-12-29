# frozen_string_literal: true

# One product's price as a custom landing page should show it, for a buyer who arrived on a URL
# that may carry a discount code.
#
# A custom page replaces the native /l/ page, and the native page already answers "which code
# applies" with BestOfferCodeService — the URL's code weighed against the product's own default.
# A marker priced any other way (the default code alone, which is what this used to do) quotes a
# number checkout will not honour the moment the buyer arrives from a discounted link.
#
# Two markers read this: `price`, the amount to show, and `original-price`, the pre-discount
# amount beside it. Both come from one computation, so a page that shows no discount leaves
# `original-price` untouched rather than printing a number that no longer applies.
#
# The native page also lowers the price for a visitor from a purchasing power parity (PPP)
# country, and checkout charges that visitor the lower of the code price and the PPP price. So
# the quote takes the visitor's Link#ppp_details too, and prices the same way.
class Pages::ProductPriceQuote
  def self.for(product, offer_code: nil, option: nil, ppp_details: nil)
    new(product, offer_code:, option:, ppp_details:).to_h
  end

  # `option` is one entry of Product::Prices#option_prices, so a marker scoped to a variant,
  # version or tier is priced at that option's own price and scope.
  # `ppp_details` is Link#ppp_details for this visitor's IP: nil when PPP does not lower the
  # price for them (seller or product opted out, unknown country, factor of 1).
  def initialize(product, offer_code: nil, option: nil, ppp_details: nil)
    @product = product
    @offer_code = offer_code.presence
    @option = option
    @ppp_details = ppp_details.presence
  end

  # price_cents is what one unit costs the buyer, base_price_cents what it costs with no
  # discount. price/original_price are those two already formatted for markup, with the same "+"
  # and recurrence wording the native page uses. original_price is nil when nothing came off,
  # which is the signal a marker uses to keep its own placeholder text.
  def to_h
    base_price_cents = option ? option[:base_price_cents] : product.display_price_cents(for_default_duration: true)
    price_cents = discounted_price_cents(base_price_cents)
    ppp_cents = ppp_price_cents(base_price_cents)
    price_cents = ppp_cents if ppp_cents && ppp_cents < price_cents
    {
      price_cents:,
      base_price_cents:,
      price: format(price_cents),
      original_price: (format(base_price_cents) if price_cents < base_price_cents),
    }
  end

  private
    attr_reader :product, :offer_code, :option, :ppp_details

    # The same formula as the native page (ConfigurationSelector#computeDiscountedPrice and
    # ProductPresenter::ProductProps#ppp_price_cents): the factor applied to the full one-unit
    # price, never below the currency minimum, and never for a free price.
    def ppp_price_cents(base_price_cents)
      return if ppp_details.nil? || base_price_cents.zero?

      [(ppp_details[:factor] * base_price_cents).round, ppp_details[:minimum_price]].max
    end

    # With a URL code the native page prices through BestOfferCodeService, which also weighs the
    # product's default code and drops a code whose terms one unit cannot meet. Without one, the
    # default-code quote this marker has always shown, so a link with no code prices exactly as
    # it did before.
    def discounted_price_cents(base_price_cents)
      return product.discounted_price_cents(base_price_cents, option: option_record) if offer_code.blank?

      BestOfferCodeService.new(
        product:,
        url_code: offer_code,
        comparison_price_cents: base_price_cents,
        option: option_record
      ).discounted_unit_price_cents(base_price_cents)
    end

    # BestOfferCodeService reads the record only to check a code's variant/SKU scope.
    def option_record
      return if option.nil?

      @option_record ||= product.option_records.find { |record| record.external_id == option[:id] }
    end

    # Mirrors Product::Prices#price_formatted_verbose(for_default_duration: true): the amount at
    # the default recurrence, then the "+" and recurrence wording. An option carries its own
    # pay-what-you-want setting, which decides its "+".
    def format(price_cents)
      attrs = { recurrence: product.subscription_duration, duration_in_months: product.default_duration_in_months }
      attrs[:customizable] = option[:customizable] if option
      product.price_formatted_verbose_for_price_cents(price_cents, **attrs)
    end
end
