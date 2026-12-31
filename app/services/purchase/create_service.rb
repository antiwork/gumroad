# frozen_string_literal: true

class Purchase::CreateService < Purchase::BaseService
  include CurrencyHelper

  INVENTORY_LOCK_ACQUISITION_TIMEOUT = 50.seconds

  # The checkout receipt renders line errors as HTML, so the link is built with an escaping helper.
  # Opens in a new tab so the receipt for the rest of the order stays on screen.
  def self.restart_not_requested_message(product)
    link = ActionController::Base.helpers.link_to("product page", product.long_url, target: "_blank", rel: "noopener noreferrer")
    "You weren't charged for this membership. To rejoin, visit its #{link}.".html_safe
  end

  def self.inventory_lock_for(product)
    options = { acquisition_timeout: INVENTORY_LOCK_ACQUISITION_TIMEOUT }
    return SuoSemaphore.seller_call_inventory(product.user_id, options) if product.native_type == Link::NATIVE_TYPE_CALL

    # A version switch can charge the card before inventory updates. Cover the full 120-second request.
    options[:stale_lock_expiration] = 3.minutes.to_i if product.is_legacy_subscription?
    SuoSemaphore.product_inventory(product.id, options)
  end

  attr_reader :product, :params, :purchase_params, :gift_params, :buyer
  attr_accessor :purchase, :gift

  def initialize(product:, params:, buyer: nil, manage_cookie_verifier: nil)
    @product = product
    @manage_cookie_verifier = manage_cookie_verifier
    @params = params
    @purchase_params = params[:purchase]
    @gift_params = params[:gift].presence
    @buyer = buyer
    @force_new_subscription = !!params[:force_new_subscription]
    @restart_intent = params[:restart_intent]
  end

  def perform
    unless @product.allow_parallel_purchases?
      inventory_semaphore = self.class.inventory_lock_for(@product)
      inventory_lock_token = inventory_semaphore.lock
      if inventory_lock_token.nil?
        Rails.logger.warn("Could not acquire lock for product_inventory semaphore (product id: #{@product.id})")
        return nil, "Sorry, something went wrong. Please try again."
      end
    end

    begin
      # create gift if necessary
      self.gift = create_gift if is_gift?

      # run pre-build validations
      validate_perceived_price
      validate_zip_code

      # build primary (non-gift) purchase
      self.purchase = build_purchase(purchase_params.merge(gift_given: gift))
      purchase.submitted_pre_discount_price_cents = params[:submitted_pre_discount_price_cents]
      purchase.pre_discount_unit_price_cents = submitted_pre_discount_unit_price_cents if purchase.customizable_price?
      purchase.once_per_cart_discount_allocation = params[:once_per_cart_discount_allocation]
      if purchase.once_per_cart_discount_allocation.present?
        purchase.offer_code = OfferCode.find_by(id: purchase.once_per_cart_discount_allocation[:offer_code_id])
      end
      purchase.is_part_of_combined_charge = params[:is_part_of_combined_charge]

      # run post-build validations (to ensure a purchase is present along with the
      # error message, required for rendering errors in bundle checkout)
      validate_perceived_free_trial_params

      if @product.user.account_level_refund_policy_enabled?
        purchase.build_purchase_refund_policy(
          max_refund_period_in_days: @product.user.refund_policy.max_refund_period_in_days,
          title: @product.user.refund_policy.title,
          fine_print: @product.user.refund_policy.fine_print
        )
      elsif @product.product_refund_policy_enabled? && @product.product_refund_policy.present?
        # The enabled flag can be out of sync with the underlying record (the
        # ProductRefundPolicy row may have been deleted or never created), so we only
        # attach a purchase refund policy when the record actually exists.
        purchase.build_purchase_refund_policy(
          max_refund_period_in_days: @product.product_refund_policy.max_refund_period_in_days,
          title: @product.product_refund_policy.title,
          fine_print: @product.product_refund_policy.fine_print
        )
      end

      validate_sold_with_main_product

      # build pre-order if purchase is for pre-order product & return
      if purchase.is_preorder_authorization
        build_preorder(locked_rate: buyer_currency_quote_rate_hint(purchase))
        return purchase, nil
      elsif product.is_in_preorder_state?
        # This should never happen unless the request is tampered with:
        raise Purchase::PurchaseInvalid, "Something went wrong. Please refresh the page to pre-order the product."
      end

      purchase.is_commission_deposit_purchase = product.native_type == Link::NATIVE_TYPE_COMMISSION

      # associate correct price for membership product
      if product.is_recurring_billing || purchase.is_installment_payment
        # For membership products, params[:price_id] should be provided but if
        # not, or if a price_id is invalid, associate the default price.
        price = params[:price_id].present? ?
          product.prices.alive.find_by_external_id(params[:price_id]) :
          product.default_price

        purchase.price = price || product.default_price

        # Check for existing subscriptions (active or restartable)
        if should_check_for_restartable_subscription?
          existing_purchase, error, sca_response = handle_existing_subscription(inventory_locked: inventory_lock_token.present?)
          return nil, nil, sca_response if sca_response.present?
          return existing_purchase, error if existing_purchase.present? || error.present?
        end
      end

      if purchase.offer_code&.minimum_amount_cents.present?
        valid_items = params[:cart_items]
        valid_items = if purchase.offer_code.universal
          # A universal code scopes to the code owner's catalogue, so a multi-seller cart must not
          # let another creator's lines reach this seller's minimum.
          seller_links = Link.where(unique_permalink: valid_items.map { _1[:permalink] })
            .where(user_id: purchase.offer_code.user_id)
            .index_by(&:unique_permalink)
          excluded_permalinks = purchase.offer_code.excluded_products.pluck(:unique_permalink)
          valid_items.select do |item|
            link = seller_links[item[:permalink]]
            link.present? &&
              !excluded_permalinks.include?(item[:permalink]) &&
              purchase.offer_code.applicable_to_variants?(link, item[:variants])
          end
        else
          valid_items = valid_items.filter do |item|
            link = purchase.offer_code.products.find_by(unique_permalink: item[:permalink])
            link.present? && purchase.offer_code.applicable_to_variants?(link, item[:variants])
          end
        end
        if valid_items.map { _1[:price_cents].to_i }.sum < purchase.offer_code.minimum_amount_cents
          raise Purchase::PurchaseInvalid, "Sorry, you have not met the offer code's minimum amount."
        end
      end

      if params[:accepted_offer].present?
        upsell = Upsell.available_to_customers.find_by_external_id(params[:accepted_offer][:id])
        unless upsell&.offerable?
          purchase.error_code = PurchaseErrorCode::ACCEPTED_OFFER_UNAVAILABLE
          raise Purchase::PurchaseInvalid, "Sorry, this offer is no longer available."
        end
        if upsell.cross_sell?
          if upsell.not_replace_selected_products?
            cart_product_permalinks = params[:cart_items].reject { _1[:permalink] == product.unique_permalink }.map { _1[:permalink] }
            if upsell.not_is_content_upsell? && (upsell.universal ? upsell.seller.products : upsell.selected_products).where(unique_permalink: cart_product_permalinks).empty?
              purchase.error_code = PurchaseErrorCode::ACCEPTED_OFFER_UNAVAILABLE
              raise Purchase::PurchaseInvalid, "The cart does not have any products to which the upsell applies."
            end
          end

          # The original discount is retained if it is better than the upsell
          # discount. The client can't automatically set the upsell discount
          # because it doesn't have a "code". Thus, upsell discount should only
          # be applied when the purchase does not already have a discount code.
          # A gift gets no ownership-based discount (see Purchase#resolved_offer_code_discount_for_buyer).
          accepted_offer_code = upsell.redeemable_offer_code(quantity: purchase.quantity)
          if purchase.offer_code.blank? && accepted_offer_code&.evaluate_for_buyer(is_gift? ? nil : buyer, product: purchase.link).present? &&
             (!params[:is_purchasing_power_parity_discounted] || perceived_price_matches_accepted_offer?(accepted_offer_code))
            purchase.offer_code = accepted_offer_code
          end
        end
        purchase.build_upsell_purchase(
          upsell:,
          selected_product: Link.find_by_external_id(params[:accepted_offer][:original_product_id]),
          upsell_variant: params[:accepted_offer][:original_variant_id].present? ?
            upsell.upsell_variants.alive.find_by(
              selected_variant: BaseVariant.find_by_external_id(params[:accepted_offer][:original_variant_id])
            ) :
            nil
        )
        unless purchase.upsell_purchase.valid?
          purchase.error_code = PurchaseErrorCode::ACCEPTED_OFFER_UNAVAILABLE
          raise Purchase::PurchaseInvalid, purchase.upsell_purchase.errors.first.message
        end
      end

      locked_listed_rate = listed_currency_rate_hint(purchase)

      # Some clients submit cents as strings ("100"); normalize before the numeric comparisons below.
      submitted_tip_cents = params[:tip_cents].to_i

      if submitted_tip_cents > 0
        raise Purchase::PurchaseInvalid, "Tip is not allowed for this product" unless purchase.seller.tipping_enabled? && product.not_is_tiered_membership?

        raise Purchase::PurchaseInvalid, "Tip is too large for this purchase" if (purchase_params[:perceived_price_cents].ceil - submitted_tip_cents) < purchase.minimum_paid_price_cents

        # Listed-currency tip_cents must convert at the quote's locked rate, the same
        # rate prepare_for_charge! uses. A live-rate read here makes the submitted USD
        # tip miss the signed split by more than rounding slack and fail-closes as
        # buyer_currency_quote_invalid.
        purchase.build_tip(
          value_cents: submitted_tip_cents,
          value_usd_cents: get_usd_cents(product.price_currency_type, submitted_tip_cents, rate: locked_listed_rate)
        )
      end
      purchase.buyer_currency_quote_canonical_components = buyer_currency_quote_canonical_components_hint(purchase)

      validate_bundle_products

      purchase.wallet_payment = params[:wallet_type].present?
      purchase.tax_location_check_deferred = params[:confirmation_token].present?
      record_withdrawal_consent
      purchase.prepare_for_charge!(locked_rate: locked_listed_rate)

      purchase.build_purchase_wallet_type(wallet_type: params[:wallet_type]) if params[:wallet_type].present?

      payment_flow_attributes = PurchasePaymentFlow.attributes_for_checkout_params(params)
      # The purchase may still be unsaved here: `prepare_for_charge!` leaves it
      # unpersisted when a validation fails (for example, an invalid email).
      # Creating the dependent analytics row on an unsaved parent raises
      # ActiveRecord::RecordNotSaved, and a purchase that never saved has no
      # payment flow worth recording anyway.
      if payment_flow_attributes && purchase.persisted? && !purchase.free_purchase?
        begin
          purchase.create_purchase_payment_flow(payment_flow_attributes)
        rescue => e
          Rails.logger.error("Error recording purchase payment flow (purchase #{purchase.id}): #{e.class} => #{e.message}")
          ErrorNotifier.notify(e) { |report| report.add_metadata(:purchase, { id: purchase.id }) } unless e.is_a?(ActiveRecord::RecordNotUnique)
        end
      end

      # Make sure the giftee purchase is created successfully before attempting a charge
      create_giftee_purchase if purchase.is_gift_sender_purchase

      # For bundle purchases we create a payment method and set up future charges for it,
      # then process all purchases off-session in order to avoid multiple SCA pop-ups.
      purchase.charge!(off_session: purchase_params[:is_multi_buy]) unless purchase.is_part_of_combined_charge?

      raise Purchase::PurchaseInvalid, purchase.errors.full_messages[0] if purchase.errors.present?
    rescue Purchase::PurchaseInvalid => e
      if purchase.present?
        handle_purchase_failure
      else
        gift.mark_failed if gift.present?
      end
      return purchase, e.message
    end

    if purchase.requires_sca?
      # Check back later to see if the purchase has been completed. If not, transition to a failed state.
      FailAbandonedPurchaseWorker.perform_in(ChargeProcessor::TIME_TO_COMPLETE_SCA, purchase.id)
    else
      handle_purchase_success unless purchase.is_part_of_combined_charge?
    end

    return purchase, nil
  ensure
    inventory_semaphore.unlock(inventory_lock_token) if inventory_lock_token
    handle_purchase_failure if purchase&.persisted? && purchase.in_progress? &&
      !purchase.requires_sca? && !purchase.is_part_of_combined_charge?
  end

  private
    # Only the Stripe-verified path may lock listed conversion to the leftover quote rate.
    # PayPal/Braintree discard the signed components, so a rate hint here would reprice
    # those charges at Stripe's stale FX instead of the legacy live conversion.
    def listed_currency_rate_hint(purchase)
      buyer_currency_quote_rate_hint(purchase) || direct_listed_currency_rate_hint(purchase)
    end

    def buyer_currency_quote_rate_hint(purchase)
      return if params[:buyer_currency_quote].blank?
      return unless buyer_currency_quote_components_verified_path?
      return unless purchase.link.price_currency_type.to_s.downcase != Currency::USD

      Checkout::BuyerCurrencyQuote.listed_currency_rate_hint(
        token: params[:buyer_currency_quote],
        seller_id: purchase.seller.id,
        permalink: purchase.link.unique_permalink,
        currency: purchase.link.price_currency_type
      )
    end

    def direct_listed_currency_rate_hint(purchase)
      return if params[:buyer_currency_quote].present?
      return unless params[:payment_details_source] == PurchasePaymentFlow::PAYMENT_ELEMENT
      return unless purchase.link.price_currency_type.to_s.downcase != Currency::USD

      # Order::CreateService only supplies this as a BigDecimal after verifying the signed
      # payment-method-list token; a raw string here is client input and must not set the rate.
      rate = params[:direct_listed_currency_rate]
      rate.to_s("F") if rate.is_a?(BigDecimal) && rate.positive?
    end

    def buyer_currency_quote_canonical_components_hint(purchase)
      return if params[:buyer_currency_quote].blank?
      # Charge::CreateService discards the token for PayPal before verify!.
      # Do not make that token authoritative over the USD split.
      return unless buyer_currency_quote_components_verified_path?

      # Do not require a submit-time tip or a non-USD listing. Quote-time largest-remainder
      # can hand a cent to a different line — including a USD line in a mixed cart — so any
      # quoted line may arrive with tip_cents=0 and still need its signed split.

      hint = Checkout::BuyerCurrencyQuote.canonical_components_hint(
        token: params[:buyer_currency_quote],
        seller_id: purchase.seller.id,
        permalink: purchase.link.unique_permalink,
        currency: purchase.link.price_currency_type,
        uid: params[:buyer_currency_quote_line_uid],
        line_index: params[:buyer_currency_quote_line_index]
      )
      if hint == Checkout::BuyerCurrencyQuote::CANONICAL_COMPONENTS_UNBOUND
        purchase.errors.add(:base, Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
        purchase.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID
        raise Purchase::PurchaseInvalid, Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE
      end

      hint
    end

    def buyer_currency_quote_components_verified_path?
      return false if params.values_at(
        :paypal_order_id,
        :billing_agreement_id,
        :braintree_transient_customer_store_key,
        :braintree_device_data
      ).any?(&:present?)

      chargeable = purchase_params&.[](:chargeable)
      processor_id = chargeable.respond_to?(:charge_processor_id) ? chargeable.charge_processor_id : nil
      return true if processor_id.blank?

      processor_id == StripeChargeProcessor.charge_processor_id
    end

    def is_gift?
      !!params[:is_gift]
    end

    def should_check_for_restartable_subscription?
      product.is_recurring_billing && !is_gift? && !(@force_new_subscription && new_subscription_allowed?)
    end

    # Nobody is signed in to a checkout in a frame. The site around it knows its customer, so there
    # a guest may ask for a second membership too.
    def new_subscription_allowed?
      buyer.present? || (params[:embedded] && Feature.active?(CheckoutPresenter::EMBEDDED_CHECKOUT_FEATURE, product.user))
    end

    def handle_existing_subscription(inventory_locked: false)
      return nil if buyer.blank? && purchase_params[:email].blank?

      active_subscription = buyer.present? ?
        Subscription.active_for_product_and_buyer(product:, buyer:) :
        Subscription.active_for_product_and_email(product:, email: purchase_params[:email])

      if active_subscription.present?
        CustomerLowPriorityMailer.already_subscribed_checkout_attempt(active_subscription.id).deliver_later(queue: "low")

        error_message = if buyer.present?
          "You already have an active subscription to this membership. Visit your Library to manage it."
        else
          # A logged-out visitor entered an email that already has an active subscription
          # to this membership. This is an expected, fully-handled outcome: we block the
          # duplicate purchase and email the subscriber a reminder (see the mailer call
          # above). The error message tells the buyer exactly what happened and where the
          # management link went, so they don't get stuck retrying a blocked checkout.
          # (This does reveal that the email has a subscription; we accept that trade-off
          # here because a vague "something went wrong" left legitimate buyers stranded.)
          #
          # We log instead of reporting to Sentry: each occurrence used to be captured as
          # an info-level Sentry event (thousands of events for a non-defect), and the
          # report included the buyer's email address, which doesn't belong in Sentry.
          Rails.logger.info(
            "Existing subscription checkout attempt: subscription_id=#{active_subscription.id} product_id=#{product.id}"
          )
          "This email address already has an active subscription to this membership. We've emailed it a link to manage the subscription — check your inbox."
        end

        return nil, error_message
      end

      # A brand-new membership purchase paid with a slow payment method (like an ACH bank
      # debit) stays "in progress" for several business days before the subscription becomes
      # active. The active-subscription check above can't see it, so without this check the
      # buyer could accidentally start (and pay for) the same membership twice while the
      # first payment settles. The `payment_settling` scope only matches attempts whose
      # payment the processor actually confirmed, so abandoned checkout attempts don't block
      # the buyer from trying again.
      #
      # The Purchase-level `not_double_charged` validation already covers repeat attempts
      # from the same checkout email; matching on the buyer account here additionally covers
      # a signed-in buyer retrying with a different email.
      if buyer.present?
        settling_membership_purchase = Purchase.payment_settling
          .is_original_subscription_purchase
          .where(link_id: product.id, purchaser_id: buyer.id)

        if settling_membership_purchase.exists?
          return nil, "Your payment for this membership is still processing. We will email you a receipt as soon as it completes — please do not pay again."
        end
      end

      # Then check for lapsed subscriptions. Every deactivated one counts, not only restartable
      # ones: an ended or admin-cancelled membership would otherwise fall through and charge a
      # brand-new subscription from a stale cart line.
      lapsed_subscription = (
        buyer.present? ?
          Subscription.lapsed_for_product_and_buyer(product:, buyer:) :
          Subscription.lapsed_for_product_and_email(product:, email: purchase_params[:email])
      ).order(:deactivated_at, :id).last
      return nil unless lapsed_subscription.present?

      # Skipping the restart is not enough: the line would fall through and buy a second
      # subscription at today's price, so the line is refused before anything is charged.
      unless Checkout::RestartIntentToken.restart_intended?(@restart_intent, product:, buyer:, lapsed_at: lapsed_subscription.deactivated_at)
        Rails.logger.info(
          "Refused cart checkout of lapsed membership: subscription_id=#{lapsed_subscription.id} product_id=#{product.id}"
        )
        return nil, self.class.restart_not_requested_message(product)
      end

      restartable_subscription = buyer.present? ?
        Subscription.restartable_for_product_and_buyer(product:, buyer:) :
        Subscription.restartable_for_product_and_email(product:, email: purchase_params[:email])

      return nil unless restartable_subscription.present?

      if params[:perceived_free_trial_duration].present?
        if buyer.blank? && !restartable_subscription.gift?
          restartable_subscription.reusable_token
          CustomerMailer.subscription_magic_link(restartable_subscription.id, restartable_subscription.original_purchase.email).deliver_later(queue: "critical")
          return nil, "You weren't charged for this membership. Check your email to review the price and restart."
        end

        return nil, "You weren't charged for this membership. To restart it, open an earlier receipt for it and select Manage membership."
      end

      length_error = restart_length_mismatch_message(restartable_subscription)
      return nil, length_error if length_error.present?

      # A restart charges separately before the rest of this order can succeed.
      if purchase.add_on_main_purchase_ids.present?
        return nil, "Buy the required product first. Then restart this membership."
      end

      result = Subscription::RestartAtCheckoutService.new(
        subscription: restartable_subscription,
        product: product,
        params: params,
        buyer: buyer,
        manage_cookie_verified: !!@manage_cookie_verifier&.call(restartable_subscription)
      ).perform(inventory_locked:)

      if result[:success]
        if result[:requires_card_action]
          return nil, nil, result.slice(:success, :requires_card_action, :client_secret, :purchase)
        end

        purchase = result[:purchase] || restartable_subscription.original_purchase
        self.purchase = purchase
        Rails.logger.info("Subscription #{restartable_subscription.external_id} restarted during checkout for product #{product.id}")
        return purchase, nil
      else
        return nil, result[:error_message]
      end
    end

    def create_gift
      # `is_gift` can arrive with none of the gift fields set (hand-built or stale clients), and
      # `gift_params` is nil in that case while the lookups below read it as a hash.
      raise Purchase::PurchaseInvalid, "This gift is missing the recipient details. Please refresh the page and try again." if gift_params.blank?

      # A seller buying their own product can only ever be a test purchase, and test purchases were
      # never built for gifts, so this case has to be rejected. The message names what the seller
      # actually did and points at the supported way to give a product away, because the old wording
      # ("Test gift purchases have not been enabled yet.") described an internal capability and read
      # as a flag we could switch on for them, which generated support tickets asking us to do that.
      raise Purchase::PurchaseInvalid, "You can't gift your own product. To give it away for free, create a 100% off discount code under Checkout > Discounts and share the checkout link." if buyer == product.user
      raise Purchase::PurchaseInvalid, "You cannot gift a product to yourself. Please try gifting to another email." if giftee_email == purchase_params[:email]
      raise Purchase::PurchaseInvalid, "Gift purchases cannot be on installment plans." if params[:pay_in_installments]

      if product.can_gift?
        gift = product.gifts.build(
          giftee_email:,
          gift_note: gift_params[:gift_note],
          gifter_email: params[:purchase][:email],
          is_recipient_hidden: gift_params[:giftee_email].blank?,
          is_gifter_hidden: ActiveRecord::Type::Boolean.new.cast(gift_params[:hide_gifter]),
        )
        error_message = gift.save ? nil : gift.errors.full_messages[0]
        raise Purchase::PurchaseInvalid, error_message if error_message.present?

        gift
      else
        error_message = product.user.gifting_disabled? ? "The creator has disabled gifting for their products." : "Gifting is not yet enabled for pre-orders."
        raise Purchase::PurchaseInvalid, error_message
      end
    end

    def submitted_pre_discount_unit_price_cents
      submitted_total = Integer(purchase_params[:price_cents], exception: false)
      return if submitted_total.nil?

      unit_total = submitted_total - params[:tip_cents].to_i
      quantity = purchase.quantity.to_i
      return if unit_total.negative? || quantity <= 0 || unit_total % quantity != 0

      unit_total / quantity
    end

    def validate_perceived_price
      if purchase_params[:perceived_price_cents] && !Purchase::MAX_PRICE_RANGE.cover?(purchase_params[:perceived_price_cents])
        raise Purchase::PurchaseInvalid, "Purchase price is invalid. Please check the price."
      end
    end

    # Records nothing unless the consent applied to this sale, whatever the client sent.
    def record_withdrawal_consent
      return unless product.requires_withdrawal_consent?
      # The consent is about giving up the 14 days for digital content. A printed copy keeps them.
      return if purchase.printed_edition?
      return unless Product::WithdrawalConsent::WITHDRAWAL_CONSENT_COUNTRY_CODES.include?(Compliance::Countries.find_by_name(purchase.country)&.alpha2)

      # Only the final price reflects this product's share of a cart discount. A tip alone needs no consent.
      return unless purchase.calculate_display_price_with_discounts > purchase.tip&.value_cents.to_i

      version = params[:withdrawal_consent_version]
      unless Product::WithdrawalConsent::WITHDRAWAL_CONSENT_STATEMENTS.key?(version) &&
             params[:immediate_supply_consent].to_s == "true" && params[:loss_of_right_acknowledged].to_s == "true"
        raise Purchase::PurchaseInvalid, "Please confirm immediate delivery before you pay. If you don't see the checkboxes, refresh the page."
      end

      purchase.withdrawal_consent_at = Time.current.iso8601
      purchase.withdrawal_consent_version = version
    end

    def validate_zip_code
      country_code_for_validation = purchase_params[:country].presence || purchase_params[:sales_tax_country_code_election]

      if purchase_params[:perceived_price_cents].to_i > 0 && country_code_for_validation == Compliance::Countries::USA.alpha2 && UsZipCodes.identify_state_code(purchase_params[:zip_code]).nil?
        Rails.logger.info("Zip code #{purchase_params[:zip_code]} is invalid, customer email #{purchase_params[:email]}")
        raise Purchase::PurchaseInvalid, "You entered a ZIP Code that doesn't exist within your country."
      end
    end

    def perceived_price_matches_accepted_offer?(offer_code)
      return false unless offer_code

      original_offer_code = purchase.offer_code
      purchase.offer_code = offer_code
      purchase.minimum_paid_price_cents + params[:tip_cents].to_i == purchase_params[:perceived_price_cents].to_i
    ensure
      purchase.offer_code = original_offer_code if purchase
    end

    # The trial may be left out only by a quote for a line that restarts the signed-in buyer's lapsed
    # membership, which is charged at once with no trial.
    def restart_quoted_without_trial?
      should_check_for_restartable_subscription? && Subscription.restarts_at_checkout_for_buyer?(product:, buyer:)
    end

    def validate_perceived_free_trial_params
      return if is_gift?

      free_trial_params = params[:perceived_free_trial_duration]
      if product.free_trial_enabled?
        return if free_trial_params.blank? && restart_quoted_without_trial?

        if !free_trial_params.present? || !free_trial_params[:amount].present? || !free_trial_params[:unit].present?
          raise Purchase::PurchaseInvalid, "Invalid free trial information provided. Please try again."
        elsif free_trial_params[:amount].to_i != product.free_trial_duration_amount || free_trial_params[:unit] != product.free_trial_duration_unit
          raise Purchase::PurchaseInvalid, "The product's free trial has changed, please refresh the page!"
        end
      elsif free_trial_params.present?
        raise Purchase::PurchaseInvalid, "Invalid free trial information provided. Please try again."
      end
    end

    def validate_sold_with_main_product
      return unless product.sold_only_as_add_on?

      accepted_offer = Upsell.find_by_external_id(params[:accepted_offer][:id]) if params[:accepted_offer].present?
      return if accepted_offer&.sells_alone?(product) || product.main_product_bought?(buyer:, browser_guid: purchase.browser_guid)

      # Keep the qualifying lines at checkout. The seller can change the offer before the bank answers.
      placed = params.fetch(:placed_purchases, []).reject(&:is_preorder_authorization?)
      main_ids = product.main_products.where(id: placed.map(&:link_id)).ids
      if main_ids.any?
        qualifying = placed.select { main_ids.include?(_1.link_id) }
        # A restart that already succeeded is not charged through the new order.
        return if qualifying.any? { _1.purchase_state.in?(Purchase::ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH) }

        purchase.add_on_main_purchase_ids = qualifying.map(&:id)
        return
      end

      purchase.error_code = PurchaseErrorCode::NOT_FOR_SALE
      raise Purchase::PurchaseInvalid, "This product isn't sold on its own. Open its page to see what to buy it with."
    end

    def validate_bundle_products
      return unless product.is_bundle?

      # Not every client echoes the bundle contents back (the checkout page always does), so an
      # absent key is a contents mismatch, not a reason to raise.
      submitted_bundle_products = params[:bundle_products] || []
      bundle_products = product.bundle_products.alive.to_a
      # One read per validation, never answered from the request's query cache.
      held_product_ids = ProductSalesHold.uncached do
        ProductSalesHold.active.where(product_id: bundle_products.map(&:product_id)).distinct.pluck(:product_id).to_set
      end

      bundle_products.each do |bundle_product|
        if submitted_bundle_products.none? { _1[:product_id] == bundle_product.product.external_id && _1[:variant_id] == bundle_product.variant&.external_id && _1[:quantity].to_i == bundle_product.quantity }
          raise Purchase::PurchaseInvalid, "The bundle's contents have changed. Please refresh the page!"
        end

        # Refused here, before the charge: once the bundle is paid, its member purchases are created
        # whether or not the member is for sale.
        if held_product_ids.include?(bundle_product.product_id)
          purchase.error_code = PurchaseErrorCode::NOT_FOR_SALE
          raise Purchase::PurchaseInvalid, "#{bundle_product.product.name} is not currently for sale."
        end

        validate_bundle_component_inventory(bundle_product)
      end
    end

    # Validated under the bundle's product_inventory lock, before purchase.charge! — refusing here
    # costs the buyer nothing. Only closes the non-concurrent hole (verdict computed then discarded);
    # the multi-lock direct-vs-bundle/bundle-vs-bundle race is gumroad-private#1786 items 2-4.
    def validate_bundle_component_inventory(bundle_product)
      requested_quantity = bundle_product.quantity * purchase.quantity
      component = bundle_product.product.reload

      # A variant can have stock left while its product-wide cap is exhausted (or vice versa),
      # so both must be checked — checking only one lets the other's cap be silently oversold.
      remaining = if bundle_product.variant.present?
        [bundle_product.variant.reload.quantity_left, component.remaining_for_sale_count].compact.min
      else
        component.remaining_for_sale_count
      end

      # nil means uncapped, so there is nothing to enforce.
      return if remaining.nil?
      return if remaining >= requested_quantity

      raise Purchase::PurchaseInvalid,
            "#{component.name} is no longer available in the quantity this bundle includes. Please refresh the page!"
    end

    # A restart keeps the length the membership started with, so a buyer who picked another length
    # is told before anything is charged. The seller can have changed the length since then.
    def restart_length_mismatch_message(subscription)
      if params[:renews_after_duration].to_s.empty? || !product.offers_membership_length_choice?
        # Checkout offered no choice, so it said the membership ends. A buyer who picked renewing
        # earlier would be charged past that. A plan change does not copy the pick to its purchase.
        return unless product.duration_in_months.present? && !subscription.has_fixed_length? && subscription.true_original_purchase.renews_after_duration?

        return "You weren't charged for this membership. Your earlier membership had no end date. To restart it, select Manage membership in your receipt."
      end

      picked_months = product.duration_in_months unless product.renews_after_duration?(params[:renews_after_duration])
      earlier_months = subscription.fixed_length_in_months
      return if picked_months == earlier_months
      return "You weren't charged for this membership. To restart your earlier membership, change Length to \"Renews automatically\"." if earlier_months.nil?

      length = earlier_months == 1 ? "one month" : "#{earlier_months} months"
      return "You weren't charged for this membership. To restart your earlier membership, change Length to \"Ends after #{length}\"." if earlier_months == product.duration_in_months

      "You weren't charged for this membership. Your earlier membership was for #{length}. To restart it, select Manage membership in your receipt."
    end

    def build_purchase(params_for_purchase)
      params_for_purchase[:country] = ISO3166::Country[params_for_purchase[:country]]&.common_name

      purchase = product.sales.build(params_for_purchase)
      purchase.authenticated_offer_code_buyer = buyer
      # A collab product credits its collaborator through `affiliate`. The direct affiliate who
      # referred the sale (vetted by OrdersController#fetch_affiliates) is kept as a second credit.
      referring_affiliate = purchase.affiliate
      purchase.affiliate = product.collaborator if product.collaborator.present?
      should_ship = product.is_physical || product.require_shipping || product.printed_bundle_products.any? ||
        Array(params[:variants]).any? { product.current_base_variants.find_by_external_id(_1)&.ships_as_printed_edition? }
      purchase.country = nil unless should_ship
      purchase.country ||= ISO3166::Country[params_for_purchase[:sales_tax_country_code_election]]&.common_name
      set_purchaser_for(purchase, params_for_purchase[:email])
      purchase.is_installment_payment = params[:pay_in_installments] && product.allow_installment_plan?
      purchase.installment_plan = product.installment_plan if purchase.is_installment_payment
      purchase.renews_after_duration = !is_gift? && product.renews_after_duration?(params[:renews_after_duration])
      purchase.save_card = !!params_for_purchase[:save_card] || (product.is_recurring_billing && !is_gift?) || purchase.is_preorder_authorization || purchase.is_installment_payment
      purchase.seller = product.user
      purchase.assign_direct_affiliate_for_collab(referring_affiliate) if referring_affiliate.present? && referring_affiliate != purchase.affiliate
      purchase.is_gift_sender_purchase = is_gift? unless params_for_purchase.has_key?(:is_gift_receiver_purchase)
      purchase.offer_code = product.find_offer_code(code: purchase.discount_code.downcase.strip) if purchase.discount_code.present?
      if purchase.offer_code.present? && product.default_offer_code.present? && purchase.offer_code.id == product.default_offer_code.id
        purchase.default_offer_code_id = purchase.offer_code.id
      end
      purchase.business_vat_id = (params_for_purchase[:business_vat_id] && params_for_purchase[:business_vat_id].size > 0 ? params_for_purchase[:business_vat_id] : nil)
      purchase.is_original_subscription_purchase = (product.is_recurring_billing && !params_for_purchase[:is_gift_receiver_purchase]) || purchase.is_installment_payment
      purchase.is_free_trial_purchase = product.free_trial_enabled? && !is_gift?
      purchase.should_exclude_product_review = product.free_trial_enabled? && !is_gift?

      if params[:variants].present?
        params[:variants].each do |external_id|
          variant = product.current_base_variants.find_by_external_id(external_id)
          if variant.present?
            purchase.variant_attributes << variant
          else
            purchase.errors.add(:base, "The product's variants have changed, please refresh the page!")
            raise Purchase::PurchaseInvalid, "The product's variants have changed, please refresh the page!"
          end
        end
      elsif product.is_tiered_membership
        purchase.variant_attributes << product.tiers.first
      elsif product.is_physical && product.skus.is_default_sku.present?
        purchase.variant_attributes << product.skus.is_default_sku.first
      end

      # After the variants: a printed edition is what makes a digital product's purchase shippable.
      Shipment.create(purchase:) if should_ship

      if product.native_type == Link::NATIVE_TYPE_CALL
        start_time = Time.zone.parse(params[:call_start_time] || "")
        duration_in_minutes = purchase.variant_attributes.first&.duration_in_minutes

        if start_time.blank? || duration_in_minutes.blank?
          raise Purchase::PurchaseInvalid, "Please select a start time."
        end

        end_time = start_time + duration_in_minutes.minutes
        purchase.build_call(start_time:, end_time:)
      end

      build_custom_fields(purchase, params[:custom_fields] || [], product:)

      product.bundle_products.alive.each do |bundle_product|
        # Temporarily create custom fields on the bundle purchase in case it can't complete yet due to SCA.
        # The custom fields will be moved to each product purchase when the receipt is generated.
        custom_fields_params = params[:bundle_products]&.find { _1[:product_id] == bundle_product.product.external_id }&.dig(:custom_fields)
        build_custom_fields(purchase, custom_fields_params || [], bundle_product:)
      end

      purchase.url_parameters = parse_url_parameters(params_for_purchase[:url_parameters])
      purchase
    end

    def build_custom_fields(purchase, custom_fields_params, product: nil, bundle_product: nil)
      values = custom_fields_params.to_h { [_1[:id], _1[:value]] }
      (product || bundle_product.product).checkout_custom_fields.each do |custom_field|
        next if custom_field.type == CustomField::TYPE_TEXT && !custom_field.required? && values[custom_field.external_id].blank?
        purchase.purchase_custom_fields << PurchaseCustomField.build_from_custom_field(custom_field:, value: values[custom_field.external_id], bundle_product:)
      end
    end

    def create_giftee_purchase
      giftee_purchase_params = purchase_params.except(:discount_code, :paypal_order_id).merge(
        email: giftee_email,
        is_multi_buy: false,
        is_preorder_authorization: false,
        perceived_price_cents: 0,
        is_gift_sender_purchase: false,
        is_gift_receiver_purchase: true
      )
      giftee_purchase = build_purchase(giftee_purchase_params)
      giftee_purchase.purchaser = giftee_purchaser
      giftee_purchase.gift_received = gift
      giftee_purchase.process!
      raise Purchase::PurchaseInvalid, giftee_purchase.errors.full_messages[0] if giftee_purchase.errors.present?
    end

    def giftee_purchaser
      @_giftee_purchaser ||= if gift_params[:giftee_id].present?
        User.alive.find_by_external_id(gift_params[:giftee_id])
      else
        # Same rule as set_purchaser_for: an unconfirmed account may not own the address.
        user = User.alive.by_email(gift_params[:giftee_email]).last
        user if user&.confirmed?
      end
    end

    def giftee_email
      giftee_purchaser&.email || gift_params[:giftee_email]
    end

    def build_preorder(locked_rate: nil)
      raise Purchase::PurchaseInvalid, "The product was just released. Refresh the page to purchase it." unless product.is_in_preorder_state?

      self.preorder = product.preorder_link.build_preorder(purchase)
      if purchase.is_part_of_combined_charge?
        purchase.prepare_for_charge!(locked_rate:)
      else
        preorder.authorize!(locked_rate:)
        error_message = preorder.errors.full_messages[0]
        if purchase.is_test_purchase?
          preorder.mark_test_authorization_successful!
        elsif error_message.present?
          raise Purchase::PurchaseInvalid, error_message
        elsif purchase.requires_sca?
          # Leave the preorder in `in_progress` state until the the required UI action is completed.
          # Check back later to see if it has been completed. If not, transition to a failed state.
          FailAbandonedPurchaseWorker.perform_in(ChargeProcessor::TIME_TO_COMPLETE_SCA, purchase.id)
        else
          preorder.mark_authorization_successful!
        end
      end
    end

    def set_purchaser_for(purchase, purchase_email)
      if buyer.present?
        purchase.purchaser = buyer unless purchase.is_gift_receiver_purchase
      else
        user_from_email = User.find_by(email: purchase_email)
        # Anyone can sign up with an address they do not own. Confirmation attaches these
        # purchases later through AttachPastPurchasesToUserWorker.
        user_from_email = nil unless user_from_email&.confirmed?
        # This limits test purchase to be done in logged out mode
        if purchase.link.user != user_from_email
          purchase.purchaser = user_from_email
        end
      end
    end

    def parse_url_parameters(url_parameters_string)
      return nil if url_parameters_string.blank?

      url_parameters_string.tr!("'", "\"") if /{ *'/.match?(url_parameters_string)
      JSON.parse(url_parameters_string)
    rescue JSON::ParserError
      nil
    end
end

class Purchase::PurchaseInvalid < StandardError; end
