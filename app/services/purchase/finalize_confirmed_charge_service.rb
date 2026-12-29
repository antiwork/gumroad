# frozen_string_literal: true

# Finalizes a single client-confirm purchase from an already-retrieved PaymentIntent.
#
# Unlike Purchase::ConfirmService, it does NOT confirm the intent because the browser already did. It is
# handed a retrieve-only charge intent so a `processing` intent is never re-confirmed (which Stripe
# rejects). Idempotent: a purchase that another trigger (AJAX, return page, or webhook) already
# finalized is a no-op, so fulfillment happens exactly once.
class Purchase::FinalizeConfirmedChargeService < Purchase::BaseService
  def initialize(purchase:, charge_intent:)
    @purchase = purchase
    @preorder = purchase.preorder
    @charge_intent = charge_intent
  end

  def perform
    result = finalize
    # After the purchase has committed: a card that cannot be saved must not undo a paid purchase.
    save_card_for_buyer if result.nil? && purchase.successful?
    result
  end

  private
    attr_reader :charge_intent

    # with_lock serializes AJAX, abandonment-worker, and webhook finalizers so only one can fulfill
    # the captured charge.
    def finalize
      purchase.with_lock do
        restore_failed_purchase_after_late_success! if recoverable_late_success?

        if purchase.successful?
          nil
        elsif !purchase.in_progress?
          "There is a temporary problem, please try again (your card was not charged)."
        elsif charge_intent.succeeded?
          finalize_successful_charge
        elsif charge_intent.processing?
          purchase.update!(stripe_status: StripeIntentStatus::PROCESSING)
          :pending
        elsif charge_intent.awaiting_customer_initiated_payment?
          # The buyer can still pay the Pix or UPI QR code, or the Multibanco voucher, after returning.
          purchase.update!(stripe_status: StripeIntentStatus::REQUIRES_ACTION)
          :pending
        else
          fail_purchase
        end
      end
    rescue StandardError => e
      raise unless charge_intent.succeeded?

      # Stripe has captured the payment, so a local invariant failure must not return a resubmittable
      # error or transition the purchase to failed. The row stays recoverable by status sync.
      ErrorNotifier.notify(
        e,
        context: {
          purchase_id: purchase.id,
          payment_intent_id: charge_intent.payment_intent.id,
        }
      )
      purchase.reload.update_column(:stripe_status, StripeIntentStatus::SUCCESS)
      :pending
    end

    # A purchase failed by an earlier finalize (the intent had not settled yet) is still funded by
    # this intent, so its success must complete it instead of answering "your card was not charged".
    # Anything Stripe or our records say was reversed, already booked, or uncaptured stays failed.
    def recoverable_late_success?
      return false unless purchase.failed? && charge_intent.succeeded?
      # Settlement deferral saves the charge ID before fulfillment. succeeded_at also protects
      # completed direct Connect purchases, which have no ledger entry.
      return false if purchase.error_code.present? || purchase.succeeded_at.present?
      return false if purchase.refunds.exists? || purchase.balance_transactions.exists?
      # Failing these ran resubscription/upgrade reversals that restoring the row does not undo, and
      # client-confirm never saves an instrument for later installments.
      return false if purchase.subscription.present? || purchase.is_upgrade_purchase? || purchase.is_installment_payment?

      captured_charge_unreversed? && charge_split_matches_capture?
    end

    # A succeeded intent stays succeeded after refunds and disputes, so read the charge itself.
    def captured_charge_unreversed?
      charge = purchase.charge
      processor_charge = charge_intent.charge
      return false if charge.nil? || charge.stripe_payment_intent_id != charge_intent.id
      return false if processor_charge.nil? || processor_charge.refunded || processor_charge.disputed
      return false if purchase.stripe_transaction_id.present? && purchase.stripe_transaction_id != processor_charge.id
      return false unless processor_charge.try(:amount_refunded_cents) == 0

      presentment = charge.charge_presentment
      expected_currency = presentment&.presentment_currency || Currency::USD
      expected_cents = presentment&.presentment_total_cents || charge.amount_cents
      processor_charge.try(:currency).to_s.casecmp?(expected_currency) && processor_charge.try(:amount_cents) == expected_cents
    end

    # #build_flow_of_funds_from_combined_charge splits the capture across every charged purchase on
    # the charge by these totals. When they add up to what was charged, each purchase books only its
    # own share, so reviving one cannot book more than was captured, whatever its peers' states.
    def charge_split_matches_capture?
      charge = purchase.charge
      charge.charged_purchases.sum(&:total_transaction_cents) == charge.amount_cents
    end

    def restore_failed_purchase_after_late_success!
      purchase.update!(purchase_state: "in_progress", stripe_error_code: nil)
      return unless purchase.is_gift_sender_purchase

      purchase.gift_given&.update!(state: "in_progress")
      purchase.gift_given&.giftee_purchase&.update!(purchase_state: "in_progress")
    end

    def finalize_successful_charge
      purchase.charge_intent = charge_intent
      assign_confirmed_card_presentation(charge_intent.charge)
      # Same missing-settlement deferral as Order::ChargeService / confirm_charge_intent!.
      # Raising inside with_lock rolls back the stripe_transaction_id the retry jobs key on.
      charge_data_saved = purchase.save_charge_data(
        charge_intent.charge,
        allow_missing_flow_of_funds: purchase.processor_settlement_deferrable?
      )

      if charge_data_saved == false
        enqueue_processor_settlement_finalizer
        return :pending
      end

      persist_recurring_payment_method!

      if purchase.errors.present?
        error_message = purchase.errors.full_messages[0]
        handle_purchase_failure
        return error_message
      end

      handle_purchase_success
      nil
    end

    def enqueue_processor_settlement_finalizer
      charge = purchase.charge
      if charge.present?
        FinalizeBuyerPresentmentChargeJob.perform_in(FinalizeBuyerPresentmentChargeJob::INITIAL_DELAY, charge.id)
      else
        FinalizeBuyerPresentmentPurchaseJob.perform_in(FinalizeBuyerPresentmentPurchaseJob::INITIAL_DELAY, purchase.id)
      end
    end

    # Persist the reusable method before creating the subscription. Any missing invariant rolls
    # back fulfillment so a retry cannot leave a live subscription without a renewable instrument.
    def persist_recurring_payment_method!
      return unless purchase.is_original_subscription_purchase?
      return unless purchase.link.is_recurring_billing?
      return if purchase.is_installment_payment? || purchase.is_gift_sender_purchase?
      return if purchase.credit_card.present?

      credit_card = CreditCard.create_from_client_confirmed_intent!(
        payment_intent: charge_intent.payment_intent,
        processor_charge: charge_intent.charge,
        merchant_account: purchase.merchant_account
      )
      purchase.update!(credit_card:)
      # save_charge_data ran before this client-confirmed card existed, so repeat the
      # observability-only Indian-card check now that it can see the saved mandate source.
      purchase.check_indian_card_mandate_was_registered(charge_intent.charge)
    end

    # Saves the card of a one-time purchase to the account of the signed-in buyer who ticked "Save
    # card". Prepare recorded that choice on the intent. Every finalizer runs this, so one that
    # failed here is repaired by the next, and one that already ran leaves the account alone.
    def save_card_for_buyer
      return unless charge_intent.succeeded?

      payment_intent = charge_intent.payment_intent
      return unless Checkout::ClientConfirmSaveCard.requested_on?(payment_intent)
      return unless charge_intent.charge.payment_method_type.to_s == Checkout::ClientConfirmSaveCard::PAYMENT_METHOD_TYPE

      buyer = purchase.order&.purchaser
      return if buyer.blank?

      purchase.with_lock do
        next if purchase.credit_card.present?

        # Purchases of one cart share the charge, so they share the saved card.
        credit_card = purchase.order.purchases.where.not(credit_card_id: nil).first&.credit_card
        if credit_card.nil?
          credit_card = CreditCard.create_from_client_confirmed_purchase!(payment_intent:, processor_charge: charge_intent.charge)
          buyer.update!(credit_card:)
        end
        purchase.update!(credit_card:)
      end
    rescue StandardError => e
      ErrorNotifier.notify(e, context: { purchase_id: purchase.id })
      # Drop the unsaved card so a later save of this record cannot trip on it.
      purchase.reload
    end

    # Client-confirm checkout never builds a server-side chargeable, so derive
    # card_visual/type/country from the confirmed charge. Expiry, fingerprint, and
    # processor id are handled by #save_charge_data.
    def assign_confirmed_card_presentation(processor_charge)
      # Inline non-card methods (e.g. Link) expose no last4/visual, but still carry a
      # card_type/country worth persisting for receipts and analytics.
      if processor_charge.card_last4.blank?
        purchase.card_type = processor_charge.card_type if processor_charge.card_type.present?
        purchase.card_country = processor_charge.card_country if processor_charge.card_country.present?
        return
      end

      purchase.card_visual = ChargeableVisual.build_visual(processor_charge.card_last4, processor_charge.card_number_length)
      purchase.card_type = processor_charge.card_type
      # Only overwrite the previewed card country when Stripe returns a confirmed value; null would
      # clobber card_country while leaving card_country_source as "stripe".
      purchase.card_country = processor_charge.card_country if processor_charge.card_country.present?
    end

    def fail_purchase
      purchase.errors.add(:base, "Sorry, something went wrong.") if purchase.errors.empty?
      error_message = purchase.errors.full_messages[0]
      handle_purchase_failure
      error_message
    end
end
