# frozen_string_literal: true

# Builds one seller's charge from the prices the product page showed: quantity x page price for
# each line, plus the tip, tax and shipping at the same hourly rate.
#
# The seller is still paid from the US dollar total at Stripe's live rate. The difference
# between the two is `rounding_delta_cents`, and Gumroad's fee carries it, the same as every
# price-ending difference (see Checkout::PresentmentRounding).
#
# Returns nil when the charge cannot be built this way. The caller then uses the live rate.
class Checkout::PagePriceAllocation
  include CurrencyHelper

  Result = Struct.new(:presentment_total_cents, :delta_cents, :fx_rate, :component_cents, :page_prices, keyword_init: true)

  # The stored rate is at most a few hours old. A bigger gap than this means one of the two
  # rates is wrong, and the live one is what Stripe settles at.
  MAX_RATE_DRIFT = BigDecimal("0.03")

  def self.for(...)
    new(...).result
  end

  def initialize(seller:, merchant_account:, native_eur:, line_items:, buyer_currency:, live_fx_rate:)
    @seller = seller
    @merchant_account = merchant_account
    @native_eur = native_eur
    @line_items = line_items
    @buyer_currency = buyer_currency.to_s.downcase
    @live_fx_rate = live_fx_rate
  end

  def result
    return unless Checkout::PagePrice.enabled_for?(seller)
    # These charge part of the total now and the rest later, each part converted on its own.
    return if line_items.any?(&:partial_or_setup_charge?)

    fx_rate = Checkout::PagePrice.fx_rate_for(buyer_currency, native_eur:)
    return if fx_rate.blank?
    return if (fx_rate / live_fx_rate - 1).abs > MAX_RATE_DRIFT
    return if page_prices.any?(&:nil?)

    component_cents = line_items.each_with_index.map { |line_item, index| components_for(line_item, page_prices[index], fx_rate) }
    presentment_total_cents = component_cents.flatten.sum
    return unless presentment_total_cents.positive?

    delta_cents = presentment_total_cents - presentment_cents_at(live_fx_rate, line_items.sum(&:canonical_total_cents))
    return if delta_cents.negative? && delta_cents.abs > absorbable_cents

    Result.new(presentment_total_cents:, delta_cents:, fx_rate:, component_cents:, page_prices:)
  end

  private
    attr_reader :seller, :merchant_account, :native_eur, :line_items, :buyer_currency, :live_fx_rate

    def page_prices
      @page_prices ||= line_items.map do |line_item|
        Checkout::PagePrice.for(product: line_item.product, merchant_account:, buyer_currency:, native_eur:)
      end
    end

    # In the order Charge::PresentmentAllocator uses: price, tip, seller tax, Gumroad tax, shipping.
    def components_for(line_item, page_price, fx_rate)
      price_cents = line_price_cents(line_item, page_price)
      tip_cents = line_tip_cents(line_item, fx_rate)
      gumroad_tax_cents = if line_item.australian_gst
        # Australian GST is shown as one-eleventh of the total. Taking 10% of the shown price
        # here means the later GST step has nothing to move off the price.
        ((price_cents + tip_cents) * Charge::PresentmentAllocator::AUSTRALIAN_GST_RATE).round.to_i
      else
        presentment_cents_at(fx_rate, line_item.gumroad_tax_cents)
      end

      [
        price_cents,
        tip_cents,
        presentment_cents_at(fx_rate, line_item.seller_tax_cents),
        StripeChargeProcessor.align_charge_amount_cents(gumroad_tax_cents, buyer_currency),
        presentment_cents_at(fx_rate, line_item.shipping_cents),
      ]
    end

    def line_price_cents(line_item, page_price)
      usd_cents = line_item.price_cents.to_i
      return 0 unless usd_cents.positive?

      quantity = [line_item.quantity.to_i, 1].max
      listed_cents = listed_cents_for(line_item, page_price)
      if listed_cents
        return page_price.amount_cents(listed_cents) unless (listed_cents % quantity).zero?

        return quantity * page_price.amount_cents(listed_cents / quantity)
      end
      # No listed price to work from, so start from the US dollar figure the charge is made of.
      return page_price.amount_for_usd_cents(usd_cents) unless (usd_cents % quantity).zero?

      quantity * page_price.amount_for_usd_cents(usd_cents / quantity)
    end

    # The browser sends the listed price, and the US dollar figure it made from it is what the
    # purchase is checked against. Trust the first only while it gives the second.
    def listed_cents_for(line_item, page_price)
      listed_cents = line_item.listed_line_price_cents
      return unless listed_cents.to_i.positive?

      listed_in_buyer_currency = line_item.product.price_currency_type.to_s.casecmp?(buyer_currency)
      exchange_rate = listed_in_buyer_currency ? listed_exchange_rate : page_price.exchange_rate
      return if exchange_rate.nil?

      listed_cents if ((listed_cents / exchange_rate).round - line_item.price_cents.to_i).abs <= 1
    end

    def listed_exchange_rate
      cached_usd_rate(buyer_currency)&.then { _1.to_f / (is_currency_type_single_unit?(buyer_currency) ? 100 : 1) }
    end

    # The buyer typed the tip in their own currency. Keep that exact figure when it is what the
    # US dollar tip was made from.
    def line_tip_cents(line_item, fx_rate)
      typed_cents = line_item.presentment_tip_cents.to_i
      if typed_cents.positive?
        usd_cents = (typed_cents * fx_rate * subunit_to_unit(Currency::USD) / StripeChargeProcessor.charge_subunit_to_unit(buyer_currency)).round
        return typed_cents if usd_cents == line_item.tip_cents.to_i && StripeChargeProcessor.align_charge_amount_cents(typed_cents, buyer_currency) == typed_cents
      end

      presentment_cents_at(fx_rate, line_item.tip_cents)
    end

    # What Gumroad's fee can carry. Nothing when the fee is waived, so those sellers never fund it.
    def absorbable_cents
      return 0 if seller.waive_gumroad_fee_on_new_sales?

      presentment_cents_at(
        live_fx_rate,
        Checkout::PresentmentRounding.absorbable_gumroad_cents(
          seller:,
          canonical_price_and_tip_cents: line_items.sum { _1.price_cents.to_i + _1.tip_cents.to_i },
          merchant_account:
        )
      )
    end

    def presentment_cents_at(fx_rate, usd_cents)
      StripeChargeProcessor.presentment_cents_for(usd_cents, fx_rate, buyer_currency)
    end
end
