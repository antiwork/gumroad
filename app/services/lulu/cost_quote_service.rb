# frozen_string_literal: true

# Asks Lulu what it would charge us to print copies of a book and mail them to one place. Orders nothing.
class Lulu::CostQuoteService
  # `tax_cents` holds the tax on everything, and `shipping_tax_cents` the part of it that is for the shipping.
  Quote = Data.define(:print_cents, :shipping_cents, :fees_cents, :tax_cents, :shipping_tax_cents) do
    def total_cents = print_cents + shipping_cents + fees_cents + tax_cents
    def total_without_shipping_cents = total_cents - shipping_cents - shipping_tax_cents
  end

  # Lulu quotes in this currency only.
  CURRENCY = "USD"
  CHEAPEST_SHIPPING_LEVEL = "MAIL"
  # Lulu gives no quote without a street and a phone number, but they do not change the price or the shipping.
  # So the buyer's own stay with us until there is a book to mail.
  PLACEHOLDER_STREET = "Not provided"
  PLACEHOLDER_PHONE_NUMBER = "+1 202 555 0100"

  def initialize(product:, pod_package_id:, page_count:, quantity:, country_code:, city:, postcode:, state_code: nil, shipping_level: CHEAPEST_SHIPPING_LEVEL, api: Lulu::Api.new)
    @product = product
    @api = api
    @line_item = { pod_package_id:, page_count:, quantity: }
    # Lulu gives its reason for a country that is missing, but answers 500 to one that is null.
    @shipping_address = { street1: PLACEHOLDER_STREET, city:, state_code:, postcode:, country_code:, phone_number: PLACEHOLDER_PHONE_NUMBER }.compact
    @shipping_level = shipping_level
  end

  # nil when Lulu printing is off for the product.
  def perform
    return unless Lulu.enabled_for?(product)

    build_quote(api.cost_calculation(line_items: [line_item], shipping_address:, shipping_option: shipping_level))
  end

  private
    attr_reader :product, :api, :line_item, :shipping_address, :shipping_level

    # A cost that we do not know, such as a new kind of fee, breaks the sum. Then there is no quote, instead of one that is too low.
    def build_quote(calculation)
      quote = Quote.new(
        print_cents: sum_cents(calculation["line_item_costs"]),
        shipping_cents: sum_cents(calculation["shipping_cost"]),
        fees_cents: sum_cents(calculation["fees"].presence || calculation["fulfillment_cost"]),
        tax_cents: to_cents(calculation["total_tax"]),
        shipping_tax_cents: Array.wrap(calculation["shipping_cost"]).sum { to_cents(_1["total_tax"]) }
      )
      return quote if calculation["currency"] == CURRENCY && quote.total_cents == to_cents(calculation["total_cost_incl_tax"])

      raise Lulu::Api::Error, "Lulu's quote is not in #{CURRENCY}, or its parts do not add up to its total."
    rescue TypeError, ArgumentError
      raise Lulu::Api::Error, "Lulu's quote has an amount that we could not read."
    end

    def sum_cents(costs) = Array.wrap(costs).sum { to_cents(_1["total_cost_excl_tax"]) }

    def to_cents(amount) = (BigDecimal(amount) * 100).round
end
