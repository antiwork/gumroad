# frozen_string_literal: true

class PaypalChargeProcessor
  extend PaypalApiResponse
  extend CurrencyHelper

  DISPLAY_NAME = "PayPal"

  MAXIMUM_DESCRIPTOR_LENGTH = 22

  MAXIMUM_ITEM_NAME_LENGTH = 127

  PAYPAL_VALID_CHARACTERS_REGEX = /[^A-Z0-9. ]/i
  private_constant :PAYPAL_VALID_CHARACTERS_REGEX

  DISPUTE_OUTCOME_SELLER_FAVOUR = %w[RESOLVED_SELLER_FAVOUR CANCELED_BY_BUYER DENIED].freeze
  private_constant :DISPUTE_OUTCOME_SELLER_FAVOUR

  DISPUTE_OUTCOME_BUYER_FAVOUR = %w[RESOLVED_BUYER_FAVOUR RESOLVED_WITH_PAYOUT ACCEPTED].freeze
  private_constant :DISPUTE_OUTCOME_BUYER_FAVOUR

  DISPUTE_OUTCOME_NO_DECISION = %w[NONE].freeze
  private_constant :DISPUTE_OUTCOME_NO_DECISION

  # The most PayPal lets an account send in one transaction.
  # https://www.paypal.com/us/smarthelp/article/whats-the-maximum-amount-i-can-send-with-my-paypal-account-faq732
  MAX_CHARGE_USD_CENTS = 60_000_00

  # https://developer.paypal.com/docs/api/orders/v1/
  VALID_TRANSACTION_STATUSES = %w(created approved completed)

  def self.charge_processor_id
    "paypal"
  end

  def self.handle_paypal_event(paypal_event)
    raise "Event for transaction #{paypal_event.try(:[], 'txn_id')} does not have an invoice field" if paypal_event["invoice"].nil?

    event_type = determine_paypal_event_type(paypal_event)
    return if event_type.nil?

    parent_txn_id = paypal_event["parent_txn_id"]

    # Only process dispute won events if the original payment status tells us the payment is in the completed state.
    # PayPal tells us the original reversal (created at dispute creation) was cancelled just before telling us we lost the dispute,
    # so we check the payment status of the main transaction to know what the cancelled reversal message is really telling us.
    return if event_type == ChargeEvent::TYPE_DISPUTE_WON && PaypalChargeProcessor.new.get_charge(parent_txn_id).paypal_payment_status != PaypalApiPaymentStatus::COMPLETED

    currency = paypal_event["mc_currency"].downcase
    fee_cents = Money.new(paypal_event["mc_fee"].to_f * 100, currency).cents if paypal_event["mc_fee"]

    event = ChargeEvent.new
    event.type = event_type
    event.charge_event_id = paypal_event["txn_id"]
    event.charge_processor_id = BraintreeChargeProcessor.charge_processor_id
    event.charge_reference = if paypal_event["invoice"].to_s.starts_with?(Charge::COMBINED_CHARGE_PREFIX)
      charge = Charge.find_by_external_id!(paypal_event["invoice"].sub(Charge::COMBINED_CHARGE_PREFIX, ""))
      Charge::COMBINED_CHARGE_PREFIX + charge.id.to_s
    else
      paypal_event["invoice"]
    end
    event.comment = paypal_event["reason_code"] || paypal_event["payment_status"]
    event.created_at = DateTime.parse(paypal_event["payment_date"])
    event.extras = { "fee_cents" => fee_cents } if fee_cents
    event.flow_of_funds = nil

    ChargeProcessor.handle_event(event)
  end

  # Events like PAYMENT.CAPTURE.REFUNDED, PAYMENT.CAPTURE.COMPLETED are just
  # acknowledgements from PayPal. We get all the information in events(handled
  # in the method below) hence, we don't do anything on these events.
  def self.handle_order_events(event_info)
    # Use the master DB to ensure we're looking at the latest version and have the latest state.
    ApplicationRecord.connected_to(role: :writing) do
      case event_info["event_type"]
      when PaypalEventType::CUSTOMER_DISPUTE_CREATED
        handle_dispute_created_event(event_info)
      when PaypalEventType::CUSTOMER_DISPUTE_RESOLVED
        handle_dispute_resolved_event(event_info)
      when PaypalEventType::PAYMENT_CAPTURE_COMPLETED
        handle_payment_capture_completed_event(event_info)
      when PaypalEventType::PAYMENT_CAPTURE_DENIED
        handle_payment_capture_denied_event(event_info)
      when PaypalEventType::PAYMENT_CAPTURE_REVERSED
        handle_payment_capture_reversed_event(event_info)
      when PaypalEventType::PAYMENT_CAPTURE_REFUNDED
        handle_payment_capture_refunded_event(event_info)
      end
    end
  end

  def self.handle_dispute_created_event(event_info)
    handle_dispute_event(event_info, ChargeEvent::TYPE_DISPUTE_FORMALIZED)
  rescue StandardError => e
    raise ChargeProcessorError, build_error_message(e.message, event_info)
  end
  private_class_method :handle_dispute_created_event

  def self.handle_dispute_resolved_event(event_info)
    resource = event_info.fetch("resource")
    outcome = resource["dispute_outcome"]
    raw_outcome_code = outcome.is_a?(Hash) ? outcome["outcome_code"] : nil
    outcome_code = raw_outcome_code.to_s.upcase

    # An absent outcome_code means PayPal did not report a decision, and a code outside the
    # documented set (see determine_resolved_dispute_event_type) is one we cannot classify.
    # Falling through classifies either as LOST, which permanently withholds the dispute-won
    # credit reversing the debit taken at formalization, and emails the seller that they
    # lost — PayPal does not re-send, so no later webhook undoes either. A dispute left
    # `formalized` can still resolve either way.
    unless DISPUTE_OUTCOME_SELLER_FAVOUR.include?(outcome_code) || DISPUTE_OUTCOME_BUYER_FAVOUR.include?(outcome_code)
      # NONE is a documented code, not an unknown one — give it its own monitoring
      # fingerprint so an alert on unrecognized codes stays meaningful.
      outcome_descriptor = if outcome_code.blank?
        "no outcome_code"
      elsif DISPUTE_OUTCOME_NO_DECISION.include?(outcome_code)
        "outcome_code NONE (closed without a decision)"
      else
        "unrecognized outcome_code"
      end
      ErrorNotifier.notify(
        "PayPal CUSTOMER.DISPUTE.RESOLVED with #{outcome_descriptor}; dispute left unresolved",
        outcome_code: raw_outcome_code,
        paypal_dispute_id: resource["dispute_id"],
        dispute_status: resource["status"],
        seller_transaction_id: resource.dig("disputed_transactions", 0, "seller_transaction_id"),
        webhook_event_id: event_info["id"]
      )
      return
    end

    event_type = determine_resolved_dispute_event_type(outcome_code)
    handle_dispute_event(event_info, event_type)
  rescue StandardError => e
    raise ChargeProcessorError, build_error_message(e.message, event_info)
  end
  private_class_method :handle_dispute_resolved_event

  def self.handle_payment_capture_completed_event(event_info)
    resource = event_info.fetch("resource")
    capture_id = resource.fetch("id")
    sync_pending_order_capture(resource)

    paypal_fee = resource.dig("seller_receivable_breakdown", "paypal_fee")
    return if paypal_fee.blank?

    purchase = Purchase.successful.find_by(stripe_transaction_id: capture_id)
    return unless purchase

    fee_cents = paypal_fee_cents(paypal_fee["value"], paypal_fee["currency_code"])
    unless fee_cents
      ErrorNotifier.notify(
        "PayPal capture completed webhook: fee has unsupported precision; skipping fee update",
        capture_id: event_info.dig("resource", "id"),
        fee_currency: paypal_fee["currency_code"],
        fee_value: paypal_fee["value"],
        webhook_event_id: event_info["id"]
      )
      return
    end

    purchase.processor_fee_cents_currency = paypal_fee["currency_code"]
    purchase.processor_fee_cents = fee_cents
    purchase.save!
  end
  private_class_method :handle_payment_capture_completed_event

  def self.paypal_fee_cents(value, currency)
    scaled_fee = BigDecimal(value) * unit_scaling_factor(currency)
    scaled_fee.to_i if scaled_fee.finite? && scaled_fee == scaled_fee.to_i
  rescue ArgumentError, TypeError, FloatDomainError
    nil
  end
  private_class_method :paypal_fee_cents

  def self.handle_payment_capture_denied_event(event_info)
    resource = event_info.fetch("resource")
    return if sync_pending_order_capture(resource)
    refund_purchase(capture_id: resource["id"])
  end
  private_class_method :handle_payment_capture_denied_event

  def self.sync_pending_order_capture(resource)
    capture_id = resource["id"]
    return false if capture_id.blank?
    order_id = resource.dig("supplementary_data", "related_ids", "order_id")
    purchases = order_id.present? ? Purchase.where(paypal_order_id: order_id) : Purchase.where(stripe_transaction_id: capture_id)
    pending = purchases.in_progress.select { |purchase| purchase.charge&.buyer_approved_paypal_order? }
    pending.each do |purchase|
      if purchase.stripe_status == PaypalApiPaymentStatus::PENDING
        purchase.sync_status_with_charge_processor
        next unless purchase.reload.in_progress?
      end
      # The webhook can arrive before the checkout or PayPal has saved the final status.
      raise ChargeProcessorUnavailableError, "PayPal order #{purchase.paypal_order_id} is awaiting capture reconciliation"
    end
    pending.any?
  end
  private_class_method :sync_pending_order_capture

  def self.handle_payment_capture_refunded_event(event_info)
    resource = event_info.fetch("resource")
    refund_id = resource.fetch("id")
    return if Refund.where(processor_refund_id: refund_id).exists?

    capture_url = resource.fetch("links").find { |link| link["href"].include?("/v2/payments/captures/") }
    capture_id = capture_url["href"].split("/").last

    # The seller-payable total is cumulative for the capture; using it here overstates every
    # partial refund after the first. Skip incomplete current amounts instead of over-debiting.
    refund_amount = resource["amount"]
    raw_refund_currency = refund_amount["currency_code"] if refund_amount.is_a?(Hash)
    raw_refund_value = refund_amount["value"] if refund_amount.is_a?(Hash)
    unless refund_amount.is_a?(Hash) && refund_amount.values_at("currency_code", "value").all?(&:present?)
      ErrorNotifier.notify(
        "PayPal refund webhook: current refund amount is missing; skipping automatic refund",
        capture_id:,
        processor_refund_id: refund_id,
        refund_currency: raw_refund_currency,
        refund_value: raw_refund_value,
        webhook_event_id: event_info["id"],
        webhook_event_type: event_info["event_type"]
      )
      return
    end

    # The capture settles in the seller's PayPal primary currency, which is wider than the
    # currencies Gumroad prices products in — don't gate on CURRENCY_CHOICES, or refunds stop
    # recording for every seller paid in MXN/MYR/SEK/THB/HUF/DKK/NOK. Convert and fail closed
    # only when the amount or its USD rate is unusable.
    begin
      refund_currency = raw_refund_currency.to_s.downcase
      scaled_refund_amount = BigDecimal(raw_refund_value) * unit_scaling_factor(refund_currency)
      refund_amount_cents = scaled_refund_amount.to_i
      valid_amount = scaled_refund_amount == refund_amount_cents && refund_amount_cents.positive?
      usd_amount_cents = get_usd_cents(refund_currency, refund_amount_cents) if valid_amount
    rescue ArgumentError, TypeError, FloatDomainError
      usd_amount_cents = nil
    end

    unless valid_amount && usd_amount_cents.to_i.positive?
      ErrorNotifier.notify(
        "PayPal refund webhook: current refund amount is invalid; skipping automatic refund",
        capture_id:,
        processor_refund_id: refund_id,
        refund_currency: raw_refund_currency,
        refund_value: raw_refund_value,
        webhook_event_id: event_info["id"],
        webhook_event_type: event_info["event_type"]
      )
      return
    end

    refund_purchase(capture_id:, usd_amount_cents:,
                    processor_refund: OpenStruct.new({ id: refund_id, status: resource["status"] }),
                    skip_if_capture_shared: true)
  end
  private_class_method :handle_payment_capture_refunded_event

  # Refund amounts are per event, but PayPal documents reversals separately; preserve their
  # established cumulative-total behavior.
  def self.handle_payment_capture_reversed_event(event_info)
    refund_id = event_info["resource"]["id"]
    return if Refund.where(processor_refund_id: refund_id).exists?

    capture_url = event_info["resource"]["links"].find { |link| link["href"].include?("/v2/payments/captures/") }
    capture_id = capture_url["href"].split("/").last

    refunded_amount = event_info["resource"]["seller_payable_breakdown"]["total_refunded_amount"]["value"]
    refund_currency = event_info["resource"]["seller_payable_breakdown"]["total_refunded_amount"]["currency_code"]
    usd_amount_cents = get_usd_cents(refund_currency.downcase, (refunded_amount.to_f * unit_scaling_factor(refund_currency)).to_i)

    refund_purchase(capture_id:, usd_amount_cents:,
                    processor_refund: OpenStruct.new({ id: refund_id, status: event_info["resource"]["status"] }),
                    skip_if_capture_shared: true)
  end
  private_class_method :handle_payment_capture_reversed_event

  def self.refund_purchase(capture_id:, usd_amount_cents: nil, processor_refund: nil, skip_if_capture_shared: false)
    raise ArgumentError, "No PayPal transaction id found in refund webhook" if capture_id.blank?

    purchase = Purchase.find_by(stripe_transaction_id: capture_id)
    return unless purchase&.successful?

    # A single PayPal capture can back multiple Purchase rows (a multi-item cart from one seller
    # is charged as one capture). Looking a purchase up by the capture id alone finds only ONE of
    # those rows, so blindly recording the capture's refund against it can mark the wrong item
    # refunded. Real incident: a partial refund issued for two FAILED (undelivered, never-credited)
    # items in a 3-item cart was recorded against the cart's one successful purchase, flipped it to
    # fully refunded, and revoked the buyer's Library access to the item they paid for and kept.
    # When sibling purchases share this capture (same capture id, or same PayPal order with no
    # capture of their own — e.g. failed rows), we can't tell which item the refund belongs to,
    # so skip the automatic refund and alert a human to attribute it manually instead. Siblings
    # from the same PayPal order that carry a DIFFERENT capture id (multi-seller carts get one
    # capture per seller) are unambiguous and do not block the refund, and neither do free
    # ($0) siblings since a refund can never belong to them.
    # This ambiguity only exists for item-level money-back webhooks — PAYMENT.CAPTURE.REFUNDED
    # and PAYMENT.CAPTURE.REVERSED both route here and both opt in via skip_if_capture_shared
    # (a reversal on a shared capture is just as ambiguous as a refund, so it also deserves
    # human review). Whole-capture events like PAYMENT.CAPTURE.DENIED mean the entire capture
    # failed and must keep unwinding unconditionally.
    if skip_if_capture_shared
      # Free ($0) siblings can never be what the refund belongs to, so they don't make the
      # capture ambiguous. Keep siblings whose price is NULL, though: price_cents is a
      # nullable column, and an unknown price tells us nothing about whether money moved
      # for that row — excluding NULLs (a bare price_cents > 0) would let the refund
      # auto-apply in exactly the rows we can't attribute. Unknown price stays ambiguous
      # and fails toward manual review.
      paid_or_unknown_price = "price_cents IS NULL OR price_cents > 0"
      # Run the capture-id lookup and the order-id lookup as two separate queries instead
      # of one relation combined with `.or`. The combined OR made MySQL give up on both
      # secondary indexes and range-scan the purchases PRIMARY key (~165M rows in
      # production), which blew the 5-minute statement timeout every time — so the refund
      # webhook could never record a refund for any purchase with a PayPal order id.
      # Queried separately, each lookup uses its own index
      # (index_purchases_on_stripe_transaction_id / index_purchases_on_paypal_order_id)
      # and returns in milliseconds. The Ruby-side union keeps the result identical.
      sibling_purchase_ids = Purchase.where.not(id: purchase.id)
                                     .where(stripe_transaction_id: capture_id)
                                     .where(paid_or_unknown_price)
                                     .pluck(:id)
      if purchase.paypal_order_id.present?
        # Siblings from the same PayPal order with no capture of their own (failed rows)
        # or with this same capture id are the ambiguous ones; see the comment above.
        sibling_purchase_ids |= Purchase.where.not(id: purchase.id)
                                        .where(paypal_order_id: purchase.paypal_order_id)
                                        .where(stripe_transaction_id: [nil, "", capture_id])
                                        .where(paid_or_unknown_price)
                                        .pluck(:id)
      end
      if sibling_purchase_ids.any?
        ErrorNotifier.notify(
          "PayPal refund webhook: capture is shared by multiple purchases; skipping automatic refund attribution",
          capture_id:,
          resolved_purchase_id: purchase.id,
          sibling_purchase_ids:,
          usd_amount_cents:,
          processor_refund_id: processor_refund&.id
        )
        return
      end
    end

    purchase.reload
    purchase.with_lock do
      next unless purchase.successful?

      # The entry lookup can miss an uncommitted refund. Re-check under the same
      # purchase lock held by refund_purchase! so racing deliveries serialize.
      next if processor_refund&.id.present? && Refund.where(processor_refund_id: processor_refund.id).exists?

      refundable_cents = purchase.gross_amount_refundable_cents
      unless refundable_cents.positive?
        # An item-level refund whose money we can't book: PayPal moved funds for a purchase
        # our books already consider fully refunded, so someone has to reconcile it. A DENIED
        # capture (no amount) reaching here just means both sides already agree.
        if usd_amount_cents.present?
          ErrorNotifier.notify(
            "PayPal refund webhook: purchase has nothing left to refund; skipping automatic refund",
            capture_id:,
            purchase_id: purchase.id,
            usd_amount_cents:,
            processor_refund_id: processor_refund&.id
          )
        end
        next
      end

      # Both values are canonical US dollar cents. When PayPal gains buyer-currency support,
      # this comparison and the US-dollar flow of funds below must be revisited.
      usd_cents_to_refund = usd_amount_cents.present? ?
                              [usd_amount_cents, refundable_cents].min :
                              refundable_cents

      flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, usd_cents_to_refund)
      purchase.refund_purchase!(flow_of_funds, purchase.seller_id, processor_refund)
    end
  end
  private_class_method :refund_purchase

  def self.handle_dispute_event(event_info, event_type)
    event = ChargeEvent.new
    event.type = event_type
    event.charge_event_id = event_info["resource"]["dispute_id"]
    event.charge_processor_id = PaypalChargeProcessor.charge_processor_id
    event.charge_id = event_info["resource"]["disputed_transactions"][0]["seller_transaction_id"]
    event.comment = event_info["resource"]["reason"] || event_info["resource"]["status"]
    event.created_at = DateTime.parse(event_info["resource"]["create_time"])
    event.extras = {
      reason: event_info["resource"]["reason"] || event_info["resource"]["status"],
      charge_processor_dispute_id: event_info["resource"]["dispute_id"]
    }
    event.flow_of_funds = nil

    ChargeProcessor.handle_event(event)
  end

  def self.determine_resolved_dispute_event_type(dispute_outcome)
    if DISPUTE_OUTCOME_SELLER_FAVOUR.include? dispute_outcome.upcase
      ChargeEvent::TYPE_DISPUTE_WON
    else
      ChargeEvent::TYPE_DISPUTE_LOST
    end
  end

  def self.generate_billing_agreement_token(shipping: false)
    paypal_rest_api = PaypalRestApi.new
    api_response = paypal_rest_api.generate_billing_agreement_token(shipping:)

    log_paypal_api_response("Generate billing agreement token", nil, api_response)
    if paypal_rest_api.successful_response?(api_response) && api_response.result.token_id.present?
      api_response.result.token_id
    else
      raise ChargeProcessorError, build_error_message(api_response.status_code, api_response.result)
    end

  rescue => e
    raise ChargeProcessorError, build_error_message(e.message, e.backtrace)
  end

  def self.create_billing_agreement(billing_agreement_token_id:)
    paypal_rest_api = PaypalRestApi.new
    api_response = paypal_rest_api.create_billing_agreement(billing_agreement_token_id:)

    log_paypal_api_response("Create billing agreement", billing_agreement_token_id, api_response)
    if paypal_rest_api.successful_response?(api_response) && api_response.result.id.present?
      open_struct_to_hash(api_response.result).as_json
    else
      raise ChargeProcessorError, build_error_message(api_response.status_code, api_response.result)
    end

  rescue => e
    raise ChargeProcessorError, build_error_message(e.message, e.backtrace)
  end

  def self.fetch_order(order_id:)
    paypal_rest_api = PaypalRestApi.new
    api_response = paypal_rest_api.fetch_order(order_id:)

    log_paypal_api_response("Fetch Order", order_id, api_response)
    if paypal_rest_api.successful_response?(api_response)
      open_struct_to_hash(api_response.result).as_json
    else
      message = build_error_message(api_response.status_code, api_response.result)
      raise ChargeProcessorOrderNotFoundError, message if order_not_found_response?(api_response)

      raise ChargeProcessorError, message
    end
  end

  # PayPal's refund status is the only place a refund we accepted can turn out to have
  # failed after the fact. Non-2xx raises, so callers must treat a raise as "unknown" —
  # never as a failure — and leave the refund alone.
  def self.fetch_refund_status(processor_refund_id:, merchant_account:)
    paypal_rest_api = PaypalRestApi.new
    api_response = paypal_rest_api.fetch_refund(refund_id: processor_refund_id, merchant_account:)

    log_paypal_api_response("Fetch Refund", processor_refund_id, api_response)
    if paypal_rest_api.successful_response?(api_response)
      api_response.result.status
    else
      issue = paypal_rejection_issue(api_response)
      issue ||= api_response.result.error if api_response.result.respond_to?(:error)
      raise ChargeProcessorInvalidRequestError.new(
        build_error_message(api_response.status_code, api_response.result), processor_error_code: issue
      )
    end
  end

  def self.paypal_order_info(purchase)
    merchant_account = purchase.merchant_account || purchase.seller.merchant_account(charge_processor_id)
    currency = merchant_account.currency

    create_purchase_unit_info(permalink: purchase.link.unique_permalink,
                              item_name: order_item_name(purchase),
                              currency:,
                              merchant_id: merchant_account.charge_processor_merchant_id,
                              descriptor: sanitize_for_paypal(purchase.statement_description, MAXIMUM_DESCRIPTOR_LENGTH),
                              invoice_id: purchase.external_id,
                              price_cents_usd: price_cents(purchase),
                              shipping_cents_usd: purchase.shipping_cents,
                              tax_cents_usd: tax_cents(purchase),
                              fee_cents_usd: purchase.total_transaction_amount_for_gumroad_cents,
                              total_cents_usd: purchase.total_transaction_cents,
                              quantity: order_item_quantity(purchase),
                              tax_inclusive: purchase.was_priced_tax_inclusive?)
  end

  # PayPal charges whole cents for each copy, and a price without its tax rarely divides evenly by the
  # quantity. So when the listed price includes tax, all copies go on the order as one item at the
  # full price, and the buyer pays the price they saw.
  def self.order_item_quantity(purchase)
    purchase.was_priced_tax_inclusive? ? 1 : purchase.quantity
  end

  def self.order_item_name(purchase)
    name = sanitize_for_paypal(purchase.link.name, MAXIMUM_ITEM_NAME_LENGTH).presence ||
      sanitize_for_paypal(purchase.link.general_permalink, MAXIMUM_ITEM_NAME_LENGTH)
    return name if order_item_quantity(purchase) == purchase.quantity

    "#{purchase.quantity} x #{name}"[0...MAXIMUM_ITEM_NAME_LENGTH]
  end

  def self.create_order_from_purchase(purchase)
    purchase_unit_info = paypal_order_info(purchase)
    create_order(purchase_unit_info)
  end

  def self.create_order_from_charge(charge)
    purchase_unit_info = paypal_order_info_from_charge(charge)
    create_order(purchase_unit_info)
  end

  # One-time checkout order for a single-line, single-unit purchase. Unlike
  # create_order_from_purchase this runs before any purchase row exists, so the amounts arrive
  # already derived by Checkout::PaypalOneTimeOrder — but the payee, the descriptor and Gumroad's
  # platform fee are still built here from server data, never from the request.
  def self.create_one_time_order(product:, price_cents_usd:, tax_cents_usd:, fee_cents_usd:, quantity:)
    merchant_account = product.user.merchant_account(charge_processor_id)
    item_name = sanitize_for_paypal(product.name, MAXIMUM_ITEM_NAME_LENGTH).presence ||
      sanitize_for_paypal(product.general_permalink, MAXIMUM_ITEM_NAME_LENGTH)

    create_order(create_purchase_unit_info(permalink: product.unique_permalink,
                                           item_name:,
                                           currency: merchant_account.currency,
                                           merchant_id: merchant_account.charge_processor_merchant_id,
                                           descriptor: sanitize_for_paypal(product.statement_description, MAXIMUM_DESCRIPTOR_LENGTH),
                                           price_cents_usd:,
                                           shipping_cents_usd: 0,
                                           tax_cents_usd:,
                                           fee_cents_usd:,
                                           total_cents_usd: price_cents_usd + tax_cents_usd,
                                           quantity:))
  end

  def self.paypal_order_info_from_charge(charge)
    merchant_account = charge.merchant_account
    currency = merchant_account.currency
    items = []
    price_cents_usd = shipping_cents_usd = tax_cents_usd = fee_cents_usd = 0

    charge.purchases.each do |purchase|
      quantity = order_item_quantity(purchase)

      items << { name: order_item_name(purchase),
                 quantity:,
                 sku: purchase.link.unique_permalink,
                 unit_amount: { currency_code: currency.upcase, value: format_money(price_cents(purchase) / quantity, currency) },
                 currency:
      }

      price_cents_usd += price_cents(purchase)
      shipping_cents_usd += purchase.shipping_cents
      tax_cents_usd += tax_cents(purchase)
      fee_cents_usd += purchase.total_transaction_amount_for_gumroad_cents
    end

    purchase_unit_info = {}
    purchase_unit_info[:invoice_id] = charge.reference_id_for_charge_processors
    purchase_unit_info[:currency] = currency
    purchase_unit_info[:merchant_id] = merchant_account.charge_processor_merchant_id
    purchase_unit_info[:descriptor] = sanitize_for_paypal(charge.statement_description, MAXIMUM_DESCRIPTOR_LENGTH)

    purchase_unit_info[:items] = items
    purchase_unit_info[:shipping] = format_money(shipping_cents_usd, currency)
    purchase_unit_info[:tax] = format_money(tax_cents_usd, currency)
    purchase_unit_info[:fee] = format_money(fee_cents_usd, currency)

    purchase_unit_info[:price] = items.sum { |item| item[:unit_amount][:value] * item[:quantity] }
    if charge.purchases.all?(&:was_priced_tax_inclusive?)
      purchase_unit_info[:tax] = included_tax_line(price_cents_usd:, tax_cents_usd:, items_total: purchase_unit_info[:price], currency:)
    end
    purchase_unit_info[:total] = purchase_unit_info[:price] + purchase_unit_info[:shipping] + purchase_unit_info[:tax]

    purchase_unit_info
  end

  # Each item and the tax are rounded on their own in the currency of the PayPal account. The tax line
  # takes up what that rounding moved, so the buyer still pays the price they saw.
  def self.included_tax_line(price_cents_usd:, tax_cents_usd:, items_total:, currency:)
    return format_money(0, currency) if tax_cents_usd.zero?

    format_money(price_cents_usd + tax_cents_usd, currency) - items_total
  end

  def self.tax_cents(purchase)
    if purchase.gumroad_responsible_for_tax?
      purchase.gumroad_tax_cents
    elsif purchase.was_tax_excluded_from_price
      purchase.tax_cents
    else
      0 # Taxes are included in price in this case.
    end
  end

  def self.price_cents(purchase)
    price_cents = purchase.price_cents - purchase.shipping_cents
    price_cents -= purchase.tax_cents if purchase.was_tax_excluded_from_price
    price_cents
  end

  def self.format_money(money, currency)
    return 0 if money.blank?
    formatted_amount_for_paypal(usd_cents_to_currency(currency, money), currency)
  end

  # Rounded-down USD-cents → merchant-currency-cents conversion. Used in PayPal refund paths
  # so cumulative refunds against a single multi-currency capture never exceed the captured
  # amount due to standard rounding pushing one of the converted values over the truth.
  def self.format_money_floored(money, currency)
    return 0 if money.blank?
    return money if currency.to_s == "usd"
    rate = BigDecimal(get_rate(currency).to_s)
    converted = BigDecimal(money.to_s) * rate
    converted /= 100 if is_currency_type_single_unit?(currency)
    converted.floor.to_i
  end

  def self.formatted_amount_for_paypal(cents, currency)
    amount = Money.new(cents, currency).amount

    # PayPal does not accept decimals in TWD, HUF, and JPY currencies
    # Ref: https://developer.paypal.com/docs/api/reference/currency-codes/
    amount = amount.round(0).to_i if %w(TWD HUF JPY).include?(currency.upcase)

    amount
  end

  def self.create_purchase_unit_info(permalink:, item_name:, currency:, merchant_id:, descriptor:, invoice_id: nil, price_cents_usd:,
                                shipping_cents_usd:, fee_cents_usd:, tax_cents_usd:, total_cents_usd:, quantity:, tax_inclusive: false)
    purchase_unit_info = {}
    purchase_unit_info[:invoice_id] = invoice_id if invoice_id
    purchase_unit_info[:product_permalink] = permalink
    purchase_unit_info[:item_name] = item_name
    purchase_unit_info[:currency] = currency
    purchase_unit_info[:merchant_id] = merchant_id
    purchase_unit_info[:descriptor] = descriptor

    purchase_unit_info[:price] = format_money(price_cents_usd, currency)
    purchase_unit_info[:shipping] = format_money(shipping_cents_usd, currency)
    purchase_unit_info[:tax] = format_money(tax_cents_usd, currency)
    purchase_unit_info[:fee] = format_money(fee_cents_usd, currency)

    purchase_unit_info[:quantity] = quantity
    purchase_unit_info[:unit_price] = format_money(price_cents_usd / quantity, currency)

    # In case the product currency and merchant account currency are different,
    # there's a chance that after conversion `unit_price * quantity` does not equal to `price`.
    # So we adjust the `price` and `total` such that:
    # price = unit_price * quantity
    # total = price + shipping + tax
    purchase_unit_info[:price] = purchase_unit_info[:unit_price] * purchase_unit_info[:quantity]
    if tax_inclusive
      purchase_unit_info[:tax] = included_tax_line(price_cents_usd:, tax_cents_usd:, items_total: purchase_unit_info[:price], currency:)
    end
    purchase_unit_info[:total] = purchase_unit_info[:price] + purchase_unit_info[:shipping] + purchase_unit_info[:tax]

    purchase_unit_info
  end

  def self.create_order(purchase_unit_info)
    if purchase_unit_info.blank?
      ErrorNotifier.notify("Products are not present in create order request")
      raise ChargeProcessorError, "Products are not present in create order request"
    end
    paypal_rest_api = PaypalRestApi.new
    api_response = paypal_rest_api.create_order(purchase_unit_info:)

    log_paypal_api_response("Create Order", nil, api_response)
    if paypal_rest_api.successful_response?(api_response) && api_response.result.id.present?
      api_response.result.id
    else
      error_message = PaypalChargeProcessor.build_error_message("Failed PayPal create order: ", paypal_rejection_description(api_response))
      raise build_paypal_rejection(determine_create_order_error(api_response), error_message, api_response)
    end
  end

  # A 404 alone is not enough: only PayPal's own RESOURCE_NOT_FOUND says the order is gone.
  def self.order_not_found_response?(api_response)
    api_response.status_code == 404 && api_response.result.try(:name) == "RESOURCE_NOT_FOUND"
  end

  def self.capture(order_id:, billing_agreement_id: nil)
    paypal_rest_api = PaypalRestApi.new
    api_response = paypal_rest_api.capture(order_id:, billing_agreement_id:)

    log_paypal_api_response("Capture Order", order_id, api_response)
    if paypal_rest_api.successful_response?(api_response) && api_response.result.id.present?
      api_response.result
    else
      error_message = PaypalChargeProcessor.build_error_message("Failed PayPal capture order: ", paypal_rejection_description(api_response))
      raise build_paypal_rejection(determine_capture_order_error(api_response), error_message, api_response)
    end
  end

  def get_chargeable_for_params(params, _gumroad_guid)
    if params[:billing_agreement_id].present?
      PaypalChargeable.new(params[:billing_agreement_id], params[:visual], params[:card_country])
    elsif params[:paypal_order_id].present?
      PaypalApprovedOrderChargeable.new(params[:paypal_order_id], params[:visual], params[:card_country])
    end
  end

  def get_chargeable_for_data(reusable_token, _payment_method_id, _fingerprint,
                              _stripe_setup_intent_id, _stripe_payment_intent_id,
                              _last4, _number_length, visual, _expiry_month, _expiry_year, _card_type,
                              country, _zip_code = nil, merchant_account: nil)
    PaypalChargeable.new(reusable_token, visual, country)
  end

  def search_charge(purchase:)
    if purchase.paypal_order_id.present?
      expected = self.class.paypal_order_info_from_charge(purchase.charge) if purchase.charge&.buyer_approved_paypal_order?
      get_charge_for_order_api(nil, purchase.paypal_order_id, expected:)
    end
  end

  def get_charge(charge_id, **_args)
    charge = Charge.find_by(processor_transaction_id: charge_id)
    purchase = Purchase.paypal_orders.where(stripe_transaction_id: charge_id).first unless charge.present?

    if charge
      get_charge_for_order_api(charge_id, charge.paypal_order_id)
    elsif purchase
      get_charge_for_order_api(charge_id, purchase.paypal_order_id)
    else
      get_charge_for_express_checkout_api(charge_id)
    end
  end

  def create_payment_intent_or_charge!(_merchant_account, chargeable, _amount_cents, _amount_for_gumroad_cents, reference,
                                       _description, **_args)
    charge_or_purchase = reference.starts_with?(Charge::COMBINED_CHARGE_PREFIX) ?
                           Charge.find_by_external_id(reference.sub(Charge::COMBINED_CHARGE_PREFIX, "")) :
                           Purchase.find_by_external_id(reference)

    expected_purchase_unit_info = charge_or_purchase.is_a?(Charge) ?
                                    self.class.paypal_order_info_from_charge(charge_or_purchase) :
                                    self.class.paypal_order_info(charge_or_purchase)

    approved = chargeable.is_a?(PaypalApprovedOrderChargeable)
    order_id = approved ? chargeable.fingerprint : self.class.create_order(expected_purchase_unit_info)

    if approved && charge_or_purchase.is_a?(Purchase) && charge_or_purchase.paypal_order_id != order_id
      raise ChargeProcessorInvalidRequestError, "PayPal order does not belong to this purchase"
    end
    if approved && charge_or_purchase.is_a?(Charge)
      order = self.class.fetch_order(order_id:)
      units = Array(order["purchase_units"])
      unit = units.first
      unless units.one? && order["status"] == "APPROVED" && unit["invoice_id"].blank?
        raise ChargeProcessorInvalidRequestError, "PayPal order is not available for this checkout"
      end
      verify_order_unit!(unit, expected_purchase_unit_info)
      unless platform_fee_matches?(unit.dig("payment_instruction", "platform_fees"), expected_purchase_unit_info)
        platform_fee = expected_purchase_unit_info.slice(:currency, :fee)
      end
      unless money_matches?(unit["amount"], expected_purchase_unit_info[:total], expected_purchase_unit_info[:currency])
        raise ChargeProcessorInvalidRequestError, "PayPal order total does not match checkout"
      end
    end

    charge_or_purchase.transaction do
      charge_or_purchase.buyer_approved_paypal_order = true if approved && charge_or_purchase.is_a?(Charge)
      charge_or_purchase.update!(paypal_order_id: order_id)
      if charge_or_purchase.is_a?(Charge)
        charge_or_purchase.purchases.each { |purchase| purchase.update!(paypal_order_id: order_id) }
      end
    end

    if approved
      update_invoice_id(order_id:, invoice_id: reference, platform_fee:)
      begin
        capture_order(order_id:, expected_purchase_unit_info:)
      rescue ChargeProcessorUnavailableError, *INTERNET_EXCEPTIONS
        raise unless charge_or_purchase.is_a?(Charge)
        # PayPal can complete capture after the request times out. Recovery reads the saved order.
        PaypalChargeIntent.new(pending_review: true)
      end
    else
      capture_order(order_id:, billing_agreement_id: chargeable.fingerprint)
    end
  end

  def update_invoice_id(order_id:, invoice_id:, platform_fee: nil)
    paypal_rest_api = PaypalRestApi.new
    api_response = paypal_rest_api.update_invoice_id(order_id:, invoice_id:, platform_fee:)

    unless paypal_rest_api.successful_response?(api_response)
      error_message = PaypalChargeProcessor.build_error_message("Failed PayPal update order: ",
                                                                api_response.result.details&.first&.description)
      raise determine_update_order_error(api_response), error_message
    end
  end

  def capture_order(order_id:, billing_agreement_id: nil, expected_purchase_unit_info: nil)
    paypal_transaction = self.class.capture(order_id:, billing_agreement_id:)
    capture = paypal_transaction.purchase_units[0].payments.captures[0]

    if capture.status.downcase == PaypalApiPaymentStatus::COMPLETED.downcase ||
        (capture.status.downcase == PaypalApiPaymentStatus::PENDING.downcase &&
            capture.status_details.reason.upcase == "PENDING_REVIEW")
      if expected_purchase_unit_info
        order = self.class.open_struct_to_hash(paypal_transaction).deep_stringify_keys
        verify_approved_capture!(order, expected_purchase_unit_info)
      end
      charge = PaypalCharge.new(paypal_transaction_id: capture.id,
                                order_api_used: true,
                                payment_details: paypal_transaction)
      pending_review = expected_purchase_unit_info.present? && capture.status.downcase == PaypalApiPaymentStatus::PENDING.downcase
      PaypalChargeIntent.new(charge:, pending_review:)
    else
      if capture.status.downcase == PaypalApiPaymentStatus::PENDING.downcase &&
          capture.status_details.reason.upcase == "ECHECK"
        merchant_id = paypal_transaction.purchase_units[0].payee.merchant_id
        refund!(capture.id,
                merchant_account: MerchantAccount.find_by(charge_processor_merchant_id: merchant_id),
                paypal_order_purchase_unit_refund: true)
      end
      raise ChargeProcessorCardError.new("paypal_capture_failure",
                                         "PayPal transaction failed with status #{capture.status}",
                                         charge_id: capture.id)
    end
  end

  def verify_approved_capture!(order, expected)
    unit = order.fetch("purchase_units").sole
    capture = unit.fetch("payments").fetch("captures").sole
    unless money_matches?(capture["amount"], expected[:total], expected[:currency])
      raise ChargeProcessorInvalidRequestError, "PayPal captured amount does not match Gumroad order amount"
    end
    if expected[:invoice_id].present? && unit["invoice_id"] != expected[:invoice_id]
      raise ChargeProcessorInvalidRequestError, "PayPal capture belongs to another invoice"
    end
    verify_order_unit!(unit, expected)
    breakdown = capture["seller_receivable_breakdown"]
    if capture["status"].casecmp?("COMPLETED") &&
        !platform_fee_matches?(breakdown&.dig("platform_fees"), expected) && !platform_fee_capped?(breakdown, expected)
      raise ChargeProcessorInvalidRequestError, "PayPal order platform fee does not match the purchase being charged"
    end
  rescue ChargeProcessorError
    if expected[:invoice_id].blank? || unit["invoice_id"] == expected[:invoice_id]
      refund_mismatched_capture!(unit, capture)
    end
    raise
  end

  def verify_order_unit!(unit, expected)
    if expected[:merchant_id].present? && unit.dig("payee", "merchant_id") != expected[:merchant_id]
      raise ChargeProcessorInvalidRequestError, "PayPal order payee does not match the seller being charged"
    end

    items = expected[:items] || [{ sku: expected[:product_permalink], quantity: expected[:quantity] }]
    if items.any? { |item| item[:sku].present? }
      expected_items = items.map { |item| [item[:sku], item[:quantity].to_s] }
      actual_items = Array(unit["items"]).map { |item| [item["sku"], item["quantity"]] }
      unless actual_items.tally == expected_items.tally
        raise ChargeProcessorInvalidRequestError, "PayPal order items do not match the product being purchased"
      end
    end
  end

  def platform_fee_matches?(fees, expected)
    return true if expected[:fee].nil?
    return true if fees.blank? && BigDecimal(expected[:fee].to_s).zero?

    fee = Array(fees).first
    Array(fees).one? && paid_to_partner?(fee) && money_matches?(fee["amount"], expected[:fee], expected[:currency])
  end

  # PayPal takes its own fee first. On a low-priced sale, what remains can be less than the platform
  # fee we asked for: PayPal then pays us all of the remainder and the seller nets zero. That sale is
  # paid in full, so it must not be refunded. Any other shortfall is still a mismatch.
  def platform_fee_capped?(breakdown, expected)
    return false if breakdown.blank? || expected[:fee].nil?

    fees = Array(breakdown["platform_fees"])
    return false unless fees.one? && paid_to_partner?(fees.first)

    received = money_value(fees.first["amount"], expected[:currency])
    paypal_fee = money_value(breakdown["paypal_fee"], expected[:currency])
    return false if received.nil? || paypal_fee.nil?

    received.positive? && received < BigDecimal(expected[:fee].to_s) &&
      received == BigDecimal(expected[:total].to_s) - paypal_fee &&
      money_matches?(breakdown["net_amount"], 0, expected[:currency])
  end

  def paid_to_partner?(fee)
    payee = fee["payee"]
    payee.present? && ((PAYPAL_PARTNER_ID.present? && payee["merchant_id"] == PAYPAL_PARTNER_ID) ||
      (PAYPAL_PARTNER_EMAIL.present? && PAYPAL_PARTNER_EMAIL.casecmp?(payee["email_address"].to_s)))
  end

  def money_value(amount, currency)
    return unless amount.present? && amount["currency_code"].to_s.casecmp?(currency.to_s)

    BigDecimal(amount["value"].to_s, exception: false)
  end

  def money_matches?(amount, expected_value, currency)
    amount.present? && amount["currency_code"].to_s.casecmp?(currency.to_s) &&
      BigDecimal(amount["value"].to_s, exception: false) == BigDecimal(expected_value.to_s, exception: false)
  end

  def refund_mismatched_capture!(unit, capture)
    merchant_account = MerchantAccount.find_by(charge_processor_merchant_id: unit.dig("payee", "merchant_id"))
    refund!(capture.fetch("id"), merchant_account:, paypal_order_purchase_unit_refund: true)
  rescue StandardError => e
    ErrorNotifier.notify(e, capture_id: capture["id"], reason: "mismatched_capture_refund_failed")
  end

  class RefundOrderMismatch < ChargeProcessorInvalidRequestError; end

  # Only confirmed refusals can skip the retry and alert. Express Checkout also
  # reports internal errors in the same range as 10009 and 10011.
  REFUND_REFUSALS = %w[10009 10011 REFUND_NOT_ALLOWED PAYEE_ACCOUNT_RESTRICTED PAYEE_ACCOUNT_CLOSED
                       PAYEE_ACCOUNT_LOCKED_OR_CLOSED TRANSACTION_DISPUTED REFUND_TIME_LIMIT_EXCEEDED].freeze

  def refund!(charge_id, amount_cents: nil, merchant_account: nil, paypal_order_purchase_unit_refund: nil, purchase: nil, paypal_request_id: nil, **_args)
    if paypal_order_purchase_unit_refund
      refund_response = refund_order_purchase_unit!(charge_id, merchant_account, amount_cents, purchase:, paypal_request_id:)
      PaypalOrderRefund.new(refund_response, charge_id)
    else
      if amount_cents.nil?
        refund_request = paypal_api.build_refund_transaction(TransactionID: charge_id, RefundType: PaypalApiRefundType::FULL)
      else
        amount = amount_cents / 100.0
        refund_request = paypal_api.build_refund_transaction(TransactionID: charge_id, RefundType: PaypalApiRefundType::PARTIAL, Amount: amount)
      end

      refund_response = paypal_api.refund_transaction(refund_request)

      if refund_response.errors.present?
        error = refund_response.errors.first
        error_code = error.ErrorCode.to_i
        case error_code
        when PaypalApiErrorCodeRange::REFUND_VALIDATION
          raise ChargeProcessorAlreadyRefundedError, error.LongMessage if error.LongMessage[/been fully refunded/].present?

          raise ChargeProcessorInvalidRequestError.new(PaypalChargeProcessor.build_error_message(error_code, error.LongMessage),
                                                       processor_error_code: error_code.to_s)
        when PaypalApiErrorCodeRange::REFUND_FAILURE
          raise ChargeProcessorCardError.new(error_code, error.LongMessage, charge_id:)
        else
          raise ChargeProcessorInvalidRequestError, PaypalChargeProcessor.build_error_message(error_code, error.LongMessage)
        end
      end

      PaypalChargeRefund.new(refund_response, charge_id)
    end
  rescue *INTERNET_EXCEPTIONS => e
    raise ChargeProcessorUnavailableError, e
  end

  def fight_chargeback(_charge_id, dispute_evidence, merchant_account: nil)
    PaypalDisputeCase.new(dispute_evidence.dispute).submit!(dispute_evidence)
    []
  end

  def holder_of_funds(_merchant_account)
    HolderOfFunds::GUMROAD
  end

  def transaction_url(charge_id)
    sub_domain = Rails.env.production? ? "history" : "sandbox"
    "https://#{sub_domain}.paypal.com/us/cgi-bin/webscr?cmd=_history-details-from-hub&id=#{charge_id}"
  end

  private_class_method
  def self.determine_paypal_event_type(paypal_event)
    case paypal_event["payment_status"]
    when "Reversed"
      ChargeEvent::TYPE_DISPUTE_FORMALIZED
    when "Canceled_Reversal"
      ChargeEvent::TYPE_DISPUTE_WON
    when "Completed"
      ChargeEvent::TYPE_INFORMATIONAL
    end
  end

  private_class_method
  def self.build_error_message(error_code, error_message)
    "#{error_code}|#{error_message}"
  end

  # PayPal's rejection arrives as a parsed response body, not an exception object, so the
  # `issue` string is the only thing that says WHY it refused — and every unnamed issue maps
  # to one ChargeProcessorInvalidRequestError. Carrying it into processor_error_code is what
  # puts it on the failed purchase's stripe_error_code instead of discarding it here
  # (gumroad-private#1715: 912 failures in 14 days, all indistinguishable).
  def self.build_paypal_rejection(error_class, message, api_response)
    return error_class.new(message) unless error_class == ChargeProcessorInvalidRequestError
    error_class.new(message, processor_error_code: paypal_rejection_issue(api_response))
  end

  # Falls back to the response's top-level name (INSTRUMENT_DECLINED, UNPROCESSABLE_ENTITY)
  # when PayPal sends no details array — that is still more than the blank column we have now.
  def self.paypal_rejection_issue(api_response)
    detail = paypal_rejection_detail(api_response)
    issue = detail.issue if detail.respond_to?(:issue)
    return issue if issue.present?
    api_response.result.name.presence if api_response.result.respond_to?(:name)
  end

  def self.paypal_rejection_description(api_response)
    detail = paypal_rejection_detail(api_response)
    detail.description if detail.respond_to?(:description)
  end

  # Shapes vary by endpoint and error class, and this runs while a failure is already being
  # raised: a NoMethodError here would replace the real charge error with a crash.
  def self.paypal_rejection_detail(api_response)
    api_response.result.details&.first
  rescue StandardError
    nil
  end

  private_class_method
  def self.paypal_api
    PayPal::SDK::Merchant::API.new
  end

  def self.log_paypal_api_response(api_label, resource_id, api_response)
    Rails.logger.info("#{api_label} (#{resource_id}) headers => #{api_response.headers.inspect}")
    Rails.logger.info("#{api_label} (#{resource_id}) body => #{api_response.inspect}")
  end

  private
    def paypal_api
      PaypalChargeProcessor.paypal_api
    end

    def get_charge_for_express_checkout_api(charge_id)
      transaction_details = paypal_api.get_transaction_details(paypal_api.build_get_transaction_details(TransactionID: charge_id))

      if transaction_details.errors.present?
        error = transaction_details.errors.first
        raise ChargeProcessorInvalidRequestError, PaypalChargeProcessor.build_error_message(error.error_code, error.LongMessage)
      end

      PaypalCharge.new(paypal_transaction_id: charge_id,
                       order_api_used: false,
                       payment_details: {
                         paypal_payment_info: transaction_details.PaymentTransactionDetails.PaymentInfo,
                         paypal_payer_info: transaction_details.PaymentTransactionDetails.PayerInfo
                       })
    rescue *INTERNET_EXCEPTIONS => e
      raise ChargeProcessorUnavailableError, e
    end

    def get_charge_for_order_api(capture_id, order_id, expected: nil)
      order_details = PaypalChargeProcessor.fetch_order(order_id:)
      capture = order_details.dig("purchase_units", 0, "payments", "captures", 0)
      return unless capture || expected
      if expected && capture && capture["status"].casecmp?("COMPLETED")
        verify_approved_capture!(order_details, expected)
      end
      capture_id ||= capture&.fetch("id")
      PaypalCharge.new(paypal_transaction_id: capture_id,
                       order_api_used: true,
                       payment_details: order_details)
    end

    def refund_order_purchase_unit!(capture_id, merchant_account, amount_cents, purchase:, paypal_request_id:)
      paypal_rest_api = PaypalRestApi.new
      options = {}
      if paypal_request_id
        options[:request_id] = paypal_request_id
        amount_key = "paypal:refund:#{capture_id}:#{paypal_request_id}" if purchase&.is_part_of_combined_charge?
      end

      # A timeout can empty a shared capture. Replay the original amount for the
      # same job and keep it through PayPal's 45-day window from the last request.
      saved_amount = $redis.get(amount_key) if amount_key
      refund_amount_cents = saved_amount&.to_i || refund_amount_in_merchant_currency_cents(paypal_rest_api, capture_id, amount_cents, merchant_account, purchase, require_order: amount_key.present?)
      if amount_cents.present? && refund_amount_cents <= 0
        raise ChargeProcessorAlreadyRefundedError, "Capture #{capture_id} has no remaining balance to refund"
      end
      if amount_key
        $redis.set(amount_key, refund_amount_cents, nx: true, ex: 46.days.to_i)
        saved_amount = $redis.get(amount_key)
        raise ChargeProcessorUnavailableError, "PayPal refund amount expired before the request." unless saved_amount

        refund_amount_cents = Integer(saved_amount)
        $redis.expire(amount_key, 46.days.to_i)
      end

      api_response = paypal_rest_api.refund(
        capture_id:,
        merchant_account:,
        amount: self.class.formatted_amount_for_paypal(refund_amount_cents, merchant_account.currency),
        **options
      )

      self.class.log_paypal_api_response("Refund Order Purchase Unit", capture_id, api_response)
      if paypal_rest_api.successful_response?(api_response)
        api_response.result
      else
        error_message = PaypalChargeProcessor.build_error_message("Failed refund capture id - #{capture_id}", PaypalChargeProcessor.paypal_rejection_description(api_response))
        raise self.class.build_paypal_rejection(determine_refund_order_error(api_response), error_message, api_response)
      end
    end

    # Returns the refund amount in the merchant account's currency, in cents.
    # When a `purchase` is provided and the PayPal order can be located, the amount is derived
    # from PayPal's recorded per-item value (avoiding USD→merchant-currency drift) and capped
    # at the capture's remaining balance. Otherwise falls back to converting the USD amount,
    # rounded down to never overshoot the capture.
    def refund_amount_in_merchant_currency_cents(paypal_rest_api, capture_id, amount_cents, merchant_account, purchase, require_order:)
      if require_order || (purchase&.paypal_order_id.present? && purchase.respond_to?(:is_part_of_combined_charge?) && purchase.is_part_of_combined_charge?)
        response = paypal_rest_api.fetch_order(order_id: purchase.paypal_order_id) if purchase.paypal_order_id.present?
        if require_order && response && self.class.order_not_found_response?(response)
          raise RefundOrderMismatch, "PayPal could not find the order."
        end
        if require_order && !(response && paypal_rest_api.successful_response?(response))
          raise ChargeProcessorUnavailableError, "PayPal could not load the order for this refund."
        end

        purchase_unit = response&.result&.purchase_units&.find { |pu| pu.payments&.captures&.any? { |c| c.id == capture_id } }
        if require_order && !purchase_unit
          raise RefundOrderMismatch, "The PayPal order does not include this capture." if response.result&.purchase_units.present?

          raise ChargeProcessorUnavailableError, "PayPal did not return the capture for this refund."
        end
        if purchase_unit
          desired = item_refund_cents_from_paypal(purchase_unit, purchase, amount_cents)
          return [desired, remaining_capture_cents(purchase_unit, capture_id)].min if desired
          # A one-item cart also sets is_part_of_combined_charge. Zero omits the
          # amount for a full refund even if the product permalink has changed.
          if require_order
            return 0 if amount_cents.nil? && purchase_unit.items&.one? && purchase.charge&.purchases&.one?

            raise RefundOrderMismatch, "The PayPal order does not identify a single item to refund."
          end
        end
      end

      self.class.format_money_floored(amount_cents, merchant_account.currency)
    rescue RefundOrderMismatch
      raise unless amount_cents.to_i.positive? && merchant_account.currency.to_s.casecmp?("usd")
      raise unless capture_id.present? && purchase.charge&.processor_transaction_id == capture_id

      # The order builder divides integer cents by quantity. If it dropped a
      # remainder, refunding the stored price could take money from another item.
      quantity = self.class.order_item_quantity(purchase)
      price = self.class.price_cents(purchase)
      raise unless quantity.to_i.positive? && (price % quantity).zero?

      if purchase_unit
        raise unless purchase_unit.amount&.currency_code.to_s.casecmp?("usd")
        sku = purchase.link&.unique_permalink
        raise if sku.blank?
        matched = purchase_unit.items&.one? do |item|
          item.sku == sku && item.quantity.to_i == quantity && item.unit_amount.currency_code.to_s.casecmp?("usd") &&
            BigDecimal(item.unit_amount.value) * 100 * quantity == price
        end
        raise unless matched
        raise if purchase_unit.payments.refunds&.any? { |refund| refund_counts_against_capture?(refund, capture_id) }

        capture = purchase_unit.payments.captures.find { |c| c.id == capture_id }
      else
        raise unless self.class.order_not_found_response?(response)

        capture = fetch_refund_capture!(paypal_rest_api, capture_id, merchant_account)
        raise unless capture.supplementary_data&.related_ids&.order_id == purchase.paypal_order_id
      end

      # PayPal cannot tell us which purchase a direct refund covered.
      raise ChargeProcessorUnavailableError, "PayPal has not confirmed the capture." if capture.status.blank? || capture.status == "PENDING"
      raise unless capture.status == "COMPLETED" && capture.amount&.currency_code.to_s.casecmp?("usd")
      raise unless BigDecimal(capture.amount.value) * 100 >= amount_cents

      amount_cents
    end

    def fetch_refund_capture!(paypal_rest_api, capture_id, merchant_account)
      response = paypal_rest_api.fetch_capture(capture_id:, merchant_account:)
      raise RefundOrderMismatch, "PayPal could not find the capture." if response && self.class.order_not_found_response?(response)
      unless response && paypal_rest_api.successful_response?(response) && response.result&.id == capture_id
        raise ChargeProcessorUnavailableError, "PayPal could not load the capture for this refund."
      end

      response.result
    end

    def item_refund_cents_from_paypal(purchase_unit, purchase, amount_cents)
      permalink = purchase.link&.unique_permalink
      return nil if permalink.blank?
      matching_items = (purchase_unit.items || []).select { |i| i.sku == permalink }
      # A PayPal order can list the same sku more than once — most commonly when a free ($0)
      # sibling purchase of the same product sits on the same order as the paid one. A
      # zero-value line can never be the paid item being refunded, so drop those before
      # picking. (Real incident: `items.find` returned the €0.00 line first, computed a
      # refund of 0, and the fully-unrefunded purchase was wrongly reported as "no remaining
      # balance to refund".)
      if matching_items.size > 1
        matching_items = matching_items.reject { |i| BigDecimal(i.unit_amount.value).zero? }
      end
      # If the sku still matches multiple paid lines we cannot tell which one this purchase
      # is; return nil so the caller falls back to the USD→merchant-currency conversion
      # instead of guessing an item and refunding the wrong amount.
      return nil unless matching_items.size == 1
      item = matching_items.first

      scale = paypal_cents_scale(purchase_unit.amount&.currency_code)
      total_unit_value = purchase_unit.items.sum { |i| BigDecimal(i.unit_amount.value) * scale * i.quantity.to_i }
      this_item_unit_value = BigDecimal(item.unit_amount.value) * scale * item.quantity.to_i

      breakdown_extras = breakdown_extras_cents(purchase_unit.amount&.breakdown, scale)
      this_item_extras_share = total_unit_value.positive? ? (this_item_unit_value * breakdown_extras / total_unit_value) : BigDecimal(0)
      this_item_full_value_cents = this_item_unit_value + this_item_extras_share

      ratio = if amount_cents.present? && purchase.total_transaction_cents.to_i.positive?
        [BigDecimal(amount_cents) / purchase.total_transaction_cents, BigDecimal(1)].min
      else
        BigDecimal(1)
      end

      (this_item_full_value_cents * ratio).floor.to_i
    end

    # A purchase unit's captured amount equals the sum of its item unit_amounts plus
    # `tax_total + shipping + handling - discount` from the breakdown. Returning the net
    # extras lets each item's refund value carry its proportional share of those line items;
    # without this, refunds on units with shipping/handling/discount would undercount and
    # PayPal could reject subsequent refunds (or buyers would be short-refunded).
    def breakdown_extras_cents(breakdown, scale)
      return BigDecimal(0) if breakdown.blank?
      additions = %i[tax_total shipping handling].sum(BigDecimal(0)) do |key|
        value = breakdown.respond_to?(key) ? breakdown.public_send(key)&.value : nil
        value.present? ? BigDecimal(value) * scale : BigDecimal(0)
      end
      discount_value = breakdown.respond_to?(:discount) ? breakdown.discount&.value : nil
      discount = discount_value.present? ? BigDecimal(discount_value) * scale : BigDecimal(0)
      additions - discount
    end

    def remaining_capture_cents(purchase_unit, capture_id)
      capture = purchase_unit.payments.captures.find { |c| c.id == capture_id }
      return 0 unless capture

      scale = paypal_cents_scale(capture.amount&.currency_code)
      captured = (BigDecimal(capture.amount.value) * scale).to_i
      refunded = (purchase_unit.payments.refunds || []).sum do |r|
        next 0 unless refund_counts_against_capture?(r, capture_id)
        (BigDecimal(r.amount.value) * scale).to_i
      end
      captured - refunded
    end

    def refund_counts_against_capture?(refund, capture_id)
      # Older payloads omit the status. Only ignore refunds that never moved money.
      status = refund.respond_to?(:status) ? refund.status.to_s.upcase : ""
      !%w[FAILED CANCELLED].include?(status) && refund_belongs_to_capture?(refund, capture_id)
    end

    # PayPal Orders v2 lists refunds at the purchase-unit level rather than nested under
    # the specific capture they came from. Each refund's `links` array carries an "up" link
    # back to the originating capture id; use it to attribute refunds correctly when a
    # purchase unit has multiple captures. Default to inclusive when links are absent so we
    # don't drop refunds we can't positively attribute (preserves the single-capture-per-unit
    # default that older payloads and test fixtures rely on).
    def refund_belongs_to_capture?(refund, capture_id)
      links = refund.respond_to?(:links) ? refund.links : nil
      return true if links.blank?
      links.any? { |l| l.respond_to?(:href) && l.href.to_s.include?("/captures/#{capture_id}") }
    end

    # PayPal records amounts as decimal strings in the major unit (e.g. "10.59" for GBP £10.59 or
    # "2141" for JPY ¥2141). To produce a cents-style integer that matches `formatted_amount_for_paypal`
    # expectations, multiply by 100 for normal currencies and by 1 for zero-decimal currencies
    # (JPY/TWD/HUF) — matching the asymmetry that `usd_cents_to_currency` already handles.
    def paypal_cents_scale(currency_code)
      self.class.is_currency_type_single_unit?(currency_code.to_s.downcase) ? 1 : 100
    end

    def self.determine_create_order_error(api_response)
      if api_response.result.name == "INTERNAL_ERROR"
        ChargeProcessorUnavailableError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" &&
          api_response.result.details&.first&.issue == "PAYEE_ACCOUNT_RESTRICTED"
        ChargeProcessorPayeeAccountRestrictedError
      else
        ChargeProcessorInvalidRequestError
      end
    end

    def determine_update_order_error(api_response)
      if api_response.result.name == "INTERNAL_ERROR"
        ChargeProcessorUnavailableError
      else
        ChargeProcessorInvalidRequestError
      end
    end

    def self.determine_capture_order_error(api_response)
      issue = api_response.result.details&.first&.issue
      if api_response.result.name == "INTERNAL_ERROR"
        ChargeProcessorUnavailableError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" && issue == "AGREEMENT_ALREADY_CANCELLED"
        ChargeProcessorPayerCancelledBillingAgreementError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" && issue == "ORDER_ALREADY_CAPTURED"
        ChargeProcessorOrderAlreadyCapturedError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" && issue == "TRANSACTION_REFUSED"
        ChargeProcessorPaymentDeclinedByPayerAccountError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" && issue == "PAYEE_ACCOUNT_RESTRICTED"
        ChargeProcessorPayeeAccountRestrictedError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" && issue == "PAYER_CANNOT_PAY"
        ChargeProcessorPaymentDeclinedByPayerAccountError
      else
        ChargeProcessorInvalidRequestError
      end
    end

    def determine_refund_order_error(api_response)
      status = api_response.status_code
      # A token error or a refund still in progress says nothing about the seller's ability to refund.
      return ChargeProcessorUnavailableError if [401, 408, 409, 429].include?(status) || (500..599).cover?(status)

      issue = api_response.result.details&.first&.issue
      if api_response.result.name == "INTERNAL_ERROR"
        ChargeProcessorUnavailableError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" && issue == "CAPTURE_FULLY_REFUNDED"
        ChargeProcessorAlreadyRefundedError
      elsif api_response.result.name == "UNPROCESSABLE_ENTITY" && issue == "REFUND_FAILED_INSUFFICIENT_FUNDS"
        ChargeProcessorInsufficientFundsError
      else
        ChargeProcessorInvalidRequestError
      end
    end

    def self.sanitize_for_paypal(string, max_length)
      string.gsub(PAYPAL_VALID_CHARACTERS_REGEX, "").to_s.strip[0...max_length]
    end
end
