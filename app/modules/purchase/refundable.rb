# frozen_string_literal: true

class Purchase
  module Refundable
    ACTIVE_DISPUTE_REFUND_ERROR_MESSAGE = "This purchase has an active dispute. " \
                                          "The funds have already been returned to the buyer. " \
                                          "No additional refund is needed."
    # TODO(#5419): Remove this temporary error once buyer-presentment refunds are supported.
    BUYER_PRESENTMENT_REFUND_ERROR_MESSAGE = "Refunds are temporarily unavailable for buyer-local-currency purchases."
    INSUFFICIENT_FUNDS_GUMROAD_BALANCE_ERROR_MESSAGE = "The refund cannot be processed right now due to a temporary balance issue. Try again later or contact support."
    INSUFFICIENT_FUNDS_STRIPE_BALANCE_ERROR_MESSAGE = "The Stripe account holding the funds does not have sufficient funds to process this refund. Try again later or contact support."
    INSUFFICIENT_FUNDS_CREATOR_STRIPE_BALANCE_ERROR_MESSAGE = "Your connected Stripe account does not have sufficient funds to process this refund."
    INSUFFICIENT_FUNDS_PAYPAL_BALANCE_ERROR_MESSAGE = "Your PayPal account does not have sufficient funds to make this refund."
    INSUFFICIENT_FUNDS_DISCONNECTED_PAYPAL_BALANCE_ERROR_MESSAGE = "This sale was paid into a PayPal account that is no longer connected to Gumroad " \
                                                                   "(PayPal merchant ID %{merchant_id}). PayPal takes the refund from that account, " \
                                                                   "so it needs enough funds to cover the refund. Connecting a different PayPal account does not change this."
    ALREADY_REFUNDED_ERROR_MESSAGE = "The payment processor reports this purchase as already refunded. " \
                                     "If the refund is not reflected here, contact support."
    PROCESSOR_REJECTED_REFUND_ERROR_MESSAGE = "The payment processor rejected this refund. " \
                                              "Try again later or contact support if the problem persists."
    NOTHING_TO_REFUND_ERROR_MESSAGE = "This purchase has already been refunded or has nothing left to refund."
    NO_TAX_TO_REFUND_ERROR_MESSAGE = "The tax on this purchase has already been refunded or there is no tax left to refund."

    # * amount - the amount to refund (out of `Purchase#price_cents`, VAT-exclusive). VAT will be refunded proportinally to this amount.
    #   For a tax-inclusive price, out of what the buyer paid: the tax in this amount is part of it.
    # * reason - free-text explanation of why the sale is being refunded. It is stored on
    #   the refund record and shown to the creator in the notification email when a Gumroad
    #   team member issues the refund. Required for team-member refunds (except fraud
    #   refunds, which send their own dedicated email); optional otherwise.
    def refund!(refunding_user_id:, amount: nil, reason: nil)
      if amount.blank?
        refund_and_save!(refunding_user_id, reason:)
      else
        refund_amount_cents = refunding_amount_cents(amount)
        if refund_amount_cents > amount_refundable_cents
          errors.add :base, "Refund amount cannot be greater than the purchase price."
          false
        elsif refund_amount_cents == price_cents || refund_amount_cents == amount_refundable_cents
          # User attempted a partial refund with same amount as total purchase or
          # remaining refundable amount.
          # Short-circuit this, so we don't need to handle edge cases about taxes
          refund_and_save!(refunding_user_id, reason:)
        else
          gross_amount_cents = entered_refund_amount_cents(amount) if was_priced_tax_inclusive?
          refund_and_save!(refunding_user_id, amount_cents: refund_amount_cents, gross_amount_cents:, reason:)
        end
      end
    end

    attr_reader :refund_refusal_code

    # True when the last refund_and_save! failed because the account that holds the money is
    # disconnected or short of funds, or the processor rejected the refund. An outage is not a refusal.
    def refund_refused?
      @refund_refused == true
    end

    # Refunds purchase through charge processor if price > 0. Is idempotent. Returns false on failure.
    # refunding_user_id can't be enforced from console, in which case it will be nil
    #
    # * amount - the amount to refund (out of `Purchase#price_cents`, VAT-exclusive). VAT will be refunded proportinally to this amount.
    # * gross_amount_cents - the same amount with its VAT, when the caller knows it to the cent.
    def refund_and_save!(refunding_user_id, amount_cents: nil, gross_amount_cents: nil, is_for_fraud: false, reason: nil, block_job_id: nil, paypal_request_id: nil)
      @refund_refused = false
      @refund_refusal_code = nil

      if stripe_transaction_id.blank? || stripe_refunded || amount_refundable_cents <= 0
        # Returning nil (not false) is deliberate: callers like refund_for_fraud! use nil
        # to mean "nothing left to refund, skip cleanly". Still populate errors so UIs
        # that only read errors.full_messages never show a blank failure toast.
        errors.add :base, NOTHING_TO_REFUND_ERROR_MESSAGE
        return
      end

      if chargedback_not_reversed?
        errors.add :base, ACTIVE_DISPUTE_REFUND_ERROR_MESSAGE
        return false
      end

      if (merchant_account.is_a_stripe_connect_account? && !merchant_account.active?) ||
          (paypal_charge_processor? &&
              !seller_native_paypal_payment_enabled?)
        errors.add :base, "We cannot refund this sale because you have disconnected the associated payment account on " \
                        "#{charge_processor_id.titleize}. Please connect it and try again."
        @refund_refused = true
        return false
      end

      # A refund can be initiated by the creator themselves, by a Gumroad team member
      # (support/admin), or from the console with no user at all. Look the user up once
      # here; the answer gates the reason requirement and balance checks below, and the
      # creator-notification email after the refund succeeds.
      refunded_by_team_member = refunding_user_id.present? && User.find(refunding_user_id).is_team_member?

      # A team member refunding a sale THEY made as the seller is just a creator refunding
      # their own sale — no reason needed and no email, because they already know about it.
      # This matters for Gumroad staff who also sell on Gumroad.
      refunded_on_creators_behalf = refunded_by_team_member && refunding_user_id != seller_id

      # A refund made on the creator's behalf must always carry a reason — it is shown in
      # the email that tells the creator their sale was refunded, and "A sale has been
      # refunded" with no explanation is exactly the kind of message that sends the creator
      # to support asking what happened. Fraud refunds are exempt because that path sends
      # its own dedicated email (see refund_for_fraud!).
      if refunded_on_creators_behalf && !is_for_fraud && reason.blank?
        errors.add :base, "A reason is required when refunding on the creator's behalf."
        return false
      end

      # Fraud refunds skip the creator refund guards like a staff refund: the buyer's money goes back
      # regardless and the seller's balance may go negative.
      unless refunded_by_team_member || is_for_fraud
        if seller.refunds_disabled?
          errors.add :base, "Refunds are temporarily disabled in your account."
          return false
        end

        amount_cents_to_refund = amount_cents.presence || amount_refundable_cents
        if amount_cents_to_refund > seller.unpaid_balance_cents && charged_using_gumroad_merchant_account?
          errors.add :base, "Your balance is insufficient to process this refund."
          return false
        end
      end

      begin
        logger.info("Refunding purchase: #{id} and amount_cents: #{amount_cents} , amount_refundable_cents: #{amount_refundable_cents}")

        # In case of combined charge with multiple purchases, if amount_cents is absent i.e. it is a full refund,
        # set amount cents equal to refundable_amount_cents
        # which would be price_cents if no partial refund has been issued yet
        # This would make a partial refund equal to amount cents on the Stripe/PayPal charge,
        # as without amount_cents set, Stripe/PayPal would refund the entire charge which contains multiple purchases
        if is_part_of_combined_charge? && charge&.purchases&.many? && amount_cents.blank?
          amount_cents = amount_refundable_cents
          # All that is left. The tax share computed below is rounded down and can be a cent short of it.
          gross_amount_cents = gross_amount_refundable_cents if was_priced_tax_inclusive?
        end

        # If this is a partial refund and we have previously charged VAT, calculate a proportional amount of VAT to refund in addition to `amount_cents`
        gross_amount_cents ||= if amount_cents.present? && gumroad_responsible_for_tax?
          proportional_tax_cents = (amount_cents * gumroad_tax_cents / price_cents.to_f).floor
          # Some VAT could have been refunded separately from the purchase price and we may not have enough refundable VAT left
          tax_cents = [proportional_tax_cents, gumroad_tax_refundable_cents].min
          amount_cents + tax_cents
        else
          amount_cents
        end

        paypal_order_purchase_unit_refund = true if paypal_order_id

        # Buyer-presentment purchases were charged in the buyer's currency, and Stripe
        # denominates refunds in the original charge currency, so the refund sent to the
        # processor must be the buyer-presentment amount, never canonical USD cents. Fail
        # closed when a presentment refund amount cannot be computed for this purchase.
        presentment_refund = nil
        if buyer_presentment?
          canonical_gross_refund_cents = gross_amount_cents.presence || gross_amount_refundable_cents
          presentment_refund = Purchase::PresentmentRefund.new(purchase: self, canonical_gross_refund_cents:).result if stripe_charge_processor?
          return false if presentment_refund.blank? && buyer_presentment_refund_blocked?
        end
        processor_refund_amount_cents = presentment_refund ? presentment_refund.presentment_amount_cents : gross_amount_cents

        charge_refund = ChargeProcessor.refund!(charge_processor_id,
                                                stripe_transaction_id,
                                                amount_cents: processor_refund_amount_cents,
                                                merchant_account:,
                                                reverse_transfer: !chargedback? || !chargeback_reversed,
                                                paypal_order_purchase_unit_refund:,
                                                is_for_fraud:,
                                                purchase: self,
                                                **(paypal_request_id ? { paypal_request_id: } : {}),
                                                # Presentment refunds book a pinned canonical amount, so only USD ones may be resized.
                                                cap_to_unrefunded_amount: is_part_of_combined_charge? && presentment_refund.nil?)
        logger.info("Refunding purchase: #{id} completed with ID: #{charge_refund.id}, Flow of Funds: #{charge_refund.flow_of_funds.to_h}")
        purchase_event = Event.where(purchase_id: id, event_name: "purchase").last
        unless purchase_event.nil?
          Event.create(
            event_name: "refund",
            purchase_id: purchase_event.purchase_id,
            browser_fingerprint: purchase_event.browser_fingerprint,
            ip_address: purchase_event.ip_address
          )
        end

        if charge_refund.flow_of_funds.nil? && StripeChargeProcessor.charge_processor_id != charge_processor_id
          charge_refund.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -(gross_amount_cents.presence || gross_amount_refundable_cents))
        end
        # A PayPal capture in a non-USD merchant account is refunded in that currency; keep
        # what PayPal returned so receipts and invoices can state the purchase net of the
        # refund in the currency it was charged in. Documents only: the refund is still
        # booked from the USD flow of funds above.
        document_refund = presentment_refund || (paypal_charge_currency_refund_snapshot(charge_refund) if paypal_order_purchase_unit_refund)
        refunded = refund_purchase!(charge_refund.flow_of_funds, refunding_user_id, charge_refund.refund, is_for_fraud,
                                    canonical_gross_refund_cents: (presentment_refund ? (gross_amount_cents.presence || gross_amount_refundable_cents) : nil),
                                    presentment_refund: document_refund,
                                    note: reason, block_job_id:)
        unless refunded
          ErrorNotifier.notify("Processor refund succeeded but no local refund was recorded",
                               context: { purchase_id: id, processor_refund_id: charge_refund.id })
        end
        # When a Gumroad team member (support/admin) refunds a sale on the creator's
        # behalf, tell the creator by email — otherwise they only discover the refund by
        # stumbling on the refunded row in their dashboard. Creator-initiated refunds stay
        # silent (they did it themselves), fraud refunds already send their own email
        # (see refund_for_fraud!), and suspended sellers are skipped to match that path.
        # Processor-initiated refunds (issued from the Stripe dashboard) don't go through
        # this method — Charge::Refundable handles the creator email for those.
        # The refund record just created (refunds.last) carries the optional reason so the
        # email can tell the creator why the sale was refunded.
        if refunded && !is_for_fraud && refunded_on_creators_behalf && !seller.suspended?
          ContactingCreatorMailer.purchase_refunded(id, refunds.last&.id).deliver_later(queue: "default")
        end
        refunded
      rescue ChargeProcessorAlreadyRefundedError => e
        logger.error "Charge was already refunded in purchase: #{external_id}. Response: #{e.message}"
        errors.add :base, ALREADY_REFUNDED_ERROR_MESSAGE
        false
      rescue ChargeProcessorInsufficientFundsError => e
        logger.error "Insufficient funds to refund purchase: #{external_id}. Response: #{e.message}"
        errors.add :base, insufficient_funds_refund_error_message
        @refund_refused = true
        false
      rescue ChargeProcessorInvalidRequestError => e
        logger.error "Charge refund encountered an invalid request error in purchase: #{external_id}. Response: #{e.message}. #{e.backtrace_locations}"
        if e.is_a?(PaypalChargeProcessor::RefundOrderMismatch)
          @refund_refused = true
          errors.add :base, "PayPal could not match the order to this charge. Check the payment in PayPal before issuing a manual refund."
        else
          if is_for_fraud && paypal_charge_processor? && PaypalChargeProcessor::REFUND_REFUSALS.include?(e.processor_error_code)
            @refund_refused = true
            @refund_refusal_code = e.processor_error_code
          end
          errors.add :base, PROCESSOR_REJECTED_REFUND_ERROR_MESSAGE
        end
        false
      rescue ChargeProcessorUnavailableError => e
        logger.error "Charge processor unavailable in purchase: #{external_id}. Response: #{e.message}"
        errors.add :base, "There is a temporary problem. Try to refund later."
        false
      rescue StandardError => e
        # The caller's rollback will discard this purchase's Refund row while the processor refund
        # stands, so this report is the only record tying the money back to the purchase.
        if charge_refund
          ErrorNotifier.notify(e, context: { purchase_id: id, charge_id: stripe_transaction_id, processor_refund_id: charge_refund.id,
                                             **reported_processor_refund_amount(charge_refund) })
        end
        raise
      end
    end

    def build_refund(gross_refund_amount: nil, refunding_user_id:)
      if stripe_partially_refunded_was && stripe_refunded
        build_partial_full_refund(refunding_user_id:)
      elsif gross_refund_amount == total_transaction_cents
        build_full_refund(refunding_user_id:)
      else
        build_partial_refund(gross_refund_amount: (gross_refund_amount || gross_amount_refundable_cents),
                             refunding_user_id:)
      end
    end

    # Short-circuit when we want to refund full amount
    def build_full_refund(refunding_user_id:)
      Refund.new(total_transaction_cents:,
                 amount_cents: price_cents,
                 creator_tax_cents: tax_cents,
                 fee_cents:,
                 gumroad_tax_cents: gumroad_tax_refundable_cents,
                 refunding_user_id:)
    end

    # Short-circuit when we want to refund fully remaining amount
    def build_partial_full_refund(refunding_user_id:)
      new_refund_params = refundable_amounts
      return nil unless new_refund_params
      new_refund_params[:refunding_user_id] = refunding_user_id
      new_refund = Refund.new(new_refund_params)
      if new_refund.total_transaction_cents.negative? || new_refund.amount_cents.negative?
        nil
      else
        new_refund
      end
    end

    def build_partial_refund(gross_refund_amount: nil, refunding_user_id:)
      return nil unless partial_refund_amount_acceptable?(gross_refund_amount)

      creator_tax_cents_refunded = 0
      gumroad_tax_cents_refunded = 0
      refund_amount_cents = gross_refund_amount

      if was_priced_tax_inclusive?
        refund_amount_cents = price_in_refund_cents(gross_refund_amount)
        gumroad_tax_cents_refunded = gross_refund_amount - refund_amount_cents
      elsif gumroad_responsible_for_tax? && gumroad_tax_refundable_cents > 0
        tax_rate = gumroad_tax_cents / total_transaction_cents.to_f
        tax_refund_amount = (gross_refund_amount * tax_rate).floor

        # VAT could have been refunded separately from the purchase price (`Purchase#refund_gumroad_taxes!`) and we may not have enough refundable VAT left
        gumroad_tax_cents_refunded = [tax_refund_amount, gumroad_tax_refundable_cents].min
        refund_amount_cents = gross_refund_amount - gumroad_tax_cents_refunded
      end

      if seller_responsible_for_tax?
        tax_rate = tax_cents / total_transaction_cents.to_f
        creator_tax_cents_refunded = (gross_refund_amount * tax_rate).floor
      end

      fee_refund_cents = ((fee_cents.to_f / price_cents.to_f) * refund_amount_cents).floor

      Refund.new(total_transaction_cents: gross_refund_amount,
                 amount_cents: refund_amount_cents,
                 fee_cents: fee_refund_cents,
                 creator_tax_cents: creator_tax_cents_refunded,
                 gumroad_tax_cents: gumroad_tax_cents_refunded,
                 refunding_user_id:)
    end
  end

  # refunding_user_id can't be enforced from console (no current user), in which case it will be nil
  #
  # For buyer-presentment purchases, flow_of_funds.issued_amount is in the buyer's currency,
  # so callers must pass canonical_gross_refund_cents (the canonical USD gross refund) for the
  # canonical refund/balance records, plus the presentment_refund snapshot to persist on the refund.
  # Direct callers that only have the processor flow of funds (refund webhooks, settlement
  # declines) get the canonical amount + snapshot derived from the presentment amount; if no
  # consistent derivation is possible the refund fails closed rather than booking buyer-currency
  # cents as canonical USD.
  def refund_purchase!(flow_of_funds, refunding_user_id, stripe_refund = nil, is_for_fraud = false,
                       canonical_gross_refund_cents: nil, presentment_refund: nil, note: nil, gumroad_funded: false,
                       balance_reconciliation_needed: false, block_job_id: nil)
    if buyer_presentment? && canonical_gross_refund_cents.nil?
      derived = derive_presentment_refund_from_flow_of_funds(flow_of_funds)
      return false if derived.blank?

      canonical_gross_refund_cents = derived.canonical_gross_refund_cents
      presentment_refund ||= derived.presentment_refund
    end
    # Building on the note above the method signature: `funds_refunded` is canonical US dollar
    # cents in both branches, which is what makes the comparison against `total_transaction_cents`
    # below a canonical-to-canonical one. On an ordinary (non-buyer-currency) purchase,
    # `flow_of_funds.issued_amount` is already canonical US dollars — that is the leg Gumroad
    # issues the charge in — so the fallback is safe to use directly. On a buyer-currency
    # purchase the block above always sets `canonical_gross_refund_cents` (or returns false), so
    # the fallback is unreachable there and a presentment amount can never be booked as canonical.
    funds_refunded = canonical_gross_refund_cents || flow_of_funds.issued_amount.cents.abs
    ActiveRecord::Base.transaction do
      # Failed-refund reversals lock the purchase before their refund and balance rows.
      # Use the same order here so a single-purchase refund cannot hold a balance while
      # waiting for a purchase row that a reversal already holds. (Combined-charge
      # refunds take all their purchase locks up front in id order — see
      # Charge#refund_and_save! — so they follow the same purchase-first order.)
      # reload first: reading any json_data-backed attribute on a row whose json_data
      # column is NULL dirties the record in memory, and lock! raises on dirty records.
      # Reloading discards that phantom change; lock! reloads again under FOR UPDATE.
      reload.lock!
      partially_refunded_previously = self.stripe_partially_refunded
      self.stripe_refunded = (gross_amount_refunded_cents + funds_refunded) >= total_transaction_cents
      self.stripe_partially_refunded = !self.stripe_refunded

      vat_already_refunded = gumroad_tax_cents > 0 && gumroad_tax_cents == gumroad_tax_refunded_cents

      refund = build_refund(gross_refund_amount: funds_refunded, refunding_user_id:)

      unless refund.present?
        logger.error "Failed creating a refund: #{self.inspect} :: flow_of_funds :: #{flow_of_funds.inspect} :: stripe_refund :: #{stripe_refund}"
        errors.add :base, "The purchase could not be refunded. Please check the refund amount."
        return false
      end

      if stripe_refund
        refund.status = stripe_refund.status
        refund.processor_refund_id = stripe_refund.id
      end
      if presentment_refund
        presentment_refund.json_data.each { |key, value| refund.public_send("#{key}=", value) }
        # Stripe settles refunds at the live rate, not the locked quote rate; keep the
        # settled facts on the refund so treasury can reconcile the per-refund FX delta
        # against the canonical balance debit.
        settled_amount = flow_of_funds&.settled_amount
        if settled_amount.present? && buyer_presentment?
          refund.presentment_settled_currency = settled_amount.currency
          refund.presentment_settled_amount_cents = settled_amount.cents
        end
      end
      refund.is_for_fraud = is_for_fraud
      refund.gumroad_funded = true if gumroad_funded
      refund.balance_reconciliation_needed = true if balance_reconciliation_needed
      skip_seller_balance = gumroad_funded || balance_reconciliation_needed
      # Free-text explanation of why the refund happened (e.g. "Buyer was charged twice").
      # Shown to the creator in the notification email when a team member issued the refund.
      refund.note = note if note.present?
      # A capped refund and the remaining refund can belong to different jobs.
      refund.fraud_refund_block_job_id = block_job_id if is_for_fraud && block_job_id
      refunds << refund
      self.is_refund_chargeback_fee_waived = !charged_using_gumroad_merchant_account? || is_for_fraud
      mark_giftee_purchase_as_refunded(is_partially_refunded: self.stripe_partially_refunded?) if is_gift_sender_purchase
      subscription.cancel_immediately_if_pending_cancellation! if subscription.present?
      decrement_balance_for_refund_or_chargeback!(flow_of_funds, refund:) unless chargedback_not_reversed? || skip_seller_balance
      mark_product_purchases_as_refunded!(is_partially_refunded: self.stripe_partially_refunded?)
      save!
      # skip_seller_balance means this refund must not move the seller's money. The dispute-win
      # transfer is a seller debit, so it stays with the paths that already debit the seller.
      reverse_the_transfer_made_for_dispute_win!(refund:) if chargedback? && chargeback_reversed && !skip_seller_balance
      reverse_excess_amount_from_stripe_transfer(refund:) if stripe_partially_refunded && vat_already_refunded && !skip_seller_balance
      debit_processor_fee_from_merchant_account!(refund) unless is_refund_chargeback_fee_waived || chargedback_not_reversed? || skip_seller_balance
      Credit.create_for_vat_exclusive_refund!(refund:) if (paypal_order_id.present? || merchant_account&.is_a_stripe_connect_account?) && !chargedback_not_reversed? && !skip_seller_balance
      subscription.original_purchase.update!(should_exclude_product_review: true) if subscription&.should_exclude_product_review_on_charge_reversal?
      send_refunded_notification_webhook
      if partially_refunded_previously || self.stripe_partially_refunded
        # Pass the refund's buyer-currency amount as plain values (not the Refund id):
        # this enqueue happens inside the transaction, so the mailer job could run
        # before the Refund row is committed/visible and would miss it.
        CustomerMailer.partial_refund(email, link.id, id, funds_refunded, formatted_refund_state, refund.presentment_amount_cents, refund.presentment_currency).deliver_later(queue: "critical")
      else
        CustomerMailer.refund(email, link.id, id).deliver_later(queue: "critical")
      end
      # Those callbacks are manually invoked because of a rails issue: https://github.com/rails/rails/issues/39972
      update_creator_analytics_cache(force: true)
      # Refunding impacts many of the ES document fields,
      # including but not limited to: amount_refunded_cents, fee_refunded_cents, affiliate_credit.*, etc.
      # Reindexing the entire document is simpler, and future-proof with regards to new fields added later.
      send_to_elasticsearch("index")

      enqueue_update_sales_related_products_infos_job(false)

      unless refund.user&.is_team_member?
        # Check for low balance and put the creator on probation
        LowBalanceFraudCheckWorker.perform_in(5.seconds, id)
      end

      true
    end.tap do |refunded|
      # After commit: ChargeProcessor.refund! has already moved the money.
      # A failed license write must not roll back stripe_refunded.
      disable_attached_license_if_fully_refunded!(for_fraud: is_for_fraud) if refunded
    end
  end

  def refund_partial_purchase!(gross_refund_amount_cents, refunding_user_id, processor_refund_id: nil)
    ActiveRecord::Base.transaction do
      # Same purchase-first lock order as refund_purchase!: take the purchase row
      # lock before touching refund or balance rows, so this path cannot hold a
      # balance while a failed-refund reversal holds the purchase. reload first
      # because reading a json_data-backed attribute on a row whose json_data is
      # NULL dirties the record, and lock! raises on dirty records. Read the
      # partial-refund flag only after the lock so it reflects committed state.
      reload.lock!
      partially_refunded_previously = self.stripe_partially_refunded
      if (gross_amount_refunded_cents + gross_refund_amount_cents) >= total_transaction_cents
        self.stripe_partially_refunded = false
        self.stripe_refunded = true
      else
        self.stripe_refunded = false
        self.stripe_partially_refunded = true
      end
      self.is_refund_chargeback_fee_waived = !charged_using_gumroad_merchant_account?
      if partially_refunded_previously && stripe_refunded
        refund = build_partial_full_refund(refunding_user_id:)
      else
        refund = build_refund(gross_refund_amount: gross_refund_amount_cents,
                              refunding_user_id:)
      end

      if refund.present?
        refund.processor_refund_id = processor_refund_id
        refunds << refund
      end
      save!
      Credit.create_for_vat_exclusive_refund!(refund:) if paypal_order_id.present? || merchant_account&.is_a_stripe_connect_account?
      debit_processor_fee_from_merchant_account!(refund) unless is_refund_chargeback_fee_waived
      # refund can be nil here (build_partial_full_refund may return nothing). Pass the
      # refund's buyer-currency amount as plain values (not the Refund id): this enqueue
      # happens inside the transaction, so the mailer job could run before the Refund row
      # is committed/visible and would miss it.
      CustomerMailer.partial_refund(email, link.id, id, gross_refund_amount_cents, formatted_refund_state, refund&.presentment_amount_cents, refund&.presentment_currency).deliver_later(queue: "critical")
      true
    end.tap do |refunded|
      disable_attached_license_if_fully_refunded! if refunded
    end
  end

  def refund_gumroad_taxes!(refunding_user_id:, note: nil, business_vat_id: nil, vat_exempt_territory: false)
    gumroad_tax_refundable_cents = self.gumroad_tax_refundable_cents
    if stripe_refunded || gumroad_tax_refundable_cents <= 0
      # Populate a user-facing message so callers that render errors.full_messages
      # (dashboard, admin UI, admin API) never show a blank failure. Callers for
      # which this outcome is expected and non-blocking (invoice generation after
      # the VAT was already refunded) filter this specific message out.
      errors.add :base, NO_TAX_TO_REFUND_ERROR_MESSAGE
      return false
    end

    if chargedback_not_reversed?
      errors.add :base, ACTIVE_DISPUTE_REFUND_ERROR_MESSAGE
      return false
    end

    # Buyer-presentment purchases were charged in the buyer's currency, and Stripe
    # denominates refunds in the original charge currency, so a standalone VAT refund
    # must send the remaining presentment Gumroad-tax amount, never canonical USD cents.
    # Fail closed when no consistent tax-only presentment amount can be computed.
    # The presentment math re-reads refunds.effective; it must see the same primary
    # state the canonical refundable amount above was computed from, or a lagging
    # replica could produce a processor amount that disagrees with it.
    presentment_refund = nil
    if buyer_presentment?
      ApplicationRecord.connected_to(role: :writing) do
        presentment_refund = Purchase::PresentmentRefund.new(purchase: self, canonical_gross_refund_cents: gumroad_tax_refundable_cents).tax_only_result if stripe_charge_processor?
      end
      return false if presentment_refund.blank? && buyer_presentment_refund_blocked?
    end
    processor_refund_amount_cents = presentment_refund ? presentment_refund.presentment_amount_cents : gumroad_tax_refundable_cents

    begin
      logger.info("Refunding purchase: #{id} gumroad taxes: #{self.gumroad_tax_refundable_cents}")
      charge_refund = ChargeProcessor.refund!(charge_processor_id, stripe_transaction_id,
                                              amount_cents: processor_refund_amount_cents,
                                              reverse_transfer: false,
                                              merchant_account:,
                                              paypal_order_purchase_unit_refund: paypal_order_id.present?,
                                              purchase: self)
      logger.info("Refunding purchase: #{id} completed with ID: #{charge_refund.id}, Flow of Funds: #{charge_refund.flow_of_funds.to_h}")

      ActiveRecord::Base.transaction do
        # Same purchase-first lock order as refund_purchase!: lock the purchase row
        # before inserting the refund, so this path cannot hold an uncommitted
        # refunds insert while a failed-refund reversal holds the purchase row and
        # scans purchase.refunds under FOR UPDATE (an InnoDB deadlock cycle of the
        # same class as the one fixed for combined charges — see #5918). reload
        # first because reading a json_data-backed attribute on a row whose
        # json_data is NULL dirties the record, and lock! raises on dirty records.
        # Capture the subscription BEFORE reloading: reload clears the association
        # cache, and callers (e.g. Subscription#charge! right after a VAT refund)
        # may hold the same in-memory subscription instance and expect to see the
        # VAT ID we store on it below.
        subscription_to_update = subscription
        reload.lock!
        refund = Refund.new(total_transaction_cents: gumroad_tax_refundable_cents,
                            amount_cents: 0,
                            creator_tax_cents: 0,
                            fee_cents: 0,
                            gumroad_tax_cents: gumroad_tax_refundable_cents,
                            refunding_user_id:)
        refund.note = note
        refund.business_vat_id = business_vat_id
        refund.processor_refund_id = charge_refund.id
        if presentment_refund
          presentment_refund.json_data.each { |key, value| refund.public_send("#{key}=", value) }
          settled_amount = charge_refund.flow_of_funds&.settled_amount
          if settled_amount.present?
            refund.presentment_settled_currency = settled_amount.currency
            refund.presentment_settled_amount_cents = settled_amount.cents
          end
        end
        refunds << refund
        save!
        Credit.create_for_vat_refund!(refund:) if paypal_order_id.present? || merchant_account&.is_a_stripe_connect_account?

        # Store VAT ID on subscription so future recurring charges are automatically VAT-exempt.
        # Use the pre-reload instance: callers may hold it and read business_vat_id in memory.
        subscription_to_update&.update_business_vat_id!(business_vat_id) if business_vat_id.present?
        subscription_to_update&.mark_vat_exempt_territory! if vat_exempt_territory
      end
      true
    rescue ChargeProcessorAlreadyRefundedError => e
      logger.error "Charge was already refunded in purchase: #{external_id}. Response: #{e.message}"
      errors.add :base, Purchase::Refundable::ALREADY_REFUNDED_ERROR_MESSAGE
      false
    rescue ChargeProcessorInsufficientFundsError => e
      logger.error "Insufficient funds to refund Gumroad taxes for purchase: #{external_id}. Response: #{e.message}"
      errors.add :base, insufficient_funds_refund_error_message
      false
    rescue ChargeProcessorInvalidRequestError => e
      logger.error "Tax refund encountered an invalid request error in purchase: #{external_id}. Response: #{e.message}"
      errors.add :base, Purchase::Refundable::PROCESSOR_REJECTED_REFUND_ERROR_MESSAGE
      false
    rescue ChargeProcessorUnavailableError => e
      logger.error "Error while refunding a charge: #{e.message} in purchase: #{external_id}"
      errors.add :base, "There is a temporary problem. Try to refund later."
      false
    end
  end

  def refunded_by_fraud_job?(job_id)
    job_id.present? && refunds.any? { |refund| refund.fraud_refund_block_job_id == job_id }
  end

  def refund_for_fraud_and_block_buyer!(refunding_user_id, skip_already_refunded: false)
    result = refund_for_fraud!(refunding_user_id, skip_already_refunded:)
    # nil means there was nothing to refund (see refund_for_fraud!); in that case the
    # buyer must not be blocked either — no money moved, so no fraud side effects.
    return result unless result == true

    block_buyer!(blocking_user_id: refunding_user_id)
  end

  def refund_for_fraud!(refunding_user_id, skip_already_refunded: false, block_job_id: nil, paypal_request_id: nil)
    result = refund_and_save!(refunding_user_id, is_for_fraud: true, block_job_id:, paypal_request_id:)
    return false if result == false
    # refund_and_save! returns nil (not false) when there is nothing left to refund:
    # already refunded, no processor transaction, or nothing refundable. Bulk callers
    # pass skip_already_refunded: true so a purchase refunded by a concurrent run is
    # skipped cleanly — no subscription cancellation, no creator email, no counting.
    return nil if skip_already_refunded && result.nil?

    subscription.cancel_effective_immediately! if subscription.present? && !subscription.deactivated?
    # A free item on a fraud charge has nothing to refund, so there is nothing to tell the creator.
    nothing_refunded = result.nil? && price_cents.zero?
    ContactingCreatorMailer.purchase_refunded_for_fraud(id).deliver_later(queue: "default") unless seller.suspended? || nothing_refunded
    # Covers already-refunded retries: refund_and_save! is a no-op then, so the
    # post-commit hook on refund_purchase! never ran.
    disable_attached_license_if_fully_refunded!(for_fraud: true)
    true
  end

  # /v2/licenses/verify rejects disabled keys but not stripe_refunded, so a
  # refunded purchase otherwise keeps a working key until the seller disables it.
  # Look up the License row by purchase_id: Purchase#license_key is nil when the
  # product is not currently flagged licensed, and Purchase#license remaps a
  # renewal onto the original purchase's key.
  # Must run after the refund transaction commits — disable! is a separate
  # write, and a failure here must not undo stripe_refunded after the processor
  # has already returned the money.
  def disable_attached_license_if_fully_refunded!(for_fraud: false)
    purchases = [self]
    purchases.concat(product_purchases.to_a) if is_bundle_purchase?

    purchases.each do |purchase|
      next unless purchase.stripe_refunded?

      targets = []
      if purchase.is_recurring_subscription_charge
        targets << purchase.subscription&.original_purchase&.license if for_fraud
      else
        targets << License.find_by(purchase_id: purchase.id)
        if purchase.is_gift_sender_purchase && purchase.gift_given&.giftee_purchase_id
          targets << License.find_by(purchase_id: purchase.gift_given.giftee_purchase_id)
        end
      end

      targets.compact.uniq.each { |license| license.disable! unless license.disabled? }
    end
  rescue StandardError => e
    logger.error "Failed to disable license after refund for purchase #{id}: #{e.class}: #{e.message}"
    ErrorNotifier.notify(
      "Failed to disable license after refund",
      context: {
        purchase_id: id,
        purchase_external_id: external_id,
        error_class: e.class.name,
        error: e.message,
      }
    )
  end

  def buyer_presentment_refund_blocked?
    return false if purchase_presentment.blank?

    # Fail closed whenever a presentment refund amount cannot be computed (non-Stripe
    # processor, or an allocator edge case). Sending canonical USD cents to Stripe for a
    # buyer-currency charge would refund the wrong amount.
    errors.add :base, BUYER_PRESENTMENT_REFUND_ERROR_MESSAGE
    ErrorNotifier.notify(
      "Buyer-presentment refund blocked: no presentment refund amount computable",
      context: {
        purchase_id: id,
        purchase_external_id: external_id,
        charge_id: charge&.id,
        purchase_presentment_id: purchase_presentment.id,
        charge_presentment_id: purchase_presentment.charge_presentment_id,
      }
    )
    true
  end

  # Stricter than refund_purchase! for a full refund: build_refund's full-refund branches skip the amount check.
  def refund_recordable_from?(flow_of_funds)
    issued_amount = flow_of_funds&.issued_amount
    return false if issued_amount.nil?

    gross_cents = buyer_presentment? ? presentment_refund_from_flow_of_funds(flow_of_funds)&.canonical_gross_refund_cents : issued_amount.cents.abs
    gross_cents.present? && partial_refund_amount_acceptable?(gross_cents)
  end

  def partial_refund_amount_acceptable?(gross_refund_cents)
    gross_refund_cents.positive? && gross_refund_cents <= gross_amount_refundable_cents
  end

  def presentment_refund_from_flow_of_funds(flow_of_funds)
    issued_amount = flow_of_funds&.issued_amount
    return unless issued_amount&.currency.to_s.downcase == purchase_presentment.presentment_currency.to_s.downcase

    Purchase::PresentmentRefund.from_presentment_amount(purchase: self, presentment_amount_cents: issued_amount.cents.abs)
  end

  # Derives the canonical refund amount + presentment snapshot for a refund that arrived with
  # only a buyer-currency flow of funds (refund webhooks, settlement declines). Returns nil —
  # and notifies — when the flow of funds is not in the presentment currency or no consistent
  # derivation is possible, so the caller fails closed.
  def derive_presentment_refund_from_flow_of_funds(flow_of_funds)
    issued_amount = flow_of_funds&.issued_amount
    derived = presentment_refund_from_flow_of_funds(flow_of_funds)
    return derived if derived.present?

    errors.add :base, BUYER_PRESENTMENT_REFUND_ERROR_MESSAGE
    ErrorNotifier.notify(
      "Buyer-presentment refund blocked: cannot derive canonical amount from flow of funds",
      context: {
        purchase_id: id,
        purchase_external_id: external_id,
        charge_id: charge&.id,
        purchase_presentment_id: purchase_presentment.id,
        flow_of_funds_issued_currency: issued_amount&.currency,
        flow_of_funds_issued_cents: issued_amount&.cents,
      }
    )
    nil
  end

  def formatted_refund_state
    return "" unless stripe_partially_refunded || stripe_refunded

    stripe_partially_refunded ? "partially" : "fully"
  end

  def within_refund_policy_timeframe?
    return false unless successful? || gift_receiver_purchase_successful? || not_charged?
    return false if refunded? || chargedback?

    refund_policy = purchase_refund_policy
    return false unless refund_policy.present?

    max_days = refund_policy.max_refund_period_in_days
    return false if max_days.nil? || max_days <= 0

    created_at > max_days.days.ago
  end

  private
    # The charge-currency snapshot of a PayPal order refund, in the units of the purchase's
    # charge-currency snapshot (Stripe charge subunits, see Purchase::PaypalChargeCurrencySnapshot).
    # nil when PayPal did not report the amount or it cannot be matched; never raises, since
    # the money has already moved.
    def paypal_charge_currency_refund_snapshot(charge_refund)
      reported_amount = charge_refund.refund.try(:amount)
      return unless reported_amount.respond_to?(:value) && reported_amount.respond_to?(:currency_code)

      currency = reported_amount.currency_code.to_s.downcase
      units = BigDecimal(reported_amount.value.to_s) * StripeChargeProcessor.charge_subunit_to_unit(currency)
      return unless units.finite? && units == units.to_i

      Purchase::PresentmentRefund.from_paypal_charge_currency_refund(purchase: self, currency:, amount_cents: units.to_i)
    rescue StandardError => e
      ErrorNotifier.notify("PayPal charge currency refund snapshot failed", context: { purchase_id: id, error_class: e.class.name, error: e.message })
      nil
    end

    # Stripe reports the refunded amount in minor units; a PayPal order refund returns a money
    # object instead (`value` is a decimal string), so scale it and report the currency it was
    # refunded in rather than passing the object off as cents.
    def reported_processor_refund_amount(charge_refund)
      reported_amount = charge_refund.refund.try(:amount)
      if reported_amount.respond_to?(:value) && reported_amount.value.present?
        { processor_refund_amount_cents: (BigDecimal(reported_amount.value.to_s) * unit_scaling_factor(reported_amount.currency_code)).to_i,
          processor_refund_currency: reported_amount.currency_code.to_s.downcase }
      else
        # Accounting amounts can be synthetic USD, so leave missing processor details unknown.
        { processor_refund_amount_cents: reported_amount,
          processor_refund_currency: charge_refund.refund.try(:currency)&.to_s&.downcase }
      end
    end

    def refundable_amounts
      amounts_query = "COALESCE(SUM(total_transaction_cents), 0) AS tt_cents, COALESCE(SUM(amount_cents), 0) AS p_cents, " \
                        "COALESCE(SUM(creator_tax_cents), 0) AS ct_cents, COALESCE(SUM(gumroad_tax_cents), 0) as gt_cents," \
                        "COALESCE(SUM(fee_cents), 0) AS ft_cents"
      # Effective refunds only: a failed refund's money came back to us, so its
      # amounts are still refundable — counting the failed row here would record a
      # zero-amount Refund row after Stripe already moved real money on a re-refund.
      existing_refunds = refunds.effective.select(amounts_query).first
      return unless existing_refunds
      { total_transaction_cents: (total_transaction_cents - existing_refunds.tt_cents),
        amount_cents: (price_cents - existing_refunds.p_cents),
        fee_cents: (fee_cents - existing_refunds.ft_cents),
        creator_tax_cents: (tax_cents - existing_refunds.ct_cents),
        gumroad_tax_cents: (gumroad_tax_cents - existing_refunds.gt_cents) }
    end

    def reverse_the_transfer_made_for_dispute_win!(refund:)
      return unless merchant_account&.holder_of_funds == HolderOfFunds::STRIPE
      return unless dispute&.won_at.present?

      transfers = Stripe::Transfer.list({ destination: merchant_account.charge_processor_merchant_id, created: { gte: dispute.won_at.to_i - 60000 },  limit: 100 })
      transfer = transfers.select { |tr| tr["description"]&.include?("Dispute #{dispute.charge_processor_dispute_id} won") }.first
      return if transfer.blank?

      # The dispute-win transfer holds the seller's share of the whole charge. Reverse the share of
      # every refund that debited the seller, less what is already reversed: tax-only refunds and
      # refunds that did not debit the seller then add nothing, and each refund corrects rounding.
      purchases = charge ? charge.successful_purchases.to_a : [self]
      refunds = Refund.where(purchase_id: purchases.map(&:id)).select(&:effective?)
      exempt, debited = refunds.partition { _1.gumroad_funded || _1.balance_reconciliation_needed }
      debited_cents = debited.sum { _1.total_transaction_cents - _1.gumroad_tax_cents.to_i }
      base_cents = purchases.sum { _1.total_transaction_cents - _1.gumroad_tax_cents.to_i }
      return unless base_cents.positive?

      target = if exempt.empty? && purchases.all?(&:stripe_refunded?)
        transfer.amount
      else
        [(transfer.amount * debited_cents / base_cents.to_r).round, transfer.amount].min
      end
      amount = target - transfer.amount_reversed.to_i
      return unless amount.positive?

      Stripe::Transfer.create_reversal(transfer.id, { amount: }, { idempotency_key: "dispute_win_reversal_#{refund.processor_refund_id || refund.id}" })
    end

    # Stripe collection waits for the OUTERMOST commit: Charge#refund_and_save! wraps several
    # purchase refunds in one transaction, and a crash mid-collection must not roll back a
    # refund Stripe already paid. The committed pending marker lets the hourly job finish it.
    def debit_processor_fee_from_merchant_account!(refund)
      Credit.create_for_refund_fee_retention!(refund:)
      return unless refund.fee_retention_pending

      refund_id = refund.id
      purchase_id = id
      AfterCommitEverywhere.after_commit do
        Refund.find(refund_id).recover_pending_fee_retention!
      rescue StandardError => e
        Rails.logger.error("Refund fee collection after commit failed (refund_id=#{refund_id}): #{e.class}: #{e.message}")
        ErrorNotifier.notify(e, context: { refund_id:, purchase_id: })
      end
    end

    def insufficient_funds_refund_error_message
      return insufficient_funds_paypal_refund_error_message unless charge_processor_id == StripeChargeProcessor.charge_processor_id

      case merchant_account&.holder_of_funds
      when HolderOfFunds::CREATOR
        INSUFFICIENT_FUNDS_CREATOR_STRIPE_BALANCE_ERROR_MESSAGE
      when HolderOfFunds::STRIPE
        INSUFFICIENT_FUNDS_STRIPE_BALANCE_ERROR_MESSAGE
      else
        INSUFFICIENT_FUNDS_GUMROAD_BALANCE_ERROR_MESSAGE
      end
    end

    # A PayPal order refund is drawn from the merchant account that received the capture (the
    # purchase's merchant_account), never from whichever PayPal account the seller has connected now.
    # When that account has since been disconnected, say so: reconnecting a different account
    # cannot fund the refund, and "your PayPal account" would point the seller at the wrong one.
    def insufficient_funds_paypal_refund_error_message
      return INSUFFICIENT_FUNDS_PAYPAL_BALANCE_ERROR_MESSAGE if merchant_account.nil?
      return INSUFFICIENT_FUNDS_PAYPAL_BALANCE_ERROR_MESSAGE if merchant_account.alive? && merchant_account.charge_processor_alive?

      format(INSUFFICIENT_FUNDS_DISCONNECTED_PAYPAL_BALANCE_ERROR_MESSAGE, merchant_id: merchant_account.charge_processor_merchant_id)
    end

    def reverse_excess_amount_from_stripe_transfer(refund:)
      return unless merchant_account&.holder_of_funds == HolderOfFunds::STRIPE
      return unless refund.purchase.gumroad_tax_cents > 0 && refund.purchase.gumroad_tax_refunded_cents == refund.purchase.gumroad_tax_cents

      # A transfer reversal must be denominated in the TRANSFER's own currency, which is not
      # always the merchant account's currency: a Gumroad-managed CAD account receives USD
      # transfers for a USD charge, while a buyer-currency (presentment) charge settling in
      # EUR produces a EUR transfer. So the currency has to be read off the transfer itself
      # rather than assumed from either side.
      #
      # The refund's balance transaction carries the same money in both denominations:
      #
      #   issued_amount_net_cents  — canonical USD, what Gumroad's books are kept in
      #   holding_amount_net_cents — the currency the merchant account holds
      #
      # Picking the leg that matches the transfer is what keeps this correct. Sending the
      # canonical USD number against a EUR transfer is a real production defect: a live
      # EUR-settling seller had a 366 EUR-cent transfer against a 416 USD-cent canonical
      # figure, so the reversal took roughly 50 cents too much from the seller. It reads as
      # a currency bug but it lands as lost seller money.
      refund_balance_transaction = refund.balance_transactions.where(user_id: refund.purchase.seller_id).last
      return if refund_balance_transaction.nil?

      stripe_charge = Stripe::Charge.retrieve(refund.purchase.stripe_transaction_id)
      transfer = Stripe::Transfer.retrieve(id: stripe_charge.transfer)
      transfer_currency = transfer.currency.to_s.downcase

      amount_to_reverse_cents =
        if transfer_currency == Currency::USD
          refund_balance_transaction.issued_amount_net_cents.abs
        elsif transfer_currency == refund_balance_transaction.holding_amount_currency.to_s.downcase
          refund_balance_transaction.holding_amount_net_cents.abs
        end

      # Neither leg is denominated in the transfer's currency, so any number sent here would
      # be a guess at the seller's expense. Better to move no money and leave a trace.
      if amount_to_reverse_cents.nil?
        Rails.logger.info(
          "reverse_excess_amount_from_stripe_transfer: skipping refund #{refund.id} — transfer #{transfer.id} " \
          "is in #{transfer_currency}, but the balance transaction only has " \
          "#{refund_balance_transaction.issued_amount_currency}/#{refund_balance_transaction.holding_amount_currency}"
        )
        return
      end
      return unless amount_to_reverse_cents.positive?

      # A retry can find its earlier reversal beyond the ten embedded results, so search every page.
      existing_reversal = StripeChargeProcessor.each_refund_fee_reversal(transfer.reversals).find do |reversal|
        reversal.source_refund == refund.processor_refund_id ||
          StripeChargeProcessor.external_refund_reversal_for?(reversal, refund.processor_refund_id)
      end
      amount_already_reversed_cents = existing_reversal&.amount&.abs || 0

      return unless amount_already_reversed_cents < amount_to_reverse_cents

      # Reversals not tied to this refund — a dispute withdrawal, an earlier refund on the same
      # charge — still consume the transfer's reversibility, so the request has to fit in what
      # Stripe has left.
      transfer_cents_available_to_reverse = transfer.amount.to_i - transfer.amount_reversed.to_i
      reversal_amount_cents = [amount_to_reverse_cents - amount_already_reversed_cents,
                               transfer_cents_available_to_reverse].min
      return unless reversal_amount_cents.positive?

      # Gumroad's ledger stays in USD regardless of the transfer's currency, so the credit's
      # canonical leg comes from the USD figure rather than by converting the reversal amount
      # back (a second conversion would add its own rounding error). When the reversal is
      # partial, the canonical leg takes the same proportion so both legs describe the same
      # slice of money.
      canonical_amount_cents = refund_balance_transaction.issued_amount_net_cents.abs
      reversal_amount_usd_cents =
        if reversal_amount_cents == amount_to_reverse_cents
          canonical_amount_cents
        else
          (canonical_amount_cents * reversal_amount_cents.to_d / amount_to_reverse_cents).round
        end

      transfer_reversal = begin
        Stripe::Transfer.create_reversal(transfer.id, { amount: reversal_amount_cents })
      rescue Stripe::InvalidRequestError => e
        # Stripe has already taken the refund, so letting this out rolls the refund bookkeeping
        # back; nothing is owed once the transfer is fully reversed.
        raise unless e.message.match?(/already fully reversed/i)

        ErrorNotifier.notify(e, context: { purchase_id: id, refund_id: refund.id, transfer_id: transfer.id })
        return
      end

      destination_refund = Stripe::Refund.retrieve(transfer_reversal.destination_payment_refund,
                                                   stripe_account: refund.purchase.merchant_account.charge_processor_merchant_id)

      destination_balance_transaction = Stripe::BalanceTransaction.retrieve(destination_refund.balance_transaction,
                                                                            stripe_account: refund.purchase.merchant_account.charge_processor_merchant_id)

      Credit.create_for_partial_refund_transfer_reversal!(amount_cents_usd: -reversal_amount_usd_cents,
                                                          amount_cents_holding_currency: -destination_balance_transaction.net.abs,
                                                          merchant_account: refund.purchase.merchant_account)
    end
end
