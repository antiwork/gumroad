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

  # component_cents is what is charged. listed_component_cents is what the buyer saw, which differs
  # only for a business with a valid tax ID. listed_tip_shares follows LineItem#listed_tip_share.
  Result = Struct.new(:presentment_total_cents, :delta_cents, :fx_rate, :component_cents, :listed_component_cents,
                      :listed_tip_shares, :page_prices, keyword_init: true)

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
    # Nothing in this cart needs a conversion, so a line that would get one means the browser's
    # US dollar figure is from a rate we cannot confirm.
    return if line_items.all? { listed_in_buyer_currency?(_1) } && line_items.any? { _1.listed_price_usd_cents.positive? && !listed_price_confirmed?(_1) }

    lines = line_items.each_with_index.map { |line_item, index| components_for(line_item, page_prices[index], fx_rate) }
    component_cents = lines.map(&:charged)
    presentment_total_cents = component_cents.flatten.sum
    return unless presentment_total_cents.positive?

    delta_cents = presentment_total_cents - presentment_cents_at(live_fx_rate, line_items.sum(&:canonical_total_cents))
    return if delta_cents.negative? && delta_cents.abs > absorbable_cents

    Result.new(presentment_total_cents:, delta_cents:, fx_rate:, component_cents:, page_prices:,
               listed_component_cents: lines.map(&:listed), listed_tip_shares: lines.map(&:listed_tip_share))
  end

  private
    attr_reader :seller, :merchant_account, :native_eur, :line_items, :buyer_currency, :live_fx_rate

    def page_prices
      @page_prices ||= line_items.map do |line_item|
        product = line_item.product
        price = Checkout::PagePrice.for(product:, merchant_account:, buyer_currency:, native_eur:)
        next price if price.nil? || product.price_currency_type.to_s.downcase.in?([Currency::USD.downcase, buyer_currency.downcase])

        # The hourly rate can change after the page loads. Return the same rate we charge at.
        usd = line_item.listed_price_usd_cents
        listed = line_item.listed_line_price_cents.to_i
        next price unless usd.positive? && listed.positive?

        # A small discount can still give the same USD cent after a refresh, even when the full price changes.
        original = Checkout::PagePrice.verified_exchange_rate(product.price_currency_type, line_item.page_rate_token)
        next price.with_exchange_rate(original) if original&.positive? && gives_usd_cents?(listed, original, usd)
        next price if gives_usd_cents?(listed, price.exchange_rate, usd)

        price.with_exchange_rate(listed.fdiv(usd))
      end
    end

    Components = Struct.new(:charged, :listed, :listed_tip_share, keyword_init: true)

    # In the order Charge::PresentmentAllocator uses: price, tip, seller tax, Gumroad tax, shipping.
    def components_for(line_item, page_price, fx_rate)
      price_cents = line_price_cents(line_item, page_price, fx_rate)
      tip_cents = line_tip_cents(line_item, fx_rate)
      shipping_cents = presentment_cents_at(fx_rate, line_item.shipping_cents)
      tax_rate = line_item.included_tax_rate || line_item.removed_tax_rate
      return components_with_tax_inside(line_item, price_cents, tip_cents, shipping_cents, tax_rate) if tax_rate

      gumroad_tax_cents = if line_item.australian_gst
        # Australian GST is shown as one-eleventh of the total. Taking 10% of the shown price
        # here means the later GST step has nothing to move off the price.
        ((price_cents + tip_cents) * Charge::PresentmentAllocator::AUSTRALIAN_GST_RATE).round.to_i
      else
        presentment_cents_at(fx_rate, line_item.gumroad_tax_cents)
      end

      components = [
        price_cents,
        tip_cents,
        presentment_cents_at(fx_rate, line_item.seller_tax_cents),
        StripeChargeProcessor.align_charge_amount_cents(gumroad_tax_cents, buyer_currency),
        shipping_cents,
      ]
      Components.new(charged: components, listed: components)
    end

    # The page's price and the buyer's tip already hold the tax, so it is taken out of them and
    # not added. A business with a valid tax ID does not pay it.
    def components_with_tax_inside(line_item, price_cents, tip_cents, shipping_cents, tax_rate)
      total_cents = price_cents + tip_cents
      net_cents = total_cents - TaxInclusivePricing.tax_cents_in(total_cents, tax_rate)
      # Only a buyer who pays the net amount needs it rounded to a valid charge.
      net_cents = StripeChargeProcessor.align_charge_amount_cents(net_cents, buyer_currency) if line_item.removed_tax_rate
      tax_cents = total_cents - net_cents
      tip_without_tax_cents = total_cents.zero? ? 0 : tip_cents - (tax_cents * tip_cents.to_r / total_cents).round
      price_without_tax_cents = net_cents - tip_without_tax_cents
      seller_tax = line_item.seller_tax_cents.to_i.positive?

      listed = [price_without_tax_cents, tip_without_tax_cents, seller_tax ? tax_cents : 0, seller_tax ? 0 : tax_cents, shipping_cents]
      charged = line_item.removed_tax_rate ? [price_without_tax_cents, tip_without_tax_cents, 0, 0, shipping_cents] : listed
      Components.new(charged:, listed:, listed_tip_share: (tip_cents.to_r / total_cents if total_cents.positive?))
    end

    # The browser sends the listed price and the US dollar figure it made from it. The purchase is
    # checked against the second, so that one always decides how much is charged.
    def line_price_cents(line_item, page_price, fx_rate)
      usd_cents = line_item.listed_price_usd_cents
      return 0 unless usd_cents.positive?

      listed_cents = line_item.listed_line_price_cents.to_i
      if listed_in_buyer_currency?(line_item)
        return presentment_cents_at(fx_rate, usd_cents) unless listed_price_confirmed?(line_item)
      elsif line_item.product.price_currency_type.to_s.casecmp?(Currency::USD)
        listed_cents = usd_cents
      elsif !listed_cents.positive?
        listed_cents = (usd_cents * page_price.exchange_rate).round
      end

      quantity = [line_item.quantity.to_i, 1].max
      undiscounted_cents = [line_item.undiscounted_line_price_cents.to_i, listed_cents].max
      price_cents =
        if (listed_cents % quantity).zero?
          quantity * page_price.amount_cents(listed_cents / quantity, undiscounted_cents: undiscounted_cents / quantity)
        else
          page_price.amount_cents(listed_cents, undiscounted_cents:, units: quantity)
        end

      # With no price ending, each unit can still round to a whole currency unit. Keep that unit total.
      return price_cents if page_price.ending.nil? && price_cents.positive? && (listed_cents % quantity).zero? &&
                            undiscounted_cents >= line_item.product.price_cents * quantity

      # Bound the preview too. The signed quote checks both inputs against the purchase before payment.
      [price_cents, page_price.lowest_line_cents(listed_cents)].max
    end

    def listed_in_buyer_currency?(line_item)
      line_item.product.price_currency_type.to_s.casecmp?(buyer_currency)
    end

    # The signed rate is the one the page loaded with. It still holds after an hourly refresh.
    def listed_price_confirmed?(line_item)
      listed_cents = line_item.listed_line_price_cents.to_i
      return false unless listed_cents.positive?

      page_rate = Checkout::PagePrice.verified_exchange_rate(buyer_currency, line_item.page_rate_token)
      [page_rate, listed_exchange_rate].any? { _1&.positive? && gives_usd_cents?(listed_cents, _1, line_item.listed_price_usd_cents) }
    end

    def gives_usd_cents?(listed_cents, exchange_rate, usd_cents)
      exchange_rate.present? && ((listed_cents / exchange_rate).round - usd_cents).abs <= 1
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
        return typed_cents if usd_cents == line_item.listed_tip_usd_cents && StripeChargeProcessor.align_charge_amount_cents(typed_cents, buyer_currency) == typed_cents
      end

      presentment_cents_at(fx_rate, line_item.listed_tip_usd_cents)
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
