# frozen_string_literal: true

class Checkout::PaypalOneTimeOrder
  class NotEligible < StandardError; end

  CURRENCY = "usd"

  Result = Struct.new(:order_id, :total_cents, keyword_init: true)

  def initialize(product:, price_cents:, quantity:, buyer_location:, has_vat_id: false,
                 has_affiliate: false, was_recommended: false)
    @product = product
    @price_cents = price_cents.to_i
    @quantity = quantity.to_i
    @buyer_location = buyer_location
    @has_vat_id = has_vat_id
    @has_affiliate = has_affiliate
    @was_recommended = was_recommended
  end

  def create!
    validate_eligibility!

    order_id = PaypalChargeProcessor.create_one_time_order(
      product:,
      price_cents_usd: price_cents,
      tax_cents_usd: 0,
      fee_cents_usd: platform_fee_cents,
      quantity:,
    )

    Result.new(order_id:, total_cents: price_cents)
  end

  private
    attr_reader :product, :price_cents, :quantity, :buyer_location, :has_vat_id, :has_affiliate,
                :was_recommended

    def validate_eligibility!
      # One unit, one immediate charge, priced straight off the product: that is the shape whose
      # total and Gumroad fee this service can reproduce exactly.
      raise NotEligible, "Only a single one-time purchase can use a PayPal order" unless quantity == 1
      raise NotEligible, "PayPal order requires a positive price" unless price_cents.positive?
      raise NotEligible, "Price is above the PayPal maximum" if price_cents > PaypalChargeProcessor::MAX_CHARGE_USD_CENTS
      raise NotEligible, "PayPal orders are USD-only" unless product.price_currency_type.to_s.casecmp?(CURRENCY)
      raise NotEligible, "Recurring products need a saved PayPal agreement" if product.is_recurring_billing?
      raise NotEligible, "Preorders need a saved PayPal agreement" if product.is_in_preorder_state?
      raise NotEligible, "Commission products need a saved PayPal agreement" if product.native_type == Link::NATIVE_TYPE_COMMISSION
      raise NotEligible, "PayPal orders do not collect a shipping address" if product.is_physical
      raise NotEligible, "Business VAT ids need the billing-agreement flow" if has_vat_id
      # An affiliate credit changes the fee the purchase records, so the order's platform fee
      # would disagree with it.
      raise NotEligible, "Affiliate sales need the billing-agreement flow" if has_affiliate
      raise NotEligible, "Recommended sales need the billing-agreement flow" if was_recommended
      raise NotEligible, "Sales tax needs the billing-agreement flow" if tax_cents.positive?
      raise NotEligible, "PayPal is not available for this product" unless paypal_available_for_product?

      merchant_account = product.user.merchant_account(PaypalChargeProcessor.charge_processor_id)
      raise NotEligible, "Seller cannot receive PayPal payments" if merchant_account.blank?
      raise NotEligible, "PayPal orders need a USD merchant account" unless merchant_account.currency.to_s.casecmp?(CURRENCY)
    end

    def paypal_available_for_product?
      return false if Feature.active?(:disable_paypal_sales)
      return false if Feature.active?(:disable_nsfw_paypal_connect_sales) && product.hides_paypal_as_adult?
      return false if Feature.active?(:disable_paypal_connect_sales)

      product.user.native_paypal_payment_enabled?
    end

    # Mirrors Purchase#calculate_fees for a direct sale charged on the seller's own PayPal
    # merchant account: the seller's rate plus Gumroad's fixed per-sale fee, and no processor fee
    # because Gumroad's own merchant account is not involved. Purchase#total_transaction_amount_for_gumroad_cents
    # is what the capture path puts on every other PayPal order, so this keeps Gumroad's cut
    # identical between the two flows.
    def platform_fee_cents
      user = product.user
      fee_per_thousand = if user.custom_fee_per_thousand.present?
        user.custom_fee_per_thousand
      elsif user.waive_gumroad_fee_on_new_sales?
        0
      elsif user.high_volume_seller_fee?
        User::HIGH_VOLUME_FEE_PER_THOUSAND
      else
        Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND
      end

      (price_cents * fee_per_thousand / 1000.0).round + Purchase::GUMROAD_FIXED_FEE_CENTS
    end

    def tax_cents
      tax_result.tax_cents.round.to_i
    end

    def tax_result
      @tax_result ||= SalesTaxCalculator.new(
        product:,
        price_cents:,
        shipping_cents: 0,
        quantity:,
        buyer_location:,
        buyer_vat_id: nil,
        from_discover: false,
      ).calculate
    end
end
