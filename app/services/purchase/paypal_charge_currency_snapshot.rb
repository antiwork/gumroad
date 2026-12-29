# frozen_string_literal: true

# What a PayPal capture actually charged, in the currency it was charged in, split per purchase.
#
# A PayPal order is minted in the seller's PayPal merchant account currency (see
# PaypalChargeProcessor.paypal_order_info), so a seller whose PayPal account is in EUR is paid
# in EUR and the buyer is asked for EUR. Gumroad's own accounting stays in USD cents, and none
# of the buyer-currency (presentment) machinery applies: that layer is Stripe-only and drives
# refunds and balances. This snapshot is for documents only — the receipt and the invoice read
# it so they state the charge in the currency PayPal took, not in USD.
#
# The source is the captured purchase unit itself: its total, its breakdown (item total,
# shipping, tax) and its items, exactly as PayPal holds them. A purchase unit can carry several
# purchases (a cart charged as one order); each item maps to one purchase in the order the
# order was minted, and order-level shipping and tax are split by each purchase's USD share.
#
# Returns nil — and the documents keep stating USD — whenever the purchase unit cannot be
# reconciled exactly (amounts that do not add up, an item list that does not match the
# purchases). It never raises into the charge path.
class Purchase::PaypalChargeCurrencySnapshot
  include CurrencyHelper

  KEYS = %w[currency price_cents tip_cents seller_tax_cents gumroad_tax_cents shipping_cents total_cents].freeze

  def self.amounts_for(purchase:, purchase_unit:)
    new(purchase:, purchase_unit:).amounts
  rescue StandardError => e
    ErrorNotifier.notify("PayPal charge currency snapshot failed", context: { purchase_id: purchase&.id, error_class: e.class.name, error: e.message })
    nil
  end

  def initialize(purchase:, purchase_unit:)
    @purchase = purchase
    @purchase_unit = purchase_unit
  end

  def amounts
    return if currency.blank? || currency == Currency::USD

    total = to_units(purchase_unit.dig("amount", "value"))
    breakdown = purchase_unit.dig("amount", "breakdown") || {}
    item_total = to_units(breakdown.dig("item_total", "value"))
    order_shipping = to_units(breakdown.dig("shipping", "value") || "0")
    order_tax = to_units(breakdown.dig("tax_total", "value") || "0")
    return if [total, item_total, order_shipping, order_tax].any?(&:nil?)
    return unless item_total + order_shipping + order_tax == total

    line_cents = item_line_cents
    return if line_cents.nil? || line_cents.sum != item_total

    index = purchases.index { _1.id == purchase.id }
    return if index.nil?

    shipping_shares = allocate(order_shipping, purchases.map { _1.shipping_cents.to_i })
    tax_shares = allocate(order_tax, purchases.map { PaypalChargeProcessor.tax_cents(_1).to_i })
    return if shipping_shares.nil? || tax_shares.nil?

    build(line_cents[index], shipping_shares[index], tax_shares[index])
  end

  private
    attr_reader :purchase, :purchase_unit

    def currency
      @_currency ||= purchase_unit.dig("amount", "currency_code").to_s.downcase.presence
    end

    # The purchases this purchase unit was minted from, in mint order: the charge's purchases
    # for a cart order (PaypalChargeProcessor.paypal_order_info_from_charge), or the purchase
    # alone for a single-purchase order.
    def purchases
      @_purchases ||= purchase.charge.present? ? purchase.charge.purchases.order(:id).to_a : [purchase]
    end

    # One item per purchase, each matching its purchase's product and the quantity we put on the
    # order; anything else means the order was not minted from these purchases as expected.
    def item_line_cents
      items = Array(purchase_unit["items"])
      return unless items.size == purchases.size

      items.zip(purchases).map do |item, line_purchase|
        quantity = PaypalChargeProcessor.order_item_quantity(line_purchase)
        return nil unless item["sku"].to_s == line_purchase.link.unique_permalink.to_s
        return nil unless item["quantity"].to_i == quantity

        unit = to_units(item.dig("unit_amount", "value"))
        return nil if unit.nil?

        unit * quantity
      end
    end

    # Splits an order-level amount over the purchases by their USD weights, largest remainder
    # first, so the shares always add up to the amount PayPal charged.
    def allocate(amount, weights)
      return Array.new(weights.size, 0) if amount.zero?

      weight_total = weights.sum
      return if weight_total <= 0

      exact = weights.map { Rational(amount * _1, weight_total) }
      shares = exact.map(&:floor)
      remainder = amount - shares.sum
      exact.each_with_index.sort_by { |value, i| [-(value - value.floor), i] }.first(remainder).each { |_, i| shares[i] += 1 }
      shares
    end

    # PayPal sees one amount for a line; the tip and a tax included in the price are carved out
    # of it at the line's USD proportions so the receipt can print them, and whatever rounding
    # leaves stays in the price so the parts add up to what was charged.
    def build(line_cents, shipping_cents, order_tax_cents)
      line_usd = PaypalChargeProcessor.price_cents(purchase).to_i
      # The line has no Gumroad tax in it, so it can be less than a tip that has some of that tax inside it.
      tip_cents = proportion(line_cents, [tip_usd_cents, line_usd].min, line_usd)
      included_tax_cents = tax_included_in_price? ? proportion(line_cents, purchase.tax_cents.to_i, line_usd) : 0
      return if tip_cents + included_tax_cents > line_cents

      seller_tax_cents, gumroad_tax_cents = purchase.gumroad_responsible_for_tax? ? [included_tax_cents, order_tax_cents] : [included_tax_cents + order_tax_cents, 0]

      {
        "currency" => currency,
        "price_cents" => line_cents - tip_cents - included_tax_cents,
        "tip_cents" => tip_cents,
        "seller_tax_cents" => seller_tax_cents,
        "gumroad_tax_cents" => gumroad_tax_cents,
        "shipping_cents" => shipping_cents,
        "total_cents" => line_cents + shipping_cents + order_tax_cents,
      }
    end

    def tax_included_in_price?
      !purchase.was_tax_excluded_from_price && !purchase.gumroad_responsible_for_tax? && purchase.tax_cents.to_i.positive?
    end

    def tip_usd_cents
      tip_cents = purchase.tip&.value_cents.to_i
      return 0 unless tip_cents.positive?

      get_usd_cents(purchase.displayed_price_currency_type, tip_cents, rate: purchase.rate_converted_to_usd)
    end

    def proportion(amount, part, whole)
      return 0 unless part.positive? && whole.positive?

      (Rational(amount * part, whole)).round
    end

    # PayPal amounts are decimal strings in major units; documents store Stripe charge units
    # (the unit StripeChargeProcessor.format_charge_presentment_amount reads), which for every
    # currency PayPal settles in is the same minor unit PayPal uses.
    def to_units(value)
      return if value.blank?

      units = BigDecimal(value.to_s) * StripeChargeProcessor.charge_subunit_to_unit(currency)
      units.to_i if units.finite? && units == units.to_i
    rescue ArgumentError, TypeError, FloatDomainError
      nil
    end
end
