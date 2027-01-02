# frozen_string_literal: true

class CustomerSurchargeController < ApplicationController
  include CurrencyHelper

  def calculate_all
    products = params.require(:products)
    # Malformed requests can send `products` as a raw string (or an array containing
    # strings) instead of an array of product hashes. Reject those with a 400 instead
    # of letting `products.each` / `item[:permalink]` raise a NoMethodError.
    unless products.is_a?(Array) && products.all? { |item| item.is_a?(ActionController::Parameters) || item.is_a?(Hash) }
      return head :bad_request
    end

    vat_id_valid = false
    has_vat_id_input = false
    shipping_rate = 0
    tax_rate = 0
    tax_included_rate = 0
    tax_removed_cents = 0
    tax_inclusive_line_uids = []
    subtotal = 0
    commission_completion_cents = 0
    quote_line_items = []
    rates_by_listed_currency = {}
    # A buyer-currency quote needs a canonical money breakdown for every line the browser
    # will display; if any request line can't produce one (unknown product, missing
    # subscription), the quote is withheld and the cart falls back to canonical USD.
    all_lines_quotable = true
    products.each_with_index do |item, line_index|
      product = Link.visible.find_by(unique_permalink: item[:permalink])
      unless product
        all_lines_quotable = false
        next
      end
      listed_currency = product.price_currency_type.to_s.downcase
      submitted_price_cents = item[:price].to_d.to_i
      surcharge_price_cents = direct_listed_surcharge_price_cents(product:, item:) || submitted_price_cents
      surcharges = calculate_surcharges(
        product,
        item[:quantity],
        surcharge_price_cents,
        subscription_id: item[:subscription_id],
        recommended_by: item[:recommended_by],
        option_id: item[:option_id],
        rate: rates_by_listed_currency.fetch(listed_currency) { signed_direct_listed_rate(listed_currency) || :unset }
      )
      unless surcharges
        all_lines_quotable = false
        next
      end
      return render json: surcharges, status: :unprocessable_content if surcharges[:shipping_error]

      rates_by_listed_currency[listed_currency] = surcharges[:rate]
      tax_result = surcharges[:sales_tax_result]
      vat_id_valid = tax_result.business_vat_status == :valid
      has_vat_id_input ||= tax_result.to_hash[:has_vat_id_input]
      # Already USD: calculate_surcharges converts each listed rate term the same way
      # Purchase#calculate_shipping does. Do not convert the aggregate again: convert(sum)
      # and sum(convert) disagree by a cent under non-integer FX rates.
      shipping_usd_cents = surcharges[:shipping_rate]
      shipping_rate += shipping_usd_cents
      included_tax_cents = tax_result.included_tax_cents
      added_tax_cents = tax_result.tax_cents - included_tax_cents
      if added_tax_cents > 0
        tax_rate += added_tax_cents
      end
      tax_included_rate += included_tax_cents
      tax_removed_cents += tax_result.removed_tax_cents
      tax_inclusive_line_uids << item[:uid] if included_tax_cents > 0 || tax_result.removed_tax_cents > 0
      subtotal += tax_result.price_cents + included_tax_cents
      charge_details = buyer_currency_charge_details(product:, item:, surcharges:)
      unless charge_details
        all_lines_quotable = false
        next
      end
      commission_completion_cents += charge_details[:completion_total_cents].to_i
      quote_line_items << Checkout::BuyerCurrencyQuote::LineItem.from_surcharge(
        permalink: item[:permalink].to_s,
        product:,
        tax_result:,
        tip_cents: item[:tip_cents],
        presentment_tip_cents: item[:presentment_tip_cents],
        shipping_usd_cents:,
        charge_tax_result: charge_details[:surcharges]&.fetch(:sales_tax_result),
        charge_tip_cents: charge_details[:tip_cents],
        charge_shipping_usd_cents: charge_details[:surcharges] ? charge_details[:surcharges].fetch(:shipping_rate) : 0,
        charge_now: charge_details[:charge_now],
        later_charge_kind: charge_details[:kind],
        later_charge_price_cents: charge_details[:later_price_cents],
        # The rate `calculate_surcharges` used a moment earlier to convert this line's
        # shipping to canonical USD cents — not a fresh `get_rate` call (gumroad-private#1958,
        # Greptile review on #7149: a second independent read here can straddle a rate
        # refresh and disagree with the first one even within a single request).
        listed_currency_rate: surcharges[:rate],
        uid: item[:uid],
        line_index:,
        quantity: item[:quantity],
        page_rate_token: item[:page_rate_token],
        listed_line_price_cents: item[:listed_line_price_cents],
        undiscounted_line_price_cents: item[:undiscounted_line_price_cents]
      )
    end

    detected_buyer_currency = buyer_currency_for_ip(request.remote_ip)
    requested_buyer_currency = Checkout::BuyerCurrencyQuote.normalize_requested_currency(params[:buyer_currency])
    quote_currency = requested_buyer_currency || detected_buyer_currency
    direct_listed_selector_currency = direct_listed_selector_currency_for_cart(
      all_lines_quotable ? quote_line_items : []
    )
    # Client-confirm can switch only between canonical USD and this listed currency. Normalize a
    # stale preference before quote creation so this surface never returns an unusable FX token.
    if direct_listed_selector_currency.present? &&
       ![Currency::USD, direct_listed_selector_currency].include?(quote_currency)
      quote_currency = direct_listed_selector_currency
    end
    quote_props = buyer_currency_quote_props(
      line_items: all_lines_quotable ? quote_line_items : nil,
      # Sum the per-line integers: rounding the running totals once can disagree
      # with charge-time line totals, and a quote that does not reconcile is refused.
      canonical_total_cents: quote_line_items.sum(&:canonical_total_cents),
      currency: quote_currency
    )
    # create() refuses a mixed/unquotable cart. Advertising those currencies would
    # let the picker claim a presentment the charge will never honor. `cart_quotable?` asks the
    # quote service the same question for the gates that hold in every currency (zero total,
    # more sellers than it will quote, a mixed recurring cart, ...), so a cart no currency can
    # get past offers US dollars alone rather than a menu whose entries disappear one by one as
    # the buyer tries them.
    quotable_cart = all_lines_quotable && Checkout::BuyerCurrencyQuote.cart_quotable?(
      line_items: quote_line_items,
      canonical_total_cents: quote_line_items.sum(&:canonical_total_cents)
    )
    available = available_buyer_currencies(quotable_cart ? quote_line_items : [])
    if direct_listed_selector_currency.present?
      available = available.select { [Currency::USD, direct_listed_selector_currency].include?(_1[:code]) }
    end
    # What is left can still fail for a reason specific to one currency (a settlement mismatch
    # on the seller's account, or a cart uniformly listed in it). Don't advertise the one we just
    # attempted to quote; the checkout tells the buyer their choice was refused.
    if quote_currency.present? && quote_currency != Currency::USD && quote_props.nil? &&
       !direct_listed_currency_offered_for_cart?(quote_line_items, quote_currency)
      available = available.reject { |entry| entry[:code] == quote_currency }
    end

    direct_listed_allocation_currency = direct_listed_allocation_currency_for_cart(
      all_lines_quotable ? quote_line_items : []
    )
    direct_listed_line_allocations = direct_listed_line_allocations_for(
      all_lines_quotable ? quote_line_items : [],
      direct_listed_allocation_currency,
      products
    )
    charge_allocations = direct_listed_charge_allocations_for_token(
      direct_listed_line_allocations,
      quote_line_items
    )
    direct_listed_amount_token = Checkout::DirectListedAmountToken.issue(
      allocations: charge_allocations,
      # Prepare verifies against purchases_to_charge sellers, which omit free lines. Signing
      # the full cart seller set would make a paid+free two-seller cart fail every attempt.
      sellers: sellers_for_direct_listed_amount_token(charge_allocations, quote_line_items),
      currency: direct_listed_allocation_currency
    )
    # Client-side expiry uses this timestamp with the response Date, the same clock-skew
    # calibration as buyer_currency_quote.expires_at. The signed token still expires on TTL.
    direct_listed_amount_token_expires_at =
      direct_listed_amount_token.present? ? Checkout::DirectListedAmountToken::TTL.from_now.utc.iso8601 : nil

    render json: {
      vat_id_valid:,
      has_vat_id_input:,
      shipping_rate_cents: shipping_rate,
      tax_cents: tax_rate.round.to_i,
      tax_included_cents: tax_included_rate.round.to_i,
      # Tax inside the listed prices that a business with a valid tax ID does not pay. The subtotal
      # is already without it.
      tax_removed_cents: tax_removed_cents.round.to_i,
      # The browser sends this back with the order, see Order::CreateService#tax_moved_out_of_prices?.
      tax_inclusive_line_uids: tax_inclusive_line_uids.compact,
      subtotal: subtotal.round.to_i,
      # Unlike the agreement total above, this includes only the tax due on an installment's
      # first payment. Payment surfaces must use the amount the charge path will create now.
      charge_canonical_total_cents: all_lines_quotable ? quote_line_items.sum(&:charge_canonical_total_cents) : nil,
      # The commission balance, carrying the tax its own charge will collect. Other deferred
      # amounts (a preorder balance, future installments) are not part of this row.
      commission_completion_canonical_total_cents: all_lines_quotable ? commission_completion_cents : nil,
      direct_listed_line_allocations:,
      direct_listed_amount_token:,
      direct_listed_amount_token_expires_at:,
      buyer_currency_quote: quote_props,
      detected_buyer_currency:,
      available_buyer_currencies: available
    }
  rescue CurrencyHelper::RateUnavailable
    # Surcharges are priced off this rate. With no rate this process can trust, withholding the
    # quote ("try again") is the only answer that cannot misprice the buyer's cart.
    head :service_unavailable
  end

  private
    def buyer_currency_quote_props(line_items:, canonical_total_cents:, currency: nil)
      return if line_items.nil?

      quote = Checkout::BuyerCurrencyQuote.create(
        line_items:,
        canonical_total_cents: canonical_total_cents.round.to_i,
        ip: request.remote_ip,
        currency:
      )
      return if quote.blank?

      {
        token: quote.token,
        currency: quote.currency,
        canonical_total_cents: quote.canonical_total_cents,
        presentment_total_cents: quote.presentment_total_cents,
        charge_presentment_total_cents: quote.charge_presentment_total_cents,
        future_installments_presentment_total_cents: quote.future_installments_presentment_total_cents,
        # What one canonical US dollar cent is worth in the buyer's currency. The browser uses
        # this only for the two amounts it still converts itself, the discount row and the tip
        # the buyer types; every amount that is actually charged comes from the per-line
        # allocations below. A single-charge cart reports the exact minor-unit rate from its one
        # locked quote; a cart spanning several sellers has one quote per seller whose rates
        # need not be identical, so it reports what its locked totals imply instead (see
        # Checkout::BuyerCurrencyQuote#display_rate_for).
        rate: quote.display_rate.to_f,
        subunit_to_unit: StripeChargeProcessor.charge_subunit_to_unit(quote.currency),
        # The soonest expiry among the cart's locked quotes: the cart is only as fresh as its
        # earliest-lapsing amount, so reporting a later one would overstate how long the quote
        # is good for.
        expires_at: quote.stripe_fx_quote_expires_at.iso8601,
        # The server-owned split of the locked total across the cart lines, in request
        # order. The checkout renders these amounts verbatim (rather than converting each
        # line itself) so the visible lines sum to the locked total and match the amounts
        # later persisted on the purchases' presentment rows.
        line_allocations: quote.line_allocations.map do |allocation|
          tip_cents = allocation.presentment_listed_tip_cents
          {
            permalink: allocation.permalink,
            price_cents: allocation.presentment_listed_price_cents + allocation.presentment_tip_cents - tip_cents,
            tip_cents:,
            tax_cents: allocation.presentment_added_tax_cents,
            shipping_cents: allocation.presentment_shipping_cents,
            total_cents: allocation.presentment_total_cents,
            **tax_in_listed_price(
              tax_included_cents: allocation.presentment_included_tax_cents,
              tax_removed_cents: allocation.presentment_removed_tax_cents
            ),
            # Older carts can display the quoted totals but cannot calculate discounts with these rules.
            pricing: (allocation.page_price&.as_json if params[:page_pricing_version].to_s == "2"),
          }.compact
        end,
      }
    end

    def direct_listed_line_allocations_for(line_items, currency, products)
      return nil if currency.blank? || line_items.blank?

      # Charge time converts tax/shipping with the page-issued token rate. A live
      # get_rate here can refresh between page render and this request and mount
      # the Element on a different listed total than the deferred intent.
      rate = signed_direct_listed_rate(currency)
      return nil if rate.blank?

      allocations = line_items.map do |line_item|
        item = products[line_item.line_index]
        listed_price_cents = numeric_cents(item[:listed_price_cents])
        listed_tip_cents = numeric_cents(item[:listed_tip_cents]) || 0
        return nil if listed_price_cents.nil?

        # As Charge::DirectListedPresentment splits them at charge time.
        tax_included_cents, tax_removed_cents = [
          [line_item.charge_included_tax_cents, line_item.included_tax_rate],
          [line_item.charge_removed_tax_cents, line_item.removed_tax_rate],
        ].map do |usd_tax_cents, tax_rate|
          usd_tax_cents.to_i.positive? ? TaxInclusivePricing.tax_cents_in(listed_price_cents + listed_tip_cents, tax_rate) : 0
        end
        tax_cents = usd_cents_to_currency(currency, line_item.charge_seller_tax_cents.to_i, rate) +
          usd_cents_to_currency(currency, line_item.charge_gumroad_tax_cents.to_i - line_item.charge_included_tax_cents.to_i, rate)
        shipping_cents = usd_cents_to_currency(currency, line_item.charge_shipping_cents.to_i, rate)
        total_cents = listed_price_cents + listed_tip_cents + tax_cents + shipping_cents - tax_removed_cents
        {
          permalink: line_item.permalink.to_s,
          price_cents: listed_price_cents,
          tip_cents: listed_tip_cents,
          tax_cents:,
          shipping_cents:,
          total_cents:,
          **tax_in_listed_price(tax_included_cents:, tax_removed_cents:),
        }
      end

      allocations
    end

    # Left out when zero, so a checkout that adds its tax on top gets the response it always got.
    def tax_in_listed_price(tax_included_cents:, tax_removed_cents:)
      { tax_included_cents:, tax_removed_cents: }.reject { |_name, cents| cents.zero? }
    end

    # The Element displays every cart line, including free lines, while prepare compares only
    # purchases that contribute money to the PaymentIntent. Sign that same chargeable subset so
    # a mixed paid/free cart does not reject an otherwise unchanged amount forever.
    def direct_listed_charge_allocations_for_token(allocations, line_items)
      return if allocations.blank? || allocations.length != line_items.length

      allocations.zip(line_items).filter_map do |allocation, line_item|
        allocation if line_item.charge_canonical_total_cents.positive?
      end
    end

    def numeric_cents(value)
      return unless value.is_a?(String) || value.is_a?(Numeric)

      value.to_d.to_i
    end

    # The browser stores a listed-currency product price as an unrounded USD float, then adds a
    # separately rounded USD tip before requesting tax. Purchase creation instead converts the
    # combined listed price and tip once. Those operations can differ by one cent, so use the
    # purchase basis whenever this request is calculating the direct-listed Element amount.
    def direct_listed_surcharge_price_cents(product:, item:)
      return unless params[:payment_details_source] == PurchasePaymentFlow::PAYMENT_ELEMENT

      currency = product.price_currency_type.to_s.downcase
      return unless params[:payment_element_mount_currency].to_s.downcase == currency
      return unless params[:payment_element_direct_listed_currency].to_s.downcase == currency

      rate = signed_direct_listed_rate(currency)
      return if rate.blank?

      listed_price_cents = numeric_cents(item[:listed_price_cents])
      listed_tip_cents = numeric_cents(item[:listed_tip_cents]) || 0
      return if listed_price_cents.nil?

      get_usd_cents(currency, listed_price_cents + listed_tip_cents, rate:)
    end

    def signed_direct_listed_rate(currency)
      return if currency.blank?

      @signed_direct_listed_rates ||= {}
      return @signed_direct_listed_rates[currency] if @signed_direct_listed_rates.key?(currency)

      @signed_direct_listed_rates[currency] = Checkout::PaymentMethodListToken.direct_listed_currency_rate(
        params[:payment_method_list_token],
        sellers: surcharge_cart_sellers,
        currency:
      )
    end

    def sellers_for_direct_listed_amount_token(allocations, line_items)
      permalinks = Array(allocations).map { _1[:permalink].to_s }
      paid_sellers = line_items.filter_map { _1.product.user if permalinks.include?(_1.permalink.to_s) }.uniq
      paid_sellers.presence || surcharge_cart_sellers
    end

    def surcharge_cart_sellers
      @surcharge_cart_sellers ||= begin
        permalinks = Array(params[:products]).filter_map do |item|
          item[:permalink] if item.is_a?(ActionController::Parameters) || item.is_a?(Hash)
        end.uniq
        Link.where(unique_permalink: permalinks).includes(:user).map(&:user).uniq
      end
    end

    def buyer_currency_charge_details(product:, item:, surcharges:)
      tax_result = surcharges.fetch(:sales_tax_result)
      full_price_cents = tax_result.listed_price_cents.to_i
      tip_cents = item[:tip_cents]
      tip_cents = tip_cents.is_a?(String) || tip_cents.is_a?(Numeric) ? tip_cents.to_i : 0
      tip_cents = tip_cents.clamp(0, [full_price_cents, 0].max)
      full_base_price_cents = full_price_cents - tip_cents

      kind, charge_base_price_cents, charge_tip_cents, later_price_cents =
        if product.is_in_preorder_state?
          ["preorder", 0, 0, full_base_price_cents]
        elsif product.native_type == Link::NATIVE_TYPE_COMMISSION
          split = commission_split(product:, item:, full_base_price_cents:, tip_cents:, rate: surcharges[:rate])
          ["commission", split[:deposit_price_cents], split[:deposit_tip_cents],
           (full_base_price_cents * (1 - Commission::COMMISSION_DEPOSIT_PROPORTION)).round]
        elsif ActiveModel::Type::Boolean.new.cast(item[:pay_in_installments]) && product.installment_plan.present?
          payments = product.installment_plan.calculate_installment_payment_price_cents(full_base_price_cents)
          ["installment", payments.first, tip_cents, payments.last]
        elsif product.is_recurring_billing?
          ["subscription", full_base_price_cents, tip_cents, full_base_price_cents]
        else
          return { charge_now: true, surcharges:, tip_cents:, kind: nil, later_price_cents: nil }
        end

      return { charge_now: false, surcharges: nil, tip_cents: 0, kind:, later_price_cents: } if kind == "preorder"

      charge_surcharges = calculate_surcharges(
        product,
        item[:quantity],
        charge_base_price_cents + charge_tip_cents,
        subscription_id: item[:subscription_id],
        recommended_by: item[:recommended_by],
        option_id: item[:option_id],
        rate: surcharges[:rate]
      )
      return if charge_surcharges.blank?

      if kind == "commission"
        completion_total_cents = commission_completion_total_cents(product:, item:, split:, charge_surcharges:, rate: surcharges[:rate])
        return if completion_total_cents.nil?
      end

      {
        charge_now: true,
        surcharges: charge_surcharges,
        tip_cents: charge_tip_cents,
        kind:,
        later_price_cents:,
        completion_total_cents:,
      }
    end

    # Mirrors the deposit Purchase and Commission#completion_display_price_cents in the listed currency
    # from the inputs the order submits, then converts each charge the way set_price_and_rate does.
    def commission_split(product:, item:, full_base_price_cents:, tip_cents:, rate:)
      proportion = Commission::COMMISSION_DEPOSIT_PROPORTION
      currency = product.price_currency_type.to_s.downcase
      listed_price_cents = currency == Currency::USD ? full_base_price_cents : numeric_cents(item[:listed_price_cents])
      deposit_tip_cents = numeric_cents(item[:deposit_tip_cents])
      deposit_tip_cents ||= (tip_cents * proportion).round if currency == Currency::USD || tip_cents.zero?
      if listed_price_cents.nil? || deposit_tip_cents.nil?
        deposit_price_cents = (full_base_price_cents * proportion).round
        deposit_tip_cents = (tip_cents * proportion).round
        return { deposit_price_cents:, deposit_tip_cents:, completion_price_cents: deposit_price_cents + deposit_tip_cents }
      end

      deposit_tip_cents = [deposit_tip_cents, 0].max
      half_cents = listed_price_cents * proportion
      # A customizable price is the submitted perceived price stored as an integer, so a half cent drops;
      # otherwise the deposit is the rounded minimum price.
      customizable = product.customizable_price? || (deposit_tip_cents.positive? && product.user.tipping_enabled?)
      principal_cents = customizable ? (half_cents + deposit_tip_cents).to_i - deposit_tip_cents : half_cents.round
      completion_principal_cents = once_per_cart_fixed_code?(product, item[:discount_code]) ? [listed_price_cents - principal_cents, 0].max : principal_cents
      deposit_total_cents = get_usd_cents(currency, principal_cents + deposit_tip_cents, rate:)
      deposit_tip_usd_cents = get_usd_cents(currency, deposit_tip_cents, rate:)
      {
        deposit_price_cents: deposit_total_cents - deposit_tip_usd_cents,
        deposit_tip_cents: deposit_tip_usd_cents,
        completion_price_cents: get_usd_cents(currency, completion_principal_cents + deposit_tip_cents, rate:),
      }
    end

    # The completion purchase computes its own tax on its own price. Commissions don't ship.
    def commission_completion_total_cents(product:, item:, split:, charge_surcharges:, rate:)
      completion_price_cents = split[:completion_price_cents]
      completion_surcharges =
        if completion_price_cents == split[:deposit_price_cents] + split[:deposit_tip_cents]
          charge_surcharges
        else
          calculate_surcharges(product, item[:quantity], completion_price_cents,
                               subscription_id: item[:subscription_id], recommended_by: item[:recommended_by],
                               option_id: item[:option_id], rate:)
        end
      return if completion_surcharges.blank?

      tax_result = completion_surcharges.fetch(:sales_tax_result)
      tax_result.price_cents.to_i + [tax_result.tax_cents.round.to_i, 0].max
    end

    # Commission#completion_price_cents bills the rest of a once-per-cart fixed discount's total
    # instead of repeating the deposit.
    def once_per_cart_fixed_code?(product, code)
      return false unless code.is_a?(String) && code.present?

      offer_code = product.find_offer_code(code: code.downcase.strip)
      offer_code.present? && offer_code.is_cents? && offer_code.once_per_cart?
    end

    def calculate_surcharges(product, quantity, price, subscription_id: nil, recommended_by: nil, option_id: nil, rate: :unset)
      # Clients that serialize numbers as strings send quantity as "3"; the shipping and tax math
      # below compares and multiplies it, so normalize it the same way item[:price] is.
      quantity = quantity.to_i if quantity.is_a?(String)

      if subscription_id.present?
        subscription = Subscription.find_by_external_id(subscription_id)
        return nil unless subscription&.original_purchase.present?
      end

      sales_tax_info = subscription&.original_purchase&.purchase_sales_tax_info
      if sales_tax_info.present?
        buyer_location = {
          postal_code: sales_tax_info.postal_code,
          country: sales_tax_info.country_code,
          ip_address: sales_tax_info.ip_address,
          state: sales_tax_info.state_code || GeoIp.lookup(sales_tax_info.ip_address)&.region_name,
        }
        buyer_vat_id = sales_tax_info.business_vat_id
        from_discover = subscription.original_purchase.was_discover_fee_charged?
      else
        buyer_location = { postal_code: params[:postal_code], country: params[:country], state: params[:state], ip_address: request.remote_ip }
        buyer_vat_id = params[:vat_id].presence

        from_discover = recommended_by.present?
      end

      # A subscription keeps the terms it was sold on.
      tax_inclusive = if subscription.present?
        subscription.original_purchase.was_priced_tax_inclusive?
      else
        TaxInclusivePricing.applies_to?(seller: product.user, country_code: buyer_location[:country])
      end

      if subscription.present?
        printed_edition = subscription.original_purchase.printed_edition?
        versions = subscription.original_purchase.variant_attributes
      else
        versions = [printed_edition_option(product, option_id)].compact
        printed_edition = versions.any? || product.printed_bundle_products.any?
      end

      # Pass the product's listed currency so each rate term is converted the same way the
      # charge path does in Purchase#calculate_shipping. Calling this with the USD default and
      # converting the summed listed cents afterward is not equivalent under rounding.
      #
      # Captured once (unless the caller already has a reading from an earlier call in this
      # same request — see the `rate:` param) so it can also be bound into a buyer-currency
      # quote token (gumroad-private#1958, Greptile review on #7149): a second independent
      # `get_rate` read for the same currency can straddle an `UpdateCurrenciesWorker` cache
      # refresh and disagree with an earlier one even within a single request.
      rate = get_rate(product.price_currency_type) if rate == :unset
      rate = nil if product.price_currency_type.to_s.downcase == Currency::USD
      shipping_rate = product.shipping_cents_to(params[:country], quantity:, printed_edition:, rate:, versions:, zip_code: params[:postal_code])
      if shipping_rate.nil? && printed_edition && !subscription && params[:country].present?
        setup_error = product.lulu_setup_error(versions:)
        return { shipping_error: setup_error.last } if setup_error

        unless product.ships_to?(params[:country], printed_edition:, versions:)
          return { shipping_error: "#{product.name} can't ship to this country. Try a different shipping address." }
        end

        error = product.lulu_shipping_error(params[:country], versions:, quantity:, zip_code: params[:postal_code])
        return { shipping_error: error.last } if error
      end
      shipping_rate ||= 0

      sales_tax_result = SalesTaxCalculator.new(product:,
                                                price_cents: price,
                                                shipping_cents: shipping_rate,
                                                quantity:,
                                                buyer_location:,
                                                buyer_vat_id:,
                                                from_discover:,
                                                tax_inclusive:,
                                                printed_edition:).calculate

      { sales_tax_result:, shipping_rate:, rate: }
    end

    def printed_edition_option(product, option_id)
      return unless option_id.is_a?(String) && BaseVariant.printed_editions_allowed?(product)

      product.current_base_variants.find_by_external_id(option_id)&.then { _1 if _1.ships_as_printed_edition? }
    end

    def available_buyer_currencies(line_items)
      products = line_items.filter_map(&:product).uniq
      unless products.present? && products.all? { Checkout::BuyerCurrencyEligibility.seller_enabled?(_1.user) }
        return [{ code: Currency::USD, label: CURRENCY_CHOICES.dig(Currency::USD, :display_format) || Currency::USD.upcase }]
      end

      codes = [Currency::USD] + CURRENCY_CHOICES.keys.map(&:to_s)
      codes.uniq.filter_map do |code|
        next unless currency_offered_for_cart?(line_items, code)

        { code:, label: (CURRENCY_CHOICES.dig(code, :display_format) || code.upcase) }
      end
    end

    def currency_offered_for_cart?(line_items, code)
      # USD is the canonical charge currency every cart can settle in, so it is always
      # offered; the gates below only decide which extra currencies join it.
      return true if code == Currency::USD

      return true if direct_listed_currency_offered_for_cart?(line_items, code)

      # A charge entirely listed in this currency uses the direct-listed lane, or stays unquoted,
      # or (won and Taiwan dollar) is quoted at its listed price when the account can settle it.
      # A mixed charge instead quotes its canonical USD total, so its already-listed lines must
      # not remove a currency that the remaining lines can settle. Grouped per seller, matching
      # how the quote is minted and honored per charge.
      return false unless Checkout::BuyerCurrencyQuote.buyer_currency_listing_quotable?(line_items:, buyer_currency: code)

      line_items.group_by { _1.product.user_id }.each_value.all? do |charge_line_items|
        converted = charge_line_items.map(&:product).reject { _1.price_currency_type.to_s.casecmp?(code.to_s) }
        next listed_price_quote_settleable?(seller: charge_line_items.first.product.user, currency: code) if converted.empty?

        converted.all? { currency_offered_for?(_1, code) }
      end
    end

    def currency_offered_for?(product, code)
      return true if code == Currency::USD
      return false if product.blank?

      buyer_currency_settleable?(
        seller: product.user,
        buyer_currency: code,
        product:,
        product_currency: product.price_currency_type
      )
    end

    def direct_listed_currency_offered_for_cart?(line_items, code)
      return false unless params[:payment_details_source] == PurchasePaymentFlow::PAYMENT_ELEMENT
      reported_currencies = [
        params[:payment_element_mount_currency],
        params[:payment_element_direct_listed_currency],
      ].filter_map { _1.to_s.downcase.presence }
      return false unless reported_currencies.include?(code.to_s.downcase)

      Checkout::BuyerCurrencyEligibility.direct_listed_line_items_eligible?(line_items:, buyer_currency: code)
    end

    def direct_listed_selector_currency_for_cart(line_items)
      currency = params[:payment_element_direct_listed_currency].to_s.downcase.presence
      return if currency.blank?

      # This capability keeps the listed option available after the Element switches to USD.
      # Prepare still validates the separately reported actual mount before creating an intent.
      currency if direct_listed_currency_offered_for_cart?(line_items, currency)
    end

    # Method-forced mounts (iDEAL/Bancontact/UPI/Pix) request the same per-line allocations
    # without the listed-card selector ramp. Do not reuse selector currency for the picker.
    def direct_listed_allocation_currency_for_cart(line_items)
      selector = direct_listed_selector_currency_for_cart(line_items)
      return selector if selector.present?

      currency = params[:payment_element_direct_listed_currency].to_s.downcase.presence
      return if currency.blank?
      return unless params[:payment_details_source] == PurchasePaymentFlow::PAYMENT_ELEMENT
      return unless params[:payment_element_mount_currency].to_s.downcase == currency
      return unless Checkout::BuyerCurrencyEligibility::FORCED_CURRENCY_PAYMENT_METHODS.value?(currency)
      return unless Checkout::BuyerCurrencyEligibility.direct_listed_line_items_eligible?(
        line_items:,
        buyer_currency: currency,
        require_listed_direct_charge: false
      )

      currency
    end
end
