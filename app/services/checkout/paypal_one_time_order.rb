# frozen_string_literal: true

# Builds the PayPal order a one-time checkout approves.
#
# Checkout's PayPal button otherwise opens a billing agreement — a saved payment agreement — and
# PayPal will not open one against a PayPal balance with no card behind it, so a buyer paying from
# balance is told to add a card before they can pay. A one-time purchase needs no saved
# instrument, so it can run on PayPal's plain order flow instead: the buyer approves an order for
# the total and the existing `paypal_order_id` charge path captures it in the request that creates
# the purchase.
#
# The order is built here rather than in the browser because an order decides where the money
# goes: `payee.merchant_id` is the seller's PayPal account and `platform_fees` is Gumroad's cut.
# A buyer-authored order would choose both, which is why the 2022 version of this flow was
# removed (antiwork/gumroad-private#2008). Every amount below is derived from the product row and
# the buyer's location; the only thing the request contributes is the price the buyer was shown,
# which is the line price they chose — a variant and a pay-what-you-want amount both move it off
# the base price. Checkout refuses to let the buyer approve a total that differs from the one on
# screen, and the purchase charges its own numbers, so a price the order should not have taken
# fails at capture instead of paying out.
#
# Eligibility is deliberately narrow: the order charges exactly the product's price, with no tax,
# tip, shipping, discount, affiliate credit or recommendation. Those are the shapes where this
# service can prove the order's total and Gumroad's platform fee equal what the purchase will
# record, because with no tax and no affiliate the purchase's own numbers are `price_cents` and
# `fee_cents`. Anything else keeps the billing-agreement flow it uses today.
#
# The capture path checks the approved amount against the purchase it is charging
# (`PaypalChargeProcessor#ensure_captured_amount_matches!`) and reverses a mismatch, so a cart
# this service misjudges fails the purchase rather than charging the wrong amount. Checkout
# additionally compares the returned total with the total on screen before the buyer approves
# anything.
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
      raise NotEligible, "PayPal orders are USD-only" unless product.price_currency_type.to_s.casecmp?(CURRENCY)
      raise NotEligible, "Recurring products need a saved PayPal agreement" if product.is_recurring_billing?
      raise NotEligible, "Preorders need a saved PayPal agreement" if product.is_in_preorder_state?
      raise NotEligible, "Commission products need a saved PayPal agreement" if product.native_type == Link::NATIVE_TYPE_COMMISSION
      raise NotEligible, "Installment plans need a saved PayPal agreement" if product.installment_plan.present?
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
      return false if Feature.active?(:disable_nsfw_paypal_connect_sales) && product.rated_as_adult?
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
