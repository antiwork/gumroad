# frozen_string_literal: true

# Prepares a client-confirm charge by inspecting the ConfirmationToken before creating the
# unconfirmed PaymentIntent.
class Order::PreparePaymentIntentService
  include Order::ResponseHelpers

  # The browser's resolved card country is more trustworthy than a client-supplied field.
  CARD_COUNTRY_SOURCE = "stripe"
  LINK_WALLET_TYPE = "link"
  # The direct-listed amount token fields compared exactly at prepare: what the buyer agreed to
  # (price, tip) plus the deterministic shipping rate. Tax is deliberately absent; only the total
  # it feeds is checked, and only for increases. See #direct_listed_allocations_match?.
  DIRECT_LISTED_AMOUNT_COMPARED_FIELDS = %w[permalink price_cents tip_cents shipping_cents].freeze
  GENERIC_CHARGE_ERROR = "There is a temporary problem, please try again (your card was not charged)."
  WALLET_UNAVAILABLE_MESSAGE = "Apple Pay and Google Pay aren't available for this purchase right now. Please pay with a card instead (you were not charged)."
  # A Klarna amount-window rejection is deterministic — retrying Klarna on the same cart can
  # never succeed — so it must not reuse the retry-oriented generic message above. Tell the
  # buyer the one action that works: pick a different payment method.
  KLARNA_AMOUNT_INELIGIBLE_MESSAGE = "This order's total is outside the amount Klarna supports. Please choose a different payment method (you have not been charged)."
  PIX_PAYMENT_METHOD_TYPE = Checkout::PaymentMethodResolver::PIX_PAYMENT_METHOD_TYPE
  # Same reasoning as the Klarna message above: a Pix amount-window rejection is deterministic for
  # this cart, so telling the buyer to try again would send them in a loop.
  PIX_AMOUNT_INELIGIBLE_MESSAGE = "This order's total is outside the amount Pix supports. Please choose a different payment method (you have not been charged)."
  MULTIBANCO_AMOUNT_INELIGIBLE_MESSAGE = "This order's total is outside the amount Multibanco supports. Please choose a different payment method (you have not been charged)."
  MULTIBANCO_LIMITED_INVENTORY_MESSAGE = "Multibanco is not available for limited-quantity products. Please choose a different payment method (you have not been charged)."
  MB_WAY_AMOUNT_INELIGIBLE_MESSAGE = "This order's total is outside the amount MB WAY supports. Please choose a different payment method (you have not been charged)."
  UPI_AUTOPAY_AMOUNT_INELIGIBLE_MESSAGE = "This membership's maximum recurring total exceeds the INR 15,000 UPI Autopay limit. Please choose a card instead (you have not been charged)."
  UPI_MANDATE_DESCRIPTION = "Gumroad membership"
  # Cross-border Pix: Stripe's default (`never`) marks the buyer up 3.5%. `always` keeps the
  # banking-app amount equal to checkout's quote; we recover IOF from the seller
  # (Purchase::PIX_IOF_FEE_PER_THOUSAND). Sent on every cross-border Pix intent, including
  # direct charges to non-BR connected accounts (seller settles IOF; we bill no fee).
  # Withheld only for a Brazilian connected account — see #pix_iof_applies?.
  PIX_AMOUNT_INCLUDES_IOF = "always"
  # Stripe's default is 4 hours. Ours is 30 minutes: the purchase stays in_progress until
  # settlement, so a key that outlives the session is worse than a clean expiry. Also near
  # the abandonment worker's horizon.
  PIX_EXPIRES_AFTER_SECONDS = 30.minutes.to_i

  def initialize(order:, params:, confirmation_token:)
    @order = order
    @params = params
    @confirmation_token = confirmation_token
    @responses = {}
  end

  def perform
    mark_free_or_test_purchases_successful
    return responses if purchases_to_charge.empty?

    # Browser confirmation applies one intent to the order. A restart already has its own.
    if order.purchases.any? { _1.in_progress? && _1.processor_payment_intent.present? }
      fail_purchases_with("Finish the pending payment first. Then try these items again.")
      return responses
    end

    return responses if block_invalid_buyer_currency_quote_signature
    return responses if block_unexpected_buyer_currency_quote
    return responses if block_multiple_sellers
    return responses if block_add_ons_without_main_purchase
    return responses if block_unverifiable_remount_method_list
    return responses if block_ineligible_for_client_confirm
    return responses if block_purchases_with_blocked_customer_emails

    preview = retrieve_payment_method_preview
    return responses if preview.nil?

    apply_previewed_card_country(preview)
    return responses if block_tax_location_mismatch
    return responses if block_chargeback_ring_signal
    return responses if block_unsupported_recurring_payment_method
    return responses if block_region_locked_payment_method_country_mismatch
    return responses if block_purchasing_power_parity_mismatches

    prepare_unconfirmed_charge
    responses
  rescue => e
    # A partial failure (e.g. a merchant account missing its Charge Processor Merchant ID) must
    # leave every purchase in a terminal state with a buyer-facing error, not stuck in_progress.
    Rails.logger.error("Error preparing client-confirm charge for order #{order.id}: #{e.class} => #{e.message} => #{e.backtrace&.first(15)&.join("\n")}")
    fail_purchases_with(GENERIC_CHARGE_ERROR)
    # Best-effort and last: the cleanup writes to the database, so if the original error was
    # database trouble it can raise too. Swallow any cleanup failure so the caller still gets
    # the buyer-facing error responses built above instead of an unhandled exception — leftover
    # presentment rows are harmless because nothing reads them for a charge that never settled.
    begin
      cleanup_prepare_time_presentment_records
    rescue => cleanup_error
      ErrorNotifier.notify(cleanup_error, order_id: order.id)
    end
    responses
  ensure
    free_or_test_purchases.select(&:dependent_free_add_on?).each do |purchase|
      responses[line_item_uid_for(purchase)] = free_add_on_response(purchase)
    end
  end

  private
    attr_reader :order, :params, :confirmation_token, :responses

    def purchases_to_charge
      @purchases_to_charge ||= order.purchases.select do |purchase|
        purchase.in_progress? && purchase.errors.empty? &&
          !purchase.free_purchase? && !purchase.is_test_purchase? &&
          !purchase.is_free_trial_purchase? && !purchase.is_preorder_authorization? && purchase.processor_payment_intent.nil?
      end
    end

    def mark_free_or_test_purchases_successful
      free_or_test_purchases.each do |purchase|
        next if purchase.dependent_free_add_on?
        Purchase::MarkSuccessfulService.new(purchase).perform
        responses[line_item_uid_for(purchase)] = purchase.purchase_response
      end
    end

    # Captured before marking (while still in_progress) so build_charge can add them to the seller's
    # charge, mirroring Order::ChargeService so the finalize receipt covers free items too.
    def free_or_test_purchases
      @free_or_test_purchases ||= order.purchases.select do |purchase|
        purchase.in_progress? && (purchase.free_purchase? || (purchase.is_test_purchase? && !purchase.is_preorder_authorization?))
      end
    end

    # The client-confirmed charge includes this seller's free/test purchases for receipts even
    # though they do not contribute to its amount. Keep them in the currency/method-set basis too:
    # the Payment Element saw every cart item, so omitting a free item here could create an intent
    # in a different currency from the Element that minted the ConfirmationToken.
    def charge_purchases
      @charge_purchases ||= purchases_to_charge + free_or_test_purchases.select { _1.seller_id == seller.id }
    end

    def block_add_ons_without_main_purchase
      add_ons = purchases_to_charge.select { _1.add_on_main_purchase_ids.present? }
      return false if add_ons.empty?

      # An unfinished trial or a separate membership restart is outside this PaymentIntent.
      eligible_ids = order.purchases.filter_map do |purchase|
        purchase.id if purchase.purchase_state.in?(Purchase::ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH) || purchase.purchase_state == "test_successful"
      end
      eligible_ids.concat(purchases_to_charge.map(&:id))
      return false if add_ons.all? { _1.add_on_main_purchase_ids.intersect?(eligible_ids) }

      fail_purchases_with("Buy the required product first. Then try this add-on again.")
      true
    end

    # One ConfirmationToken funds one PaymentIntent, so re-check the single-seller constraint
    # server-side before charging a crafted cart.
    def block_multiple_sellers
      return false if purchases_to_charge.map(&:seller_id).uniq.one?

      Rails.logger.error("Multi-seller client-confirm prepare blocked for order #{order.id}")
      fail_purchases_with(GENERIC_CHARGE_ERROR)
      true
    end

    # A remounted USD-priced cart's method list lives on the signed token (`quoted_types` /
    # `inr_types`). Re-resolving from the USD cart cannot reconstruct it. Direct-listed and
    # method-forced listings already priced in the mount currency can still re-resolve.
    def block_unverifiable_remount_method_list
      reported = reported_element_mount_currency
      return false if reported.blank? || reported == Checkout::StripePaymentPresenter::CLIENT_CONFIRM_CURRENCY
      return false if issued_payment_method_types.present?
      return false if remount_method_list_reconstructable_from_cart?(reported)

      Rails.logger.error("Client-confirm prepare cannot reconstruct a signed #{reported} method list for order #{order.id}; failing closed rather than re-resolving the USD cart")
      fail_purchases_with(GENERIC_CHARGE_ERROR)
      true
    end

    # Cart shape alone answers reconstructability. The direct-listed eligibility decision is
    # not usable this early: merchant accounts resolve later (resolve_merchant_account_and_fees),
    # so consulting it here reads a nil account, refuses at :unsupported_processor, and — being
    # memoized — would poison every later use. A cart priced in the mount currency re-resolves
    # its method list; when direct-listed eligibility then refuses, the presentment gates
    # downstream still fail the order closed.
    def remount_method_list_reconstructable_from_cart?(currency)
      charge_purchases.map { _1.link.price_currency_type.to_s.downcase }.uniq == [currency]
    end

    # Reject malformed quote tokens before making a Stripe request. Full seller, account,
    # currency, and amount verification runs after the purchases and fees are resolved.
    def block_invalid_buyer_currency_quote_signature
      quote_token = params[:buyer_currency_quote].presence
      return false if quote_token.blank?
      return false if Checkout::BuyerCurrencyQuote.quoted_currency_hint(quote_token).present?

      Rails.logger.error("Client-confirm prepare received an invalid buyer_currency_quote for order #{order.id}")
      purchases_to_charge.each { |purchase| purchase.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID }
      fail_purchases_with(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
      true
    end

    # The browser sends a buyer-currency quote token when checkout displayed local-currency
    # totals. A USD-mounted client-confirm Element cannot honor that token, so accepting one
    # would charge a different amount than the buyer saw. An Element remounted in a forced
    # currency (USD listing + UPI in INR) *can* honor it — prepare must reuse that quote
    # rather than minting a second rate. Failing with the quote-invalid error code makes the
    # checkout cancel, re-fetch surcharges, and re-run the display gates.
    def block_unexpected_buyer_currency_quote
      return false if params[:buyer_currency_quote].blank?
      reported = reported_element_mount_currency
      return false if reported.present? && reported != Checkout::StripePaymentPresenter::CLIENT_CONFIRM_CURRENCY

      Rails.logger.error("Client-confirm prepare received a buyer_currency_quote on a USD mount for order #{order.id}")
      purchases_to_charge.each { |purchase| purchase.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID }
      fail_purchases_with(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
      true
    end

    # The charge path — not the browser — is the authority on client-confirm eligibility. Re-check the
    # cart shape server-side so a crafted #prepare (a recurring/commission/connect cart the endpoint
    # otherwise doesn't gate), or one the presenter mounted from different signals, is rejected with a
    # logged reason instead of building a deferred intent with no valid payment_method_types.
    def block_ineligible_for_client_confirm
      return false if payment_method_resolution.client_confirm_eligible?

      Rails.logger.error("Client-confirm ineligible cart blocked for order #{order.id}: #{payment_method_resolution.fallback_reason}")
      fail_purchases_with(GENERIC_CHARGE_ERROR)
      true
    end

    def retrieve_payment_method_preview
      if confirmation_token.blank?
        fail_purchases_with(GENERIC_CHARGE_ERROR)
        return
      end

      Stripe::ConfirmationToken.retrieve(confirmation_token, confirmation_token_request_options).payment_method_preview
    rescue Stripe::StripeError => e
      Rails.logger.error("Error retrieving ConfirmationToken for order #{order.id}: #{e.class} => #{e.message} => #{e.backtrace&.first(15)&.join("\n")}")
      stamp_stripe_error_details(e)
      fail_purchases_with(GENERIC_CHARGE_ERROR)
      nil
    end

    def confirmation_token_request_options
      { stripe_account: payment_method_resolution.stripe_connect_account_id }.compact
    end

    def apply_previewed_card_country(preview)
      # Remember which payment method the buyer actually picked in the Payment Element:
      # a method-forced local method (iDEAL/Bancontact) changes the currency the deferred
      # intent must be created in (see client_confirm_presentment_for).
      @previewed_payment_method_type = preview[:type]
      # Apple Pay or Google Pay. Link can also hand over a card and name itself as the wallet, but it
      # sits on the card form and opens no payment sheet, so it is an ordinary card here.
      wallet_type = preview[:card]&.[](:wallet)&.[](:type)
      @previewed_wallet = preview[:card]&.[](:wallet).present? && wallet_type != LINK_WALLET_TYPE
      country = previewed_country(preview)
      purchases_to_charge.each do |purchase|
        purchase.card_country = country
        purchase.card_country_source = CARD_COUNTRY_SOURCE
        # Record the selected method now, before fees are computed, for the methods whose fees
        # depend on it: a Pix purchase carries the Brazilian IOF component (see
        # Purchase::PIX_IOF_FEE_PER_THOUSAND), so calculate_fees has to know it is a Pix payment
        # before the intent amount is derived from it. Stripe re-confirms the method from the
        # settled charge afterwards (Purchase::FinalizeConfirmedChargeService), so this is a
        # pre-charge seed rather than the final word. Left untouched for other methods, which
        # record card_type from the confirmed charge exactly as before.
        purchase.card_type = CardType::PIX if pix_selected?
        purchase.card_type = CardType::UPI if upi_selected?
      end
    end

    # Stripe-owned funding country only (card, or the method preview block for wallets — also
    # the sepa_debit.country hook). Region-locked methods (Cash App/ACH → US, UPI → IN, Pix → BR)
    # expose no country: Stripe only funds them from a local account, so the lock IS the funding
    # country. Never billing_details (checkout-form input; spoofs PPP). Nil fails closed.
    # [] not readers: Stripe::StripeObject raises on a missing attribute.
    def previewed_country(preview)
      card_country = preview[:card]&.[](:country)
      return card_country if card_country.present?

      method_type = preview[:type]
      return nil if method_type.blank?

      method_country = preview[method_type.to_sym]&.[](:country)
      return method_country if method_country.present?

      region_locked_country(method_type)
    end

    # The resolver's country gate decides what the browser may render, but a stale or crafted
    # ConfirmationToken can reach prepare after that decision. Enforce the same lock against the
    # purchase's server-owned GeoIP country before the selected method is appended to the intent.
    def block_region_locked_payment_method_country_mismatch
      required_country = buyer_country_lock(@previewed_payment_method_type)
      return false if required_country.blank? || buyer_country_alpha2 == required_country

      Rails.logger.error("Region-locked #{@previewed_payment_method_type} payment blocked for order #{order.id}: buyer country #{buyer_country_alpha2.inspect} does not match #{required_country}")
      fail_purchases_with(GENERIC_CHARGE_ERROR)
      true
    end

    # Klarna is US-only in v1 but lives outside US_LOCKED_PAYMENT_METHOD_TYPES: that constant
    # also feeds previewed_country's PPP fallback, and Klarna's funding country is not
    # verifiable pre-charge. Still lock here so a non-US Klarna token fails closed before the
    # intent is created. Unknown GeoIP fails closed, matching the resolver.
    def buyer_country_lock(method_type)
      return Checkout::PaymentMethodResolver::KLARNA_SUPPORTED_BUYER_COUNTRY if method_type == Checkout::PaymentMethodResolver::KLARNA_PAYMENT_METHOD_TYPE

      region_locked_country(method_type)
    end

    def region_locked_country(method_type)
      return Checkout::PaymentMethodResolver::US_ALPHA2 if Checkout::PaymentMethodResolver::US_LOCKED_PAYMENT_METHOD_TYPES.include?(method_type)
      return Checkout::PaymentMethodResolver::IN_ALPHA2 if Checkout::PaymentMethodResolver::IN_LOCKED_PAYMENT_METHOD_TYPES.include?(method_type)
      return Checkout::PaymentMethodResolver::BR_ALPHA2 if Checkout::PaymentMethodResolver::BR_LOCKED_PAYMENT_METHOD_TYPES.include?(method_type)
      return Checkout::PaymentMethodResolver::PL_ALPHA2 if Checkout::PaymentMethodResolver::PL_LOCKED_PAYMENT_METHOD_TYPES.include?(method_type)
      return Checkout::PaymentMethodResolver::PT_ALPHA2 if Checkout::PaymentMethodResolver::PT_LOCKED_PAYMENT_METHOD_TYPES.include?(method_type)

      nil
    end

    def pix_selected?
      @previewed_payment_method_type == PIX_PAYMENT_METHOD_TYPE
    end

    def upi_selected?
      @previewed_payment_method_type == Checkout::PaymentMethodResolver::UPI_PAYMENT_METHOD_TYPE
    end

    # Recurring UPI enrollment persists only card and UPI methods after capture. Reject a stale or
    # crafted wallet token before creating an intent so fulfillment cannot fail after money moves.
    def block_unsupported_recurring_payment_method
      return false unless recurring_upi_registration?
      return false if @previewed_payment_method_type.in?(%w[card upi])

      Rails.logger.info("UPI Autopay registration blocked for order #{order.id}: #{@previewed_payment_method_type.inspect} cannot be saved for renewals")
      fail_purchases_with(GENERIC_CHARGE_ERROR)
      true
    end

    def block_purchasing_power_parity_mismatches
      purchases_to_charge.each(&:validate_purchasing_power_parity)
      fail_all_purchases_when_any_errored
    end

    # Stripe checks Klarna's window against the FINAL charged amount (tax/tips/shipping), not
    # the pre-tax total the presenter and resolver share so the Element's method list matches
    # the intent's. A cart that mounted Klarna can cross the cap once tax lands — fail closed
    # here before the intent exists. (Other methods: klarna is dropped in
    # intent_payment_method_types.) After resolve_merchant_account_and_fees: amount_cents
    # needs the recomputed fees.
    def block_klarna_final_amount_outside_window
      return false unless @previewed_payment_method_type == Checkout::PaymentMethodResolver::KLARNA_PAYMENT_METHOD_TYPE
      return false if klarna_final_amount_within_window?

      Rails.logger.error("Klarna payment blocked for order #{order.id}: final charged amount #{amount_cents} is outside Stripe's Klarna USD window")
      fail_purchases_with(KLARNA_AMOUNT_INELIGIBLE_MESSAGE)
      true
    end

    # The final charged USD total sits inside Stripe's Klarna window. This is the intent-amount
    # check (what Stripe validates at create/confirm); the resolver's cart_total_usd_cents gate
    # is the display-parity check on the pre-tax basis. Both must pass for klarna to ride an intent.
    def klarna_final_amount_within_window?
      amount_cents >= Checkout::PaymentMethodResolver::KLARNA_MIN_USD_CHARGE_CENTS &&
        amount_cents <= Checkout::PaymentMethodResolver::KLARNA_MAX_USD_CHARGE_CENTS
    end

    # Stripe enforces Pix's transaction window at confirm, and a cart outside it can never succeed
    # with Pix no matter how many times the buyer retries — so fail the order closed here, before
    # any intent exists, with a message that names the one action that works. Same shape as the
    # Klarna gate above; the difference is that a Pix ConfirmationToken can only ever confirm as
    # Pix, so there is no "silently drop the method and let their card through" branch.
    def block_pix_amount_outside_window(presentment)
      return false unless pix_selected?

      # Pix always has a BRL presentment; a missing one is our state being wrong (typically
      # buyer-currency flags off + a token minted before rollback), not a cart the buyer can
      # fix. Fail closed with the generic retry message. Do not tag PIX_AMOUNT_OUTSIDE_WINDOW:
      # monitoring watches that for real carts outside Stripe's window.
      if presentment.blank?
        Rails.logger.error("Pix payment blocked for order #{order.id}: no BRL presentment record exists at prepare time, so the presentment layer did not run for this Pix cart (most likely the seller's buyer-currency flags are off)")
        cleanup_prepare_time_presentment_records
        fail_purchases_with(GENERIC_CHARGE_ERROR)
        return true
      end

      return false if pix_amount_within_window?(presentment)

      Rails.logger.error("Pix payment blocked for order #{order.id}: charged amount #{amount_cents} USD cents / #{presentment.presentment_total_cents} presentment cents is outside Stripe's Pix window")
      purchases_to_charge.each { _1.error_code = PurchaseErrorCode::PIX_AMOUNT_OUTSIDE_WINDOW if _1.error_code.blank? }
      # The snapshot belongs to an intent that will never exist, so drop it rather than orphaning it.
      cleanup_prepare_time_presentment_records
      fail_purchases_with(PIX_AMOUNT_INELIGIBLE_MESSAGE)
      true
    end

    # Each of Stripe's two Pix bounds is compared against the amount already denominated in that
    # bound's own currency: the 0.50 BRL floor against the BRL presentment total the intent is
    # created with, and the 3,000 USD ceiling against the canonical USD total. Nothing is converted,
    # so no FX rate can drift the answer. Callers guarantee a presentment exists — the blank case is
    # handled as an internal fault by block_pix_amount_outside_window above.
    def pix_amount_within_window?(presentment)
      presentment.presentment_total_cents >= Checkout::PaymentMethodResolver::PIX_MIN_BRL_CHARGE_CENTS &&
        amount_cents <= Checkout::PaymentMethodResolver::PIX_MAX_USD_CHARGE_CENTS
    end

    # The browser filters its displayed amount; the final EUR intent amount includes tax and fees.
    def block_multibanco_amount_outside_window(presentment)
      return false unless @previewed_payment_method_type == Checkout::PaymentMethodResolver::MULTIBANCO_PAYMENT_METHOD_TYPE

      # The page left Multibanco off capped carts; this catches a stale page or a crafted token.
      if limited_inventory_cart?
        Rails.logger.info("Multibanco payment blocked for order #{order.id}: the cart has a capped product")
        cleanup_prepare_time_presentment_records
        fail_purchases_with(MULTIBANCO_LIMITED_INVENTORY_MESSAGE)
        return true
      end

      if presentment.blank?
        Rails.logger.error("Multibanco payment blocked for order #{order.id}: no EUR presentment record exists at prepare time")
        cleanup_prepare_time_presentment_records
        fail_purchases_with(GENERIC_CHARGE_ERROR)
        return true
      end

      amount = presentment.presentment_total_cents
      return false if amount.between?(Checkout::PaymentMethodResolver::MULTIBANCO_MIN_EUR_CHARGE_CENTS,
                                      Checkout::PaymentMethodResolver::MULTIBANCO_MAX_EUR_CHARGE_CENTS)

      Rails.logger.error("Multibanco payment blocked for order #{order.id}: #{amount} EUR cents is outside Stripe's window")
      cleanup_prepare_time_presentment_records
      fail_purchases_with(MULTIBANCO_AMOUNT_INELIGIBLE_MESSAGE)
      true
    end

    def block_mb_way_amount_outside_window(presentment)
      return false unless @previewed_payment_method_type == Checkout::PaymentMethodResolver::MB_WAY_PAYMENT_METHOD_TYPE

      if presentment.blank?
        Rails.logger.error("MB WAY payment blocked for order #{order.id}: no EUR presentment record exists at prepare time")
        cleanup_prepare_time_presentment_records
        fail_purchases_with(GENERIC_CHARGE_ERROR)
        return true
      end

      amount = presentment.presentment_total_cents
      return false if amount.between?(Checkout::PaymentMethodResolver::MB_WAY_MIN_EUR_CHARGE_CENTS,
                                      Checkout::PaymentMethodResolver::MB_WAY_MAX_EUR_CHARGE_CENTS)

      Rails.logger.error("MB WAY payment blocked for order #{order.id}: charged amount #{amount} EUR cents is outside Stripe's window")
      cleanup_prepare_time_presentment_records
      fail_purchases_with(MB_WAY_AMOUNT_INELIGIBLE_MESSAGE)
      true
    end

    # Apply UPI's cap to the renewal-aware maximum, not only today's discounted signup charge.
    # Card remains usable because prepare narrows its ConfirmationToken to a card-only intent.
    def block_upi_autopay_amount_outside_window(presentment)
      return false unless recurring_upi_registration? && upi_selected?

      mandate_amount_cents = upi_mandate_amount_cents(presentment)
      return false if mandate_amount_cents.present? && mandate_amount_cents <= Checkout::PaymentMethodResolver::UPI_RECURRING_MAX_INR_CENTS

      Rails.logger.info("UPI Autopay registration blocked for order #{order.id}: maximum INR debit #{mandate_amount_cents.inspect} is outside Stripe's recurring window")
      purchases_to_charge.each { _1.error_code = PurchaseErrorCode::UPI_AUTOPAY_AMOUNT_OUTSIDE_WINDOW if _1.error_code.blank? }
      cleanup_prepare_time_presentment_records
      fail_purchases_with(UPI_AUTOPAY_AMOUNT_INELIGIBLE_MESSAGE)
      true
    end

    def upi_mandate_amount_cents(presentment)
      return if presentment.blank? || presentment.presentment_currency != Currency::INR
      return unless amount_cents.positive?

      canonical_maximum_cents = purchases_to_charge.first.mandate_maximum_amount_cents
      return unless canonical_maximum_cents.to_i.positive?

      [
        Rational(canonical_maximum_cents * presentment.presentment_total_cents, amount_cents).ceil,
        presentment.presentment_total_cents,
      ].max
    end

    def upi_payment_method_options(presentment)
      return unless recurring_upi_registration? && upi_selected?

      {
        upi: {
          mandate_options: {
            amount: upi_mandate_amount_cents(presentment),
            amount_type: "maximum",
            description: UPI_MANDATE_DESCRIPTION,
          }
        }
      }
    end

    # Preserve the existing RBI e-mandate contract when card is selected from the same Element.
    def recurring_indian_card_payment_method_options(presentment)
      return unless recurring_upi_registration?
      return unless @previewed_payment_method_type == "card"
      return unless purchases_to_charge.first.card_country == Compliance::Countries::IND.alpha2

      maximum_amount_cents = upi_mandate_amount_cents(presentment)
      return unless maximum_amount_cents.present?

      {
        card: {
          mandate_options: {
            reference: StripeChargeProcessor::MANDATE_PREFIX + purchases_to_charge.first.external_id,
            amount_type: "maximum",
            amount: maximum_amount_cents,
            start_date: Time.current.to_i,
            interval: "sporadic",
            supported_types: ["india"],
          }
        }
      }
    end

    def deferred_payment_method_options(presentment, method_types)
      [
        pix_payment_method_options,
        upi_payment_method_options(presentment),
        recurring_indian_card_payment_method_options(presentment),
        card_three_d_secure_payment_method_options,
        (Checkout::ClientConfirmSaveCard::PAYMENT_METHOD_OPTIONS if save_card_for_buyer?),
        ach_payment_method_options(method_types),
      ].compact.reduce({}) do |options, method_options|
        options.deep_merge(method_options)
      end.presence
    end

    # ACH is a delayed-notification method: automatic (the Stripe default) lets the buyer fall
    # back to manual account entry plus microdeposits, which finishes asynchronously DAYS later,
    # while this intent's client-confirm lane has no pending state and no buyer-visible next step
    # (see gumroad-private#2502). Require instant verification through Financial Connections so a
    # buyer either links a verified bank account now or stays on card. Stripe rejects manual entry
    # outright under this option ("Payment method data is not allowed when
    # payment_method_options[us_bank_account][verification_method]=instant is used"), so there is
    # no half-verified state left to leak. Only sent when the intent actually lists the method.
    def ach_payment_method_options(method_types)
      return nil unless method_types.include?(Checkout::PaymentMethodResolver::ACH_PAYMENT_METHOD_TYPE)

      { us_bank_account: { verification_method: "instant" } }
    end

    # The buyer confirms this intent in the browser, so the Payment Element can run
    # the challenge. Card-scoped: Stripe rejects card options on an intent that
    # does not offer card.
    def card_three_d_secure_payment_method_options
      return unless @previewed_payment_method_type == "card"
      return unless Checkout::ThreeDSecure.request?(seller)

      Checkout::ThreeDSecure::REQUEST_PARAMS[:payment_method_options]
    end

    # Stripe rejects options for a method the intent doesn't list, so only when Pix was
    # actually picked. amount_includes_iof only on cross-border Pix (#pix_iof_applies?) —
    # sending it on a domestic-BR charge asks Stripe to price a tax that does not exist and
    # fails the whole intent create (takes card down with it). expires_after_seconds is
    # unconditional: how long we hold the purchase open, not who settles.
    def pix_payment_method_options
      return nil unless pix_selected?

      pix_options = { expires_after_seconds: PIX_EXPIRES_AFTER_SECONDS }
      pix_options[:amount_includes_iof] = PIX_AMOUNT_INCLUDES_IOF if pix_iof_applies?

      { pix: pix_options }
    end

    # Cross-border Pix (IOF applies). The only exception is a direct charge on a Brazilian
    # connected account. Keyed on account COUNTRY, not owner — not the same question as
    # Purchase#pix_iof_fee_per_thousand (tax exists vs Gumroad absorbed it). They part on a
    # non-BR connected account: option is sent, no fee billed back. Nil merchant account is
    # the platform, outside Brazil.
    def pix_iof_applies?
      !merchant_account&.is_a_brazilian_stripe_connect_account?
    end

    def block_tax_location_mismatch
      # wallet_payment is transient, so it is gone on the purchases reloaded for this request.
      purchases_to_charge.each { _1.wallet_payment = wallet_payment? }
      refused = purchases_to_charge.reject(&:verify_deferred_tax_location).first
      return false if refused.nil?

      purchases_to_charge.each { _1.error_code = PurchaseErrorCode::TAX_VALIDATION_FAILED }
      fail_purchases_with(refused.errors.first.message)
      true
    end

    # Server-confirm checkout refuses in Purchase#charge! / Charge::CreateService; here the browser
    # confirms with Stripe directly, so this is the last check before money moves. Needs the
    # previewed card_country, hence after apply_previewed_card_country.
    def block_chargeback_ring_signal
      refused = purchases_to_charge.find(&:refuse_charge_for_chargeback_ring_signal?)
      return false if refused.nil?

      purchases_to_charge.each { _1.error_code = PurchaseErrorCode::CHARGEBACK_RING_SIGNAL }
      fail_purchases_with(refused.errors.first.message)
      true
    end

    # Server-confirm checkout runs this at charge time; client-confirm combined charges skip it at
    # create time, so run it before creating the PaymentIntent.
    def block_purchases_with_blocked_customer_emails
      purchases_to_charge.each(&:check_for_blocked_customer_emails)
      fail_all_purchases_when_any_errored
    end

    # One PaymentIntent funds the whole charge, so a single failed purchase fails the entire order.
    def fail_all_purchases_when_any_errored
      return false if purchases_to_charge.none? { |purchase| purchase.errors.any? }

      purchases_to_charge.each do |purchase|
        purchase.errors.add(:base, GENERIC_CHARGE_ERROR) if purchase.errors.empty?
        # MarkFailedService saves the purchase, and that save re-runs validations, which clears
        # `purchase.errors` — so the message must be read before marking failed or the buyer gets
        # a null error_message (surfaced as a generic "something went wrong") instead of the
        # actionable validation message (e.g. the PPP card-country explanation, see #5784).
        error_message = purchase.errors.first&.message
        Purchase::MarkFailedService.new(purchase).perform
        responses[line_item_uid_for(purchase)] = error_response(error_message, purchase:)
      end
      true
    end

    def prepare_unconfirmed_charge
      resolve_merchant_account_and_fees
      return if fail_all_purchases_when_any_errored
      return if block_unsupported_upi_recurring_charge_model
      return if block_klarna_final_amount_outside_window

      charge = build_charge
      presentment = client_confirm_presentment_for(charge)
      if presentment.nil? && client_confirm_presentment_required?
        return fail_purchases_with(@client_confirm_presentment_failure_message) if @client_confirm_presentment_failure_message.present?
        return fail_buyer_currency_quote if params[:buyer_currency_quote].present? || @direct_listed_amount_mismatch

        return fail_purchases_with(GENERIC_CHARGE_ERROR)
      end

      @charge_with_prepare_time_presentment = charge if presentment.present?
      # Runs after the presentment because Pix's floor is denominated in BRL, which only the
      # presentment knows the charged amount in. Any rows persisted above are cleaned up inside the
      # gate, since a blocked order never gets an intent for them to belong to.
      return if block_pix_amount_outside_window(presentment)
      return if block_multibanco_amount_outside_window(presentment)
      return if block_mb_way_amount_outside_window(presentment)
      return if block_upi_autopay_amount_outside_window(presentment)
      charge_intent = create_unconfirmed_intent(charge, presentment)
      if charge_intent.nil?
        # The presentment rows were persisted before the intent create failed, and the
        # purchases are failed right here — so neither the payment_failed webhook nor the
        # abandonment worker will ever run for this charge. Without this cleanup those
        # rows would be orphaned snapshots pointing at a charge that never got an intent.
        cleanup_prepare_time_presentment_records
        return fail_purchases_with(GENERIC_CHARGE_ERROR)
      end

      persist_intent_mapping(charge, charge_intent)
      schedule_abandonment_checks
      build_confirmation_responses(charge_intent)
      # The snapshot now belongs to the live intent the buyer is about to confirm — a failure
      # later in perform must not destroy it, so stop tracking it for cleanup.
      @charge_with_prepare_time_presentment = nil
    end

    def cleanup_prepare_time_presentment_records
      @charge_with_prepare_time_presentment&.destroy_presentment_records!
      @charge_with_prepare_time_presentment = nil
    end

    # Must run before amount_cents/gumroad_amount_cents are summed: it resolves the seller's merchant
    # account and recomputes fees so the Stripe processor fee (excluded at create time) is included.
    # Single-seller (enforced above), so resolve the account once and reuse it across purchases.
    def resolve_merchant_account_and_fees
      first, *rest = purchases_to_charge
      first.resolve_merchant_account_and_recompute_fees!(StripeChargeProcessor.charge_processor_id,
                                                         merchant_account: eur_native_usd_transfer_merchant_account)
      rest.each do |purchase|
        purchase.resolve_merchant_account_and_recompute_fees!(StripeChargeProcessor.charge_processor_id, merchant_account: first.merchant_account)
      end
    end

    # The platform account when the signed native-EUR card quote moved this destination-charge
    # seller onto it (gumroad-private#5481); nil keeps the seller's own account. A forced-currency
    # method (iDEAL, …) keeps its own presentment path, so it never follows a card quote here.
    def eur_native_usd_transfer_merchant_account
      return if params[:buyer_currency_quote].blank?
      return unless Checkout::BuyerCurrencyEligibility.eur_native_charging_payment_method?(@previewed_payment_method_type)

      Checkout::BuyerCurrencyEligibility.eur_native_usd_transfer_merchant_account(
        seller:,
        merchant_account: seller.merchant_account(StripeChargeProcessor.charge_processor_id),
        quote_token: params[:buyer_currency_quote],
        purchases: purchases_to_charge
      )
    end

    def block_unsupported_upi_recurring_charge_model
      return false unless recurring_upi_registration?
      return false if merchant_account&.is_managed_by_gumroad?

      Rails.logger.info("UPI Autopay registration blocked for order #{order.id}: merchant account #{merchant_account&.id.inspect} is not the verified platform charge model")
      fail_purchases_with(GENERIC_CHARGE_ERROR)
      true
    end

    def build_charge
      charge = order.charges.create!(seller:)
      charge.update!(merchant_account:, processor: merchant_account.charge_processor_id,
                     amount_cents:, gumroad_amount_cents:, client_confirmed: true)
      # Add the seller's already-successful free/test purchases alongside the paid ones, so
      # finalize's send_charge_receipts covers them (Order::ChargeService assigns every purchase in
      # a seller group to its charge). Scoped to this charge's seller so a free item from another
      # seller in a mixed cart isn't misattributed. The charge amount stays paid-only.
      charge_purchases.each do |purchase|
        purchase.charge = charge
        purchase.save!
      end
      charge
    end

    # Build the non-USD snapshot before creating the deferred intent. It applies to a signed
    # buyer-currency quote, a selected local method, a card/Link token that inherited a forced
    # Element currency, or a direct-listed card Element.
    # Returns nil (canonical USD intent, no presentment rows — byte-for-byte today's
    # behavior) for every other checkout, for ineligible carts, and when the feature
    # flags are off. A non-USD Element never falls back to USD after tokenization; the
    # caller turns a missing presentment into a synchronous failure.
    def client_confirm_presentment_for(charge)
      # Eligibility gates wallets on the client's wallet_type. Stripe's preview is the record a
      # client cannot leave out, so the buyer-currency wallet kill switch also holds without it.
      if @previewed_wallet && !Checkout::BuyerCurrencyEligibility.wallets_enabled?(seller)
        Rails.logger.info("Refusing client-confirm wallet payment for order #{order.id}: buyer-currency wallets off")
        @client_confirm_presentment_failure_message = WALLET_UNAVAILABLE_MESSAGE
        return nil
      end
      return buyer_currency_quote_presentment_for(charge) if params[:buyer_currency_quote].present?

      method_type = @previewed_payment_method_type
      return nil if method_type.blank?
      forced_currency = intent_forced_currency
      return nil if forced_currency.blank?
      unless free_and_test_lines_share_currency?(forced_currency)
        # Every other way this method returns nil is either uninteresting (no forced currency at
        # all) or logged by Charge::MethodForcedPresentment itself. This branch skips the service
        # entirely, so without a line here an operator investigating "iDEAL checkouts fail for
        # this cart shape" sees only the generic charge error the caller raises, with no reason.
        Rails.logger.info("Skipping client-confirm presentment for order #{order.id}: a free or test line is not priced in #{forced_currency}")
        return nil
      end

      direct_listed_decision = client_confirm_buyer_currency_decision
      if direct_listed_decision.eligible? && direct_listed_decision.direct_listed_amount? &&
         direct_listed_decision.currency == forced_currency
        if params[:buyer_currency_quote].present?
          Rails.logger.info("Client-confirm direct-listed presentment rejected a stale quote for order #{order.id}")
          return reject_client_confirm_buyer_currency_quote!
        end

        return direct_listed_presentment_for(charge, direct_listed_decision)
      end

      # Method-forced iDEAL/UPI/Pix still charge listed cents (including shipping) through
      # DirectListedPresentment. The listed-card decision above skips that lane for a cart that
      # ships unless its seller has the shipping flag, so the amount token must be checked here or prepare can mint a different
      # total than the Element mounted.
      unless method_forced_listed_allocations_match?(charge, forced_currency)
        @direct_listed_amount_mismatch = true
        Rails.logger.info("Direct-listed client-confirm amount changed before prepare for order #{order.id}; refusing the stale Payment Element amount; reason=#{@direct_listed_amount_rejection_reason}")
        return nil
      end

      service = Charge::MethodForcedPresentment.new(
        charge:,
        order:,
        seller:,
        merchant_account:,
        purchases: purchases_to_charge,
        amount_cents:,
        gumroad_amount_cents:,
        payment_method_type: method_type,
        forced_currency:,
        params:
      )
      presentment = service.perform
      if presentment.nil? && service.failure_reason == Charge::MethodForcedPresentment::BUYER_CURRENCY_QUOTE_INVALID
        reject_client_confirm_buyer_currency_quote!
      end
      presentment
    end

    def reject_client_confirm_buyer_currency_quote!
      purchases_to_charge.each do |purchase|
        purchase.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID
      end
      @client_confirm_presentment_failure_message = Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE
      nil
    end

    def client_confirm_buyer_currency_decision
      @client_confirm_buyer_currency_decision ||= Checkout::BuyerCurrencyEligibility.new(
        order:,
        seller:,
        merchant_account:,
        chargeable: nil,
        purchases: purchases_to_charge,
        params:,
        setup_future_charges: false,
        off_session: false,
        client_confirm: true
      ).decision(payment_method: @previewed_payment_method_type)
    end

    def buyer_currency_quote_presentment_for(charge)
      decision = client_confirm_buyer_currency_decision
      unless decision.eligible? && !decision.direct_listed_amount?
        Rails.logger.info("Client-confirm buyer currency quote rejected for order #{order.id}: #{decision.fallback_reason || :direct_listed_amount}")
        return nil
      end

      unless reported_element_mount_currency == decision.currency
        Rails.logger.error("Client-confirm buyer currency quote for order #{order.id} is #{decision.currency}, but the Payment Element reported #{reported_element_mount_currency.inspect}")
        return nil
      end

      locked_quote = Checkout::BuyerCurrencyQuote.verify!(
        token: params[:buyer_currency_quote],
        seller:,
        merchant_account:,
        currency: decision.currency,
        canonical_total_cents: amount_cents,
        canonical_line_items: purchases_to_charge.filter_map do |purchase|
          next if purchase.total_transaction_cents.zero?

          { permalink: purchase.link.unique_permalink, total_cents: purchase.total_transaction_cents }
        end,
        later_charge_canonical_line_items: Purchase::FixLaterChargePresentmentService.canonical_line_items_for(purchases_to_charge)
      )
      # Same guard as Charge::MethodForcedPresentment#quoted_result, which this token route never
      # reaches: a native EUR token (cached rate, no Stripe FX quote id) is card/Link scope only.
      # Eligibility cannot catch this — the USD-settling branch passes whenever the mismatch
      # marker is absent — so check the verified token's shape before anything is persisted.
      if Checkout::BuyerCurrencyEligibility.forced_currency_for(@previewed_payment_method_type).present? &&
         locked_quote.stripe_fx_quote_id.blank?
        Rails.logger.info("Client-confirm buyer currency quote rejected for order #{order.id}: #{@previewed_payment_method_type} cannot charge a #{decision.currency} quote with no Stripe FX quote")
        return reject_client_confirm_buyer_currency_quote!
      end

      orchestrator = Charge::PresentmentOrchestrator.new(
        charge:,
        merchant_account:,
        purchases: purchases_to_charge,
        amount_cents:,
        gumroad_amount_cents:,
        eligibility_decision: decision,
        locked_quote:
      )
      result = orchestrator.perform
      unless result
        Rails.logger.info("Client-confirm buyer currency quote rejected for order #{order.id}: #{orchestrator.fallback_reason || :presentment_failed}")
        return nil
      end

      Charge::MethodForcedPresentment::Result.new(
        presentment_total_cents: result.processor_amount_cents,
        presentment_currency: result.processor_currency,
        presentment_gumroad_amount_cents: result.processor_gumroad_amount_cents,
        stripe_fx_quote_id: result.stripe_fx_quote_id,
        idempotency_key: Charge::MethodForcedPresentment.idempotency_key_for(
          charge:,
          presentment_currency: result.processor_currency,
          stripe_fx_quote_id: result.stripe_fx_quote_id
        )
      )
    rescue Checkout::BuyerCurrencyQuote::InvalidToken => e
      Rails.logger.info("Client-confirm buyer currency quote rejected for order #{order.id}: #{e.message}")
      nil
    end

    def direct_listed_presentment_for(charge, decision)
      direct_listed_presentment = Charge::DirectListedPresentment.new(
        charge:,
        purchases: purchases_to_charge,
        gumroad_amount_cents:,
        currency: decision.currency
      )

      unless direct_listed_allocations_match?(direct_listed_presentment.allocations, decision.currency)
        @direct_listed_amount_mismatch = true
        Rails.logger.info("Direct-listed client-confirm amount changed before prepare for order #{order.id}; refusing the stale Payment Element amount; reason=#{@direct_listed_amount_rejection_reason}")
        return nil
      end
      presentment = direct_listed_presentment.perform

      Charge::MethodForcedPresentment::Result.new(
        presentment_total_cents: presentment.presentment_total_cents,
        presentment_currency: decision.currency,
        presentment_gumroad_amount_cents: presentment.presentment_gumroad_amount_cents,
        stripe_fx_quote_id: nil,
        idempotency_key: Charge::MethodForcedPresentment.idempotency_key_for(
          charge:,
          presentment_currency: decision.currency
        )
      )
    rescue StandardError => e
      ErrorNotifier.notify(e, context: {
                             order_id: order.id,
                             charge_id: charge.id,
                             charge_external_id: charge.external_id,
                             merchant_account_id: merchant_account.id,
                             presentment_currency: decision.currency,
                           })
      Rails.logger.error("Direct-listed client-confirm presentment failed for order #{order.id}: #{e.class} #{e.message}")
      nil
    end

    # Only a signed surcharge snapshot can prove what the buyer agreed to. The browser cannot
    # alter it to make a changed offer look current, and the snapshot never sets charge amounts.
    # Tax is the server's own number and the same inputs can produce a different result seconds
    # apart, so it is not compared field-for-field: a lower prepare-time tax flows into the
    # charge, while a higher one fails closed so the client refreshes the quote and remounts.
    def method_forced_listed_allocations_match?(charge, currency)
      return true unless purchases_to_charge.all? { _1.link.price_currency_type.to_s.downcase == currency }

      listed = Charge::DirectListedPresentment.new(
        charge:,
        purchases: purchases_to_charge,
        gumroad_amount_cents:,
        currency:
      )
      direct_listed_allocations_match?(listed.allocations, currency)
    end

    def direct_listed_allocations_match?(actual_allocations, currency)
      @direct_listed_amount_rejection_reason = nil
      # A checkout tab opened before this snapshot shipped cannot send the token. Preserve the
      # pre-deploy server-computed behavior for those in-flight tabs; any client that sends a
      # token must still pass the exact comparison below.
      if params[:direct_listed_amount_token].blank?
        @direct_listed_amount_rejection_reason = :wallet_without_token if wallet_payment?
        return !wallet_payment?
      end

      reported = Checkout::DirectListedAmountToken.verify(
        params[:direct_listed_amount_token],
        sellers: purchases_to_charge.map(&:seller),
        currency:
      ) { @direct_listed_amount_rejection_reason = _1 }
      unless reported&.length == actual_allocations.length
        @direct_listed_amount_rejection_reason ||= :allocation_count_mismatch
        return false
      end

      expected = actual_allocations.map do |allocation|
        tip_cents = allocation.purchase.tip&.value_cents.to_i
        {
          "permalink" => allocation.purchase.link.unique_permalink,
          # The listed price, because the allocation holds a tax-inclusive price without its tax.
          "price_cents" => allocation.purchase.displayed_price_cents - tip_cents,
          "tip_cents" => tip_cents,
          "shipping_cents" => allocation.presentment_shipping_cents,
        }
      end
      unless reported.map { _1.slice(*DIRECT_LISTED_AMOUNT_COMPARED_FIELDS) } == expected
        @direct_listed_amount_rejection_reason = :component_mismatch
        return false
      end

      # The token total is the amount the Element mounted with, so it is the most the buyer has
      # reviewed. Never confirm above it; a lower prepare-time total is fine to charge.
      reviewed_total_cents = reported.sum { _1["total_cents"] }
      prepare_total_cents = actual_allocations.sum(&:presentment_total_cents)
      if reviewed_total_cents != prepare_total_cents
        Rails.logger.info("Direct-listed prepare total for order #{order.id} is #{prepare_total_cents} #{currency} cents against a reviewed #{reviewed_total_cents}")
      end
      # A wallet sheet showed the buyer exactly the reviewed total, so a wallet charge must equal it.
      if wallet_payment? && prepare_total_cents != reviewed_total_cents
        @direct_listed_amount_rejection_reason = :wallet_total_changed
        return false
      end
      matches = prepare_total_cents <= reviewed_total_cents
      @direct_listed_amount_rejection_reason = :above_reviewed_total unless matches
      matches
    end

    # The ConfirmationToken preview is Stripe's record of a wallet; wallet_type is the client's.
    def wallet_payment?
      @previewed_wallet || params[:wallet_type].present?
    end

    # Legacy fallback for clients that did not report their Element's mount currency. It
    # only infers the method-forced surface; the new direct-listed card surface always reports.
    def element_mount_forced_currency
      return nil unless Checkout::BuyerCurrencyEligibility.seller_enabled?(seller)

      product_currency = uniform_method_forced_purchase_currency
      return nil unless Checkout::BuyerCurrencyEligibility::FORCED_CURRENCY_PAYMENT_METHODS.value?(product_currency)
      return nil unless payment_method_resolution.payment_method_types.any? do |payment_method_type|
        Checkout::BuyerCurrencyEligibility.forced_currency_for(payment_method_type) == product_currency
      end

      product_currency
    end

    # The Payment Element's currency basis is every cart line the buyer saw, and prepare mirrors
    # that in #charge_purchases — paid lines plus this seller's free/test lines. The presentment
    # snapshot, though, is built from the PAID lines only, because a free line contributes no
    # money to the charge. That asymmetry is safe only while the free/test lines are priced in
    # the same currency as the paid ones: a free line priced in a different currency makes the
    # cart non-uniform, so the Element mounted in canonical USD, and building a forced-currency
    # presentment from the paid subset alone would create an intent the ConfirmationToken can
    # never confirm. Returning false here leaves the checkout on the canonical USD intent, and
    # for a token minted on a forced-currency element #client_confirm_presentment_required? turns
    # that into a clean synchronous failure instead of an unconfirmable intent.
    def free_and_test_lines_share_currency?(forced_currency)
      (charge_purchases - purchases_to_charge).all? do |purchase|
        purchase.link.price_currency_type.to_s.downcase == forced_currency
      end
    end

    # Currency for the deferred PaymentIntent, or nil for canonical USD.
    # Forced-currency methods (iDEAL/Bancontact EUR, UPI INR, Pix BRL) pick their own; card/Link/
    # wallets inherit the Payment Element mount currency the browser reported
    # (`payment_element_mount_currency`). Page-load vs pay-time recompute can drift (flags,
    # connected-account settlement, the cart); the browser is right because the ConfirmationToken
    # was minted on that element. A mismatch is a Stripe currency-reject in the browser with no
    # payment_failed webhook.
    #
    # Reported non-USD we cannot honor → nil, and #client_confirm_presentment_required? fails
    # closed. Nothing reported → older client, infer server-side.
    def intent_forced_currency
      method_type = @previewed_payment_method_type
      return nil if method_type.blank?

      method_forced_currency = Checkout::BuyerCurrencyEligibility.forced_currency_for(method_type)
      return method_forced_currency if method_forced_currency.present?

      reported_currency = reported_element_mount_currency
      return element_mount_forced_currency if reported_currency.nil?
      return nil if reported_currency == Checkout::StripePaymentPresenter::CLIENT_CONFIRM_CURRENCY
      return reported_currency if honorable_element_mount_currency?(reported_currency)

      Rails.logger.error("Client-confirm prepare cannot honor the reported Payment Element mount currency #{reported_currency.inspect} for order #{order.id}; failing closed rather than creating an intent the ConfirmationToken cannot confirm")
      nil
    end

    # The currency the browser says the Payment Element was mounted in, downcased, or nil when the
    # client sent nothing (an older client, or the saved-card lane that mounts no element).
    def reported_element_mount_currency
      params[:payment_element_mount_currency].to_s.downcase.presence
    end

    # Whether we can legitimately create the intent in the currency the browser reported. The
    # browser is trusted about WHICH currency its element used, never about whether that currency
    # is chargeable: that stays server-side, on either the direct-listed eligibility decision or
    # the method-forced surface's gates. Anything else fails closed.
    def honorable_element_mount_currency?(currency)
      direct_listed_decision = client_confirm_buyer_currency_decision
      return true if direct_listed_decision.eligible? && direct_listed_decision.direct_listed_amount? &&
                     direct_listed_decision.currency == currency

      if Checkout::BuyerCurrencyEligibility::FORCED_CURRENCY_PAYMENT_METHODS.value?(currency)
        return true if Checkout::BuyerCurrencyEligibility.seller_enabled?(seller) &&
                       uniform_method_forced_purchase_currency == currency

        # A quoted card remount in EUR/INR/BRL is bound by the signed quote, not by
        # whether iDEAL/UPI/Pix is launched. Those launch flags only decide whether
        # the local method itself may be offered. Require a launched local method only
        # when there is no displayed quote to honor.
        return true if quote_bound_presentment_currency?(currency)
        return Checkout::BuyerCurrencyEligibility.local_method_quote_enabled?(seller, currency)
      end

      # Client-confirm remounts any quoted buyer currency. The signed quote is the
      # chargeable-currency contract; a report without one is still fail-closed.
      quote_bound_presentment_currency?(currency)
    end

    def quote_bound_presentment_currency?(currency)
      return false unless Checkout::BuyerCurrencyEligibility.seller_enabled?(seller)
      return false if params[:buyer_currency_quote].blank?

      StripeChargeProcessor.charge_minor_units_compatible?(currency)
    end

    # A ConfirmationToken from a non-USD Payment Element can never confirm a USD intent.
    # UPI/iDEAL/Pix/Bancontact always require the forced-currency presentment, including
    # after a local-method flag rollback. Card/Link follow the browser's reported mount currency
    # (see #intent_forced_currency).
    def client_confirm_presentment_required?
      return true if params[:buyer_currency_quote].present?
      return false if @previewed_payment_method_type.blank?

      if Checkout::BuyerCurrencyEligibility.forced_currency_for(@previewed_payment_method_type).present?
        true
      else
        reported_currency = reported_element_mount_currency
        return element_mount_forced_currency.present? if reported_currency.nil?

        reported_currency != Checkout::StripePaymentPresenter::CLIENT_CONFIRM_CURRENCY
      end
    end

    def create_unconfirmed_intent(charge, presentment = nil)
      method_types = intent_payment_method_types(presentment)
      StripeDeferredPaymentIntent.create(
        merchant_account:,
        # A method-forced presentment intent is created directly in the presentment
        # currency for the presentment amounts (amount_for_gumroad_cents feeds Stripe's
        # application-fee routing, so it must be in the intent's currency too);
        # otherwise this is today's canonical USD intent.
        amount_cents: presentment&.presentment_total_cents || amount_cents,
        amount_for_gumroad_cents: presentment&.presentment_gumroad_amount_cents || gumroad_amount_cents,
        reference: "#{Charge::COMBINED_CHARGE_PREFIX}#{charge.external_id}",
        description: "Gumroad Charge #{charge.external_id}",
        statement_description: seller.name_or_username,
        transfer_group: charge.id_with_prefix,
        # Scope the key to the ConfirmationToken, which Stripe mints fresh per attempt and never
        # reuses, so retrying this exact create stays idempotent. A key built only from
        # charge.external_id (derived from a database id) collides in Stripe test mode, where
        # idempotency keys persist for 24h across CI runs that reset the database and reuse those ids.
        # On the method-forced path the base key comes from the presentment (FX-quote id when a
        # quote exists, charge external id + currency when the listed amount is charged directly)
        # so the key also changes whenever the presentment context does.
        idempotency_key: "#{presentment&.idempotency_key || "deferred_intent_#{charge.external_id}"}_#{confirmation_token}",
        payment_method_types: method_types,
        currency: presentment&.presentment_currency || Checkout::StripePaymentPresenter::CLIENT_CONFIRM_CURRENCY,
        stripe_fx_quote_id: presentment&.stripe_fx_quote_id,
        metadata: deferred_intent_metadata(charge, presentment),
        payment_method_options: deferred_payment_method_options(presentment, method_types),
        setup_future_usage: ("off_session" if recurring_upi_registration?),
        customer_params: recurring_upi_customer_params || save_card_customer_params,
        customer_idempotency_key: recurring_upi_customer_idempotency_key || save_card_customer_idempotency_key
      )
    rescue ChargeProcessorCardError => e
      # The seller-proceeds guard is an expected buyer-facing rejection, not a generic prepare
      # failure. Preserve its message and Stripe-style error code before the caller marks the
      # purchase failed, matching the server-confirm card-error path.
      purchases_to_charge.each do |purchase|
        purchase.stripe_error_code = e.error_code if purchase.stripe_error_code.blank?
        purchase.stripe_transaction_id = e.charge_id if purchase.stripe_transaction_id.blank?
        purchase.errors.add(:base, PurchaseErrorCode.customer_error_message(e.message))
      end
      nil
    rescue ChargeProcessorError => e
      return fail_intent_create_on_settlement_mismatch(e, presentment) if settlement_mismatch_at_intent_create?(e, presentment)

      Rails.logger.error("Error preparing client-confirm PaymentIntent for order #{order.id} charge #{charge.external_id}: #{e.class} => #{e.message} => #{e.backtrace&.first(15)&.join("\n")}")
      # Stamp the failure details on the purchases now, before the caller's generic
      # fail_purchases_with runs (it only fills error_code when blank). An invalid-request
      # rejection is a deterministic bug on our side — labeling it stripe_unavailable made a
      # code regression look like a Stripe outage (issue #1026), so record it distinctly and
      # keep the processor's own error code for debugging. A genuine connection failure is
      # the one case that actually IS "Stripe unavailable", so it keeps that code.
      if e.is_a?(ChargeProcessorInvalidRequestError)
        purchases_to_charge.each do |purchase|
          error_code = PurchaseErrorCode.for_processor_error(e.processor_error_code)
          purchase.error_code = error_code if purchase.error_code.blank?
          # The buyer's copy goes in here, before the caller's generic fill runs — it only
          # fills `errors` when empty, so leaving this out would keep telling the buyer to
          # retry a failure that a plain retry cannot fix.
          message = PurchaseErrorCode.buyer_facing_message(error_code, e.processor_error_code)
          purchase.errors.add(:base, message) unless message == PurchaseErrorCode::GENERIC_PROCESSOR_FAILURE_MESSAGE
          purchase.stripe_error_code = e.processor_error_code if purchase.stripe_error_code.blank?
        end
      elsif e.is_a?(ChargeProcessorUnavailableError)
        purchases_to_charge.each do |purchase|
          purchase.error_code = PurchaseErrorCode::STRIPE_UNAVAILABLE if purchase.error_code.blank?
        end
      end
      nil
    end

    def settlement_mismatch_at_intent_create?(error, presentment)
      presentment&.stripe_fx_quote_id.present? &&
        error.is_a?(ChargeProcessorInvalidRequestError) &&
        error.message.to_s.match?(StripeFxQuote::SETTLEMENT_MISMATCH_MESSAGE)
    end

    # Stripe accepts the USD-settling FX quote but rejects it on the intent when the charged
    # account settles the presentment currency in itself (a EUR intent on the platform account).
    # Mirrors Charge::CreateService: learn the mismatch so the next quote falls back to canonical
    # USD, and have the buyer review that total rather than charging a different amount silently.
    def fail_intent_create_on_settlement_mismatch(error, presentment)
      begin
        Checkout::BuyerCurrencyEligibility.fx_quote_merchant_account(merchant_account)
          &.record_settlement_currency_mismatch!(presentment.presentment_currency)
      rescue StandardError => e
        Rails.logger.warn("Failed to record settlement currency mismatch for merchant account #{merchant_account&.id}: #{e.class} #{e.message}")
      end
      Rails.logger.info("Buyer currency settlement mismatch at client-confirm intent create for order #{order.id}: #{error.message}")
      purchases_to_charge.each do |purchase|
        purchase.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID
        purchase.errors.add(:base, Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
      end
      nil
    end

    def recurring_upi_customer_params
      return unless recurring_upi_registration?

      purchase = purchases_to_charge.first
      {
        email: purchase.email,
        name: purchase.full_name.presence,
        description: "UPI Autopay for order #{order.external_id}",
        metadata: { order: order.external_id, purchase: purchase.external_id },
      }.compact
    end

    def recurring_upi_customer_idempotency_key
      return unless recurring_upi_registration?

      "upi_autopay_customer_#{order.external_id}_#{order.created_at.to_i}_#{order.created_at.usec}"
    end

    # Only a logged-in buyer can save a card. The order's purchaser is the signed-in account, while a
    # purchase's purchaser can also be an account that merely shares the typed email.
    def save_card_for_buyer?
      return false unless @previewed_payment_method_type == Checkout::ClientConfirmSaveCard::PAYMENT_METHOD_TYPE
      return false if recurring_upi_registration? || order.purchaser.blank?
      # Apple Pay and Google Pay hand over a card for this one payment, not one to keep on file.
      return false if @previewed_wallet

      # Read the checkbox itself: Purchase#save_card is also true for purchases that always need a card.
      ActiveModel::Type::Boolean.new.cast(params[:save_card]) && Checkout::ClientConfirmSaveCard.available_for?(seller)
    end

    def save_card_customer_params
      return unless save_card_for_buyer?

      { description: order.purchaser.id.to_s, email: order.purchaser.email }.compact
    end

    # Per ConfirmationToken for the same reason as the intent's key above.
    def save_card_customer_idempotency_key
      return unless save_card_for_buyer?

      "save_card_customer_#{order.external_id}_#{confirmation_token}"
    end

    def deferred_intent_metadata(charge, presentment)
      metadata = { purchase: "#{Charge::COMBINED_CHARGE_PREFIX}#{charge.external_id}" }
      return metadata unless recurring_upi_registration? && upi_selected?

      metadata.merge(
        StripeChargeProcessor::UPI_RECURRING_MAX_AMOUNT_METADATA_KEY => upi_mandate_amount_cents(presentment).to_s
      )
    end

    # Non-nil once block_ineligible_for_client_confirm has passed: the deferred intent's
    # payment_method_types must equal the Payment Element's or Stripe rejects the ConfirmationToken.
    #
    # The checkout page's own signed list wins over a second resolver run when it verifies. Two of
    # the resolver's inputs are sampled from a different request here than at page load — the buyer's
    # country and the Klarna amount window — so re-resolving is what produced the confirm failures
    # in gumroad-private#1528. Re-resolving stays the fallback for pages that predate the token, and
    # the strips below run over either list.
    def resolved_payment_method_types
      issued_payment_method_types || payment_method_resolution.payment_method_types
    end

    def issued_payment_method_types
      return @issued_payment_method_types if defined?(@issued_payment_method_types)

      submitted = params[:payment_method_list_token].presence
      issued = Checkout::PaymentMethodListToken.verify(
        submitted,
        sellers: [seller],
        currency: reported_element_mount_currency,
      )
      # Expiry (a long-open tab) is routine here; a tampered token or a presenter/service
      # disagreement about the seller set is not. Warn rather than error because the bucket mixes
      # both, and log at all because a silent fallback is what made #1528 invisible.
      Rails.logger.warn("Unverifiable payment_method_list_token for order #{order.id}") if submitted.present? && issued.nil?
      # The token proves the list came from us, not that every method on it may still be offered:
      # it was signed before a flag could roll back or a connected account could lose a capability.
      # So each method still passes the same policy allowlist a client-supplied ConfirmationToken
      # type does (gumroad-private#1143). Dropping to nil when nothing survives re-resolves.
      @issued_payment_method_types = issued&.select { payment_method_offerable?(_1) }.presence
    end

    # The buyer confirmed with a method-forced local method, so the intent must list that
    # method or Stripe rejects the (payment_method_types-scoped) ConfirmationToken. The
    # resolver normally lists launched forced-currency methods on this cart shape, but the
    # append (deduped below) keeps the confirmed method on the intent if the resolver's inputs
    # drift after the Element mounts, including in Stripe test mode.
    def intent_payment_method_types(presentment)
      # Append the buyer's selection on every lane (including nil presentment) so a resolver
      # re-run that dropped it (flag/GeoIP/Klarna-window drift) does not fail confirm. Append
      # BEFORE the currency strip, and only if the method can charge this intent's currency —
      # listing iDEAL on a USD intent fails CREATE. Klarna is similarly gated on
      # checkout_local_method_klarna; its US-only buyer lock is already fail-closed in
      # block_region_locked_payment_method_country_mismatch.
      method_types = (resolved_payment_method_types + [appendable_previewed_payment_method_type(presentment)]).compact.uniq
      # Narrow card selection so UPI's cap cannot reject an otherwise valid card signup.
      if recurring_upi_registration? && @previewed_payment_method_type == "card"
        method_types -= [Checkout::PaymentMethodResolver::UPI_PAYMENT_METHOD_TYPE]
      end
      # The US-locked methods (Cash App Pay, ACH) are also USD-only: Stripe rejects creating an
      # intent in any other currency that lists them. Dropping them here is about currency
      # compatibility, not the buyer's location — a US-GeoIP buyer keeps them on USD intents.
      # Klarna is dropped for the same reason: its v1 gate vets carts for USD intents only (the
      # US amount window and cross-border rule), so it must never ride a forced-currency intent —
      # this is belt-and-braces, since the resolver already withholds Klarna whenever a
      # forced-currency method is on the cart (see launched_method_set).
      # The remaining launched methods (card, Link) support every currency we can force today.
      if presentment.present? && presentment.presentment_currency != Currency::USD
        method_types -= Checkout::PaymentMethodResolver::US_LOCKED_PAYMENT_METHOD_TYPES
        method_types -= [Checkout::PaymentMethodResolver::KLARNA_PAYMENT_METHOD_TYPE]
        # Alipay is dropped on a forced-currency intent for the same reason as Klarna: the
        # resolver's Alipay gate vets the canonical-USD lane only, so it must never ride a
        # EUR/INR intent. Belt-and-braces, since the resolver already withholds Alipay whenever a
        # forced-currency method is on the cart (see launched_method_set).
        method_types -= [Checkout::PaymentMethodResolver::ALIPAY_PAYMENT_METHOD_TYPE]
      end

      # Resolver lists methods from cart pricing, not intent currency. A dollar Element on a
      # EUR-priced cart still offers iDEAL; listing it on a USD intent fails CREATE for the
      # whole cart. Drop methods whose forced currency ≠ intent currency. A buyer who picked
      # one never reaches here (that method chose the intent currency). The list may be a
      # subset of what the Element showed; Stripe only rejects when the CONFIRMED method is missing.
      intent_currency = presentment&.presentment_currency || Checkout::StripePaymentPresenter::CLIENT_CONFIRM_CURRENCY
      method_types = method_types.reject do |method_type|
        forced = Checkout::BuyerCurrencyEligibility.forced_currency_for(method_type)
        forced.present? && forced != intent_currency
      end

      # Klarna is also amount-locked: Stripe validates its transaction limits against the
      # intent's FINAL amount at create, while the resolver gates on the pre-tax item basis
      # (deliberately — the Element and the intent must resolve the same list; see
      # payment_method_resolution). When tax/discount drift pushes the charged total outside
      # the window, listing klarna would make Stripe reject the intent CREATE and fail the
      # whole cart — including a buyer who picked card. Drop it instead; the buyer who
      # actually confirmed WITH Klarna never reaches here (block_klarna_final_amount_outside_window
      # already failed the order closed).
      method_types -= [Checkout::PaymentMethodResolver::KLARNA_PAYMENT_METHOD_TYPE] unless klarna_final_amount_within_window?

      # A card buyer may have seen Multibanco before tax changed the final EUR amount. Remove
      # an out-of-window method from the intent so Stripe still creates the card payment.
      if intent_currency == Currency::EUR &&
          !presentment&.presentment_total_cents&.between?(
            Checkout::PaymentMethodResolver::MULTIBANCO_MIN_EUR_CHARGE_CENTS,
            Checkout::PaymentMethodResolver::MULTIBANCO_MAX_EUR_CHARGE_CENTS
          )
        method_types -= [Checkout::PaymentMethodResolver::MULTIBANCO_PAYMENT_METHOD_TYPE]
      end
      # A product gained a cap after the page loaded: keep card working without the voucher method.
      if method_types.include?(Checkout::PaymentMethodResolver::MULTIBANCO_PAYMENT_METHOD_TYPE) && limited_inventory_cart?
        method_types -= [Checkout::PaymentMethodResolver::MULTIBANCO_PAYMENT_METHOD_TYPE]
      end
      # A card buyer may have seen MB WAY before tax changed the final EUR amount. Remove an
      # out-of-window method from the intent so Stripe still creates the card payment.
      if intent_currency == Currency::EUR &&
          !presentment&.presentment_total_cents&.between?(
            Checkout::PaymentMethodResolver::MB_WAY_MIN_EUR_CHARGE_CENTS,
            Checkout::PaymentMethodResolver::MB_WAY_MAX_EUR_CHARGE_CENTS
          )
        method_types -= [Checkout::PaymentMethodResolver::MB_WAY_PAYMENT_METHOD_TYPE]
      end

      # The signed INR list carries UPI regardless of amount, but an over-cap UPI listing fails
      # CREATE for a card buyer too; the element already dropped UPI for this total.
      if intent_currency == Currency::INR &&
          @previewed_payment_method_type != Checkout::PaymentMethodResolver::UPI_PAYMENT_METHOD_TYPE &&
          presentment.presentment_total_cents > Checkout::PaymentMethodResolver::UPI_MAX_INR_CENTS
        method_types -= [Checkout::PaymentMethodResolver::UPI_PAYMENT_METHOD_TYPE]
      end

      method_types
    end

    # Previewed method, or nil: no preview (saved-card), not currently offerable (stale/crafted
    # token must not re-enable ACH #1143 or Afterpay/Affirm #1026), or forces a currency this
    # intent is not in (listing it fails CREATE).
    def appendable_previewed_payment_method_type(presentment)
      method_type = @previewed_payment_method_type
      return nil if method_type.blank?

      # Same offerable sources as the resolver (launched methods, ACH opt-in, Klarna/Alipay
      # flag+US-account, forced-currency locals). Klarna is re-added for flag-on sellers so
      # the final-amount strip in intent_payment_method_types is the single amount-window
      # authority; re-check the merchant-account gate so account drift cannot put klarna/alipay
      # on a non-US connected intent (fails CREATE, #1026). Capability re-check is inside
      # payment_method_offerable?.
      return nil unless payment_method_offerable?(method_type)

      forced_currency = Checkout::BuyerCurrencyEligibility.forced_currency_for(method_type)
      return method_type if forced_currency.blank?

      intent_currency = presentment&.presentment_currency || Checkout::StripePaymentPresenter::CLIENT_CONFIRM_CURRENCY
      forced_currency == intent_currency ? method_type : nil
    end

    # Whether this seller could legitimately be offering the method right now: the resolver's POLICY
    # sources (always-on launched methods, the ACH opt-in, Klarna's and Alipay's launch flag plus
    # merchant-account gate, the forced-currency locals) intersected with what the charged ACCOUNT
    # can accept. Shared by the previewed-method append and the issued-list echo because both take a
    # method list the CLIENT supplied: neither may enable a method past its rollout gate, and both
    # must fail closed on capability drift rather than putting an entry Stripe will reject on the
    # intent (which fails the whole cart, cards included — gumroad-private#1143, #1026).
    def payment_method_offerable?(method_type)
      offerable = method_type.in?(Checkout::PaymentMethodResolver::LAUNCHED_PAYMENT_METHOD_TYPES) ||
        (method_type.in?(Checkout::PaymentMethodResolver::SELLER_OPT_IN_PAYMENT_METHOD_TYPES) && seller.ach_payments_enabled?) ||
        (method_type == Checkout::PaymentMethodResolver::KLARNA_PAYMENT_METHOD_TYPE &&
          Feature.active?(Checkout::PaymentMethodResolver::KLARNA_LAUNCH_FEATURE, seller) &&
          Checkout::PaymentMethodResolver.klarna_supported_merchant_account?(seller)) ||
        (method_type == Checkout::PaymentMethodResolver::ALIPAY_PAYMENT_METHOD_TYPE &&
          Feature.active?(Checkout::PaymentMethodResolver::ALIPAY_LAUNCH_FEATURE, seller) &&
          Checkout::PaymentMethodResolver.alipay_supported_merchant_account?(seller)) ||
        forced_currency_method_offerable?(method_type)

      offerable && account_supports_previewed_method?(method_type)
    end

    # Registry methods stay on a signed remount list only while their live launch flag
    # is on (or Stripe test mode, so QA is not gated). Without this, a card/Link prepare
    # after `checkout_local_method_upi` rollback would still mint an INR intent that lists UPI.
    def forced_currency_method_offerable?(method_type)
      return false if Checkout::BuyerCurrencyEligibility.forced_currency_for(method_type).blank?

      Checkout::BuyerCurrencyEligibility.stripe_test_mode? ||
        Checkout::BuyerCurrencyEligibility.local_method_launched?(method_type, seller)
    end

    # Mirrors the resolver's account_supported_methods for the single previewed method: the
    # append must never re-add a method the account the intent is created on cannot accept.
    # Platform-account (Gumroad-managed) sellers always pass — every launched method is
    # activated on the platform account. Direct-charge sellers pass only when the cached
    # capability snapshot says the method's capability is active; card is exempt (the baseline
    # capability of any chargeable account, same carve-out as the resolver's
    # ALWAYS_ACCOUNT_SUPPORTED_PAYMENT_METHOD_TYPES). A missing snapshot fails closed — the
    # resolver already resolved this same checkout to card-only and enqueued the background
    # refresh, so the Element never offered the method anyway and there is no drift to protect.
    def account_supports_previewed_method?(method_type)
      return true unless seller.has_stripe_account_connected?
      return true if method_type.in?(Checkout::PaymentMethodResolver::ALWAYS_ACCOUNT_SUPPORTED_PAYMENT_METHOD_TYPES)

      connect_account = seller.stripe_connect_account
      return false if connect_account.nil?

      available = StripeConnectPaymentMethodAvailabilityService.new(connect_account)
        .available_payment_method_types([method_type])
      available.present? && available.include?(method_type)
    end

    # Recompute eligibility and the method set from server-owned purchases, never a client-supplied
    # list. Single-seller is already enforced by block_multiple_sellers, so resolve for that one seller.
    def payment_method_resolution
      # setup_for_future is intentionally omitted (defaults to false): purchases_to_charge already
      # excludes is_free_trial_purchase? and is_preorder_authorization? items, so a setup-only cart
      # surfaces here as empty and exits at the top-level empty guard before this runs — there is no
      # setup_flow-eligible purchase left to resolve. If purchases_to_charge ever admits a
      # "setup + charge" product type not flagged as free-trial/preorder, pass setup_for_future here.
      @payment_method_resolution ||= Checkout::PaymentMethodResolver.new(
        sellers: [seller],
        # An installment-plan purchase counts as recurring here even though its product is not
        # a recurring-billing (membership) product: the first installment charges now and the
        # rest charge off-session later, so it needs the same future-charge card machinery as a
        # subscription. The presenter already keeps installment carts off the client-confirm
        # lane entirely (its resolver counts installments as recurring too), so this only matters for a
        # crafted #prepare request — without it, such a request would resolve the one-time
        # method set (Klarna included, for a flagged seller) and mint a deferred intent that
        # cannot fund the later installments.
        recurring: purchases_to_charge.any? { _1.link.is_recurring_billing? || _1.is_installment_payment? },
        commission: purchases_to_charge.any? { _1.link.native_type == Link::NATIVE_TYPE_COMMISSION },
        buyer_country: buyer_country_alpha2,
        ppp_discounted: ppp_verification_applies?,
        # Same basis as the presenter's cart_product_currency (a uniform forced pricing currency,
        # nil for mixed-currency/non-forced carts) so both sides resolve the same baseline method
        # menu before prepare safely narrows it around the buyer's selected method.
        cart_product_currency: uniform_method_forced_purchase_currency,
        # Klarna's amount-window input (see the resolver), on the SAME basis the presenter used
        # when mounting the Element — nil unless every product is USD-priced, and the pre-tax,
        # pre-discount, quantity-inclusive item total when they are. Matching the basis matters
        # because the Element and prepare must agree whether the selected Klarna method belongs in
        # the intent: passing
        # the tax-inclusive charged total, or a real USD total for a non-USD-priced cart the
        # presenter nil'ed out, would make the two sides resolve different Klarna answers near
        # the window edges and fail carts that never touched Klarna. Stripe validates Klarna's
        # limits against the intent's FINAL amount though, so the drift between this pre-tax
        # basis and the charged total is separately fail-closed by
        # block_klarna_final_amount_outside_window (Klarna tokens) and the final-amount strip
        # in intent_payment_method_types (other methods). Residual method-list drift (a stale
        # Element, flag flips mid-checkout) is covered by the previewed-method append in
        # intent_payment_method_types, which runs on every lane including this USD one.
        cart_total_usd_cents: purchases_to_charge.all? { _1.link.price_currency_type.to_s.downcase == Currency::USD } ? purchases_to_charge.sum { klarna_window_price_cents(_1) } : nil,
        recurring_upi_registration: recurring_upi_registration_shape?,
        limited_inventory: limited_inventory_cart?
      ).resolve
    end

    def limited_inventory_cart?
      return @limited_inventory_cart if defined?(@limited_inventory_cart)

      @limited_inventory_cart = purchases_to_charge.any? { _1.link.inventory_limited? }
    end

    # Re-check the presenter shape against server-owned purchases; only prepare can detect gifts.
    def recurring_upi_registration_shape?
      return @recurring_upi_registration_shape if defined?(@recurring_upi_registration_shape)

      @recurring_upi_registration_shape = recurring_upi_registration_shape_value
    end

    def recurring_upi_registration_shape_value
      return false unless purchases_to_charge.one?

      purchase = purchases_to_charge.first
      return false unless buyer_country_alpha2 == Checkout::PaymentMethodResolver::IN_ALPHA2
      return false unless Checkout::BuyerCurrencyEligibility.subscriptions_enabled?(seller)
      return false unless Feature.active?(Checkout::PaymentMethodResolver::UPI_RECURRING_LAUNCH_FEATURE, seller)
      return false if seller.merchant_account(StripeChargeProcessor.charge_processor_id).present?
      return false unless purchase.is_original_subscription_purchase?
      return false unless purchase.link.is_recurring_billing?
      return false if purchase.is_installment_payment? || purchase.link.installment_plan.present?
      return false if purchase.is_free_trial_purchase? || purchase.is_preorder_authorization?
      return false if purchase.is_gift_sender_purchase?
      return false if purchase.link.is_physical || purchase.require_shipping?
      return false if purchase.link.native_type == Link::NATIVE_TYPE_COMMISSION
      return false unless purchase.link.price_currency_type.to_s.downcase == Currency::INR
      return false unless purchase.quantity.to_i == 1

      listed_amount_cents = klarna_window_price_cents(purchase)
      listed_amount_cents.positive? && listed_amount_cents <= Checkout::PaymentMethodResolver::UPI_RECURRING_MAX_INR_CENTS
    end

    # Memoize the acquisition decision for the intent/customer work below.
    def recurring_upi_registration?
      payment_method_resolution.client_confirm_eligible? && recurring_upi_registration_shape?
    end

    # The Klarna amount-window basis for one purchase: the buyer's chosen pre-discount,
    # quantity-inclusive amount — the same thing the presenter summed from cart_product.price
    # when it mounted the Element. This deliberately does NOT use
    # displayed_price_cents_before_offer_code: for a cached offer code that helper routes
    # through pre_discount_minimum_price_cents, the PRODUCT FLOOR — which diverges from the
    # buyer's chosen amount on a pay-what-you-want product priced above floor, making the two
    # sides resolve different Klarna answers near the window edges (an Element/intent
    # method-set mismatch that fails the whole cart at confirm). Instead we reconstruct the
    # chosen pre-discount amount from the purchase's own displayed price by inverting the
    # offer code, mirroring the presenter's basis. For a once-per-cart fixed code, use the
    # submitted pre-discount line total because clamping can discard part of the amount.
    # A 100%-off code can't be inverted
    # (original_price returns nil); fall back to the discounted amount, which is 0 and fails
    # closed out of Klarna's >= $1 window on both sides anyway.
    def klarna_window_price_cents(purchase)
      offer_code = purchase.original_offer_code
      return purchase.displayed_price_cents if offer_code.blank?

      if offer_code.is_cents? && offer_code.once_per_cart?
        verified_price = purchase.purchase_offer_code_discount.pre_discount_displayed_price_cents
        return verified_price if verified_price.present?

        if purchase.displayed_price_cents.zero?
          return purchase.purchase_offer_code_discount.pre_discount_minimum_price_cents * purchase.quantity
        end

        return purchase.displayed_price_cents + offer_code.amount_cents
      end

      original_per_unit = offer_code.original_price(purchase.displayed_price_per_unit_cents)
      original_per_unit.present? ? original_per_unit * purchase.quantity : purchase.displayed_price_cents
    end

    # The cart's uniform forced pricing currency, or nil. Mirrors the presenter's
    # #uniform_method_forced_currency: a forced-currency method (iDEAL/Bancontact/UPI) is only
    # resolvable when EVERY purchase in the charge is priced in the one currency that method
    # forces, because that is the only shape where a single PaymentIntent can be created in that
    # currency. Mixed-currency charges and USD charges return nil so the resolver falls back to
    # the canonical USD method set — the same answer the presenter gave when the Element mounted.
    def uniform_method_forced_purchase_currency
      return nil if charge_purchases.empty?

      currencies = charge_purchases.map { _1.link.price_currency_type.to_s.downcase }.uniq
      return nil unless currencies.one?

      currency = currencies.first
      return nil unless Checkout::BuyerCurrencyEligibility::FORCED_CURRENCY_PAYMENT_METHODS.value?(currency)

      currency
    end

    # U13: mirrors the presenter's PPP input so the deferred intent's method set equals the Payment
    # Element's on a PPP checkout (the step-1 invariant). Keyed on discount AVAILABILITY for the
    # buyer's server-owned GeoIP country — the same basis the presenter uses — NOT on whether the
    # buyer took the discount: the Element is configured before that choice, so keying prepare on
    # is_purchasing_power_parity_discounted would widen the intent past the Element whenever an
    # offered discount goes unused. Skipped when the seller disables PPP payment verification
    # (validate_purchasing_power_parity is a no-op then, so no method needs gating).
    def ppp_verification_applies?
      return false if seller.purchasing_power_parity_payment_verification_disabled?
      return false if purchases_to_charge.none? { _1.link.purchasing_power_parity_enabled? }

      PurchasingPowerParityService.new.get_factor(buyer_country_alpha2, seller) < 1
    end

    # The buyer's country as an alpha2, derived from server-owned GeoIP data (ip_country, a country
    # name set at order creation) — never a client-supplied field. Must key on the same location basis
    # the presenter used so the deferred intent's US-locked methods (ACH) match the Payment Element's;
    # a divergence fails closed at Stripe (the payment_method_types-scoped ConfirmationToken is rejected)
    # rather than charging with the wrong method list.
    def buyer_country_alpha2
      Compliance::Countries.find_by_name(purchases_to_charge.first.ip_country)&.alpha2
    end

    # Persist the mapping before responding so a webhook arriving before the browser returns can
    # still resolve the order via Charge#stripe_payment_intent_id or ProcessorPaymentIntent#intent_id.
    def persist_intent_mapping(charge, charge_intent)
      charge.charge_intent = charge_intent
      charge.stripe_payment_intent_id = charge_intent.id
      charge.save!
      purchases_to_charge.each { |purchase| purchase.create_processor_payment_intent!(intent_id: charge_intent.id) }
    end

    def schedule_abandonment_checks
      purchases_to_charge.each do |purchase|
        FailAbandonedPurchaseWorker.perform_in(ChargeProcessor::TIME_TO_COMPLETE_SCA, purchase.id)
      end
    end

    def build_confirmation_responses(charge_intent)
      envelope = {
        success: true,
        requires_payment_confirmation: true,
        client_secret: charge_intent.client_secret,
        order: {
          id: order.secure_external_id(scope: "confirm", expires_at: 1.hour.from_now),
          stripe_connect_account_id: merchant_account.is_a_stripe_connect_account? ? merchant_account.charge_processor_merchant_id : nil
        }
      }
      purchases_to_charge.each { |purchase| responses[line_item_uid_for(purchase)] = envelope }
    end

    def fail_purchases_with(message)
      purchases_to_charge.each do |purchase|
        purchase.errors.add(:base, message) if purchase.errors.empty?
        # This is the catch-all for every prepare-time failure (missing confirmation token,
        # blocked carts, unexpected exceptions), almost none of which mean Stripe is down.
        # Stamp the generic processing_error here so stripe_unavailable stays a clean
        # "Stripe is actually unreachable" signal; paths that know the real cause (invalid
        # request, connection failure) set a more specific code before this filler runs.
        # processing_error keeps the same retry semantics (is_temporary_network_error?).
        purchase.error_code = PurchaseErrorCode::PROCESSING_ERROR if purchase.error_code.blank?
        # Read before MarkFailedService: its save re-runs validations and clears errors (#5784).
        error_message = purchase.errors.first&.message
        Purchase::MarkFailedService.new(purchase).perform
        responses[line_item_uid_for(purchase)] = error_response(error_message, purchase:)
      end
    end

    def fail_buyer_currency_quote
      purchases_to_charge.each { |purchase| purchase.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID }
      fail_purchases_with(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    end

    # For raw Stripe errors caught before the charge processor wraps them (the
    # ConfirmationToken retrieve), classify the failure the same way StripeErrorHandler
    # would so the recorded code means the same thing everywhere: invalid request =
    # deterministic bug on our side, connection failure = Stripe actually unreachable.
    # Runs before fail_purchases_with, which only fills error_code when blank and only
    # writes a message when `errors` is empty.
    def stamp_stripe_error_details(error)
      error_code, stripe_error_code =
        case error
        when Stripe::InvalidRequestError
          [PurchaseErrorCode.for_processor_error(error.code), error.code]
        when Stripe::APIConnectionError, Stripe::APIError
          [PurchaseErrorCode::STRIPE_UNAVAILABLE, nil]
        end
      return if error_code.nil?

      message = PurchaseErrorCode.buyer_facing_message(error_code, stripe_error_code)

      purchases_to_charge.each do |purchase|
        purchase.error_code = error_code if purchase.error_code.blank?
        purchase.stripe_error_code = stripe_error_code if stripe_error_code.present? && purchase.stripe_error_code.blank?
        purchase.errors.add(:base, message) unless message == PurchaseErrorCode::GENERIC_PROCESSOR_FAILURE_MESSAGE
      end
    end

    # Resolved on each purchase by resolve_merchant_account_and_fees; client-confirm has one seller.
    def merchant_account
      @merchant_account ||= purchases_to_charge.first.merchant_account
    end

    def seller
      @seller ||= User.find(purchases_to_charge.first.seller_id)
    end

    def amount_cents
      @amount_cents ||= purchases_to_charge.sum(&:total_transaction_cents)
    end

    def gumroad_amount_cents
      @gumroad_amount_cents ||= purchases_to_charge.sum(&:total_transaction_amount_for_gumroad_cents)
    end
end
