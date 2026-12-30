# frozen_string_literal: true

module Purchase::ChargeEventsHandler
  extend ActiveSupport::Concern

  # Event types that require action from us when matched to a Gumroad charge. For all other types (e.g. a
  # `charge.succeeded` or other informational event) a missing chargeable is benign: it means the charge was not
  # created by Gumroad. This happens routinely for connected Stripe accounts, where we receive webhooks for every
  # charge the account processes, including ones unrelated to Gumroad. We ignore those instead of notifying.
  ACTIONABLE_EVENT_TYPES_WITHOUT_CHARGEABLE = [
    ChargeEvent::TYPE_DISPUTE_FORMALIZED,
    ChargeEvent::TYPE_DISPUTE_WON,
    ChargeEvent::TYPE_DISPUTE_LOST,
    ChargeEvent::TYPE_SETTLEMENT_DECLINED,
    ChargeEvent::TYPE_CHARGE_REFUND_UPDATED,
    ChargeEvent::TYPE_REFUND_FAILED,
  ].freeze

  # The event types whose builders carry `stripe_connect_account_id` in extras, used to
  # scope the missing-chargeable alert below. An event arriving via the Connect webhook
  # endpoint can belong to the seller's own (non-Gumroad) Stripe activity — their own
  # store's refunds and disputes — so a missing chargeable there is routine and stays
  # quiet. On the platform endpoint every such event belongs to a Gumroad charge, so a
  # miss is alerted on — especially TYPE_REFUND_FAILED, where dropping the event would
  # mean a buyer was never made whole and nobody heard about it.
  CONNECT_SCOPED_EVENT_TYPES = [
    ChargeEvent::TYPE_CHARGE_REFUND_UPDATED,
    ChargeEvent::TYPE_REFUND_FAILED,
    ChargeEvent::TYPE_DISPUTE_FORMALIZED,
    ChargeEvent::TYPE_DISPUTE_WON,
    ChargeEvent::TYPE_DISPUTE_LOST,
  ].freeze

  class_methods do
    def handle_charge_event(event)
      logger.info("Charge event: #{event.to_h.to_json}")

      chargeable = Charge::Chargeable.find_by_stripe_event(event)

      if chargeable.nil?
        sellers_own_event = CONNECT_SCOPED_EVENT_TYPES.include?(event.type) &&
          event.extras.try(:[], :stripe_connect_account_id).present?
        if ACTIONABLE_EVENT_TYPES_WITHOUT_CHARGEABLE.include?(event.type) && !sellers_own_event
          ErrorNotifier.notify("Could not find a Chargeable on Gumroad for Stripe Charge ID: #{event.charge_id}, " \
                    "charge reference: #{event.charge_reference} for event id: #{event.charge_event_id}.")
        end
        return
      end

      chargeable.handle_event(event)
    end
  end

  def handle_event(event)
    case event.type
    when ChargeEvent::TYPE_DISPUTE_FORMALIZED
      handle_event_dispute_formalized!(event)
    when ChargeEvent::TYPE_DISPUTE_WON
      handle_event_dispute_won!(event)
    when ChargeEvent::TYPE_DISPUTE_LOST
      handle_event_dispute_lost!(event)
    when ChargeEvent::TYPE_SETTLEMENT_DECLINED
      handle_event_settlement_declined!(event)
    when ChargeEvent::TYPE_CHARGE_SUCCEEDED, ChargeEvent::TYPE_PAYMENT_INTENT_SUCCEEDED
      handle_event_succeeded!(event)
    when ChargeEvent::TYPE_PAYMENT_INTENT_PROCESSING
      handle_event_processing!(event)
    when ChargeEvent::TYPE_PAYMENT_INTENT_FAILED
      handle_event_failed!(event)
    when ChargeEvent::TYPE_CHARGE_REFUND_UPDATED
      handle_event_refund_updated!(event)
    when ChargeEvent::TYPE_REFUND_FAILED
      handle_event_refund_failed!(event)
    when ChargeEvent::TYPE_INFORMATIONAL
      handle_event_informational!(event)
    end
    charged_purchases.each { _1.update!(stripe_status: event.comment) }
  end

  def handle_event_settlement_declined!(event)
    unless charged_purchases.any?(&:successful?)
      ErrorNotifier.notify("Invalid charge event received for failed #{self.class.name} #{external_id} - " \
                      "received settlement declined notification with ID #{event.charge_event_id}")
      return
    end

    charged_purchases.each do |purchase|
      purchase_event = Event.where(purchase_id: purchase.id, event_name: "purchase").last
      unless purchase_event.nil?
        Event.create(
          event_name: "settlement_declined",
          purchase_id: purchase_event.purchase_id,
          browser_fingerprint: purchase_event.browser_fingerprint,
          ip_address: purchase_event.ip_address
        )
      end

      flow_of_funds = is_a?(Charge) ?
                          purchase.build_flow_of_funds_from_combined_charge(event.flow_of_funds) :
                          event.flow_of_funds
      purchase.refund_purchase!(flow_of_funds, nil)

      # Same gate as the chargeback paths in Charge::Disputable: read the purchase's own
      # subscription, and keep installment plans out of a by_buyer cancel the model rejects.
      subscription = Subscription.find_by(id: purchase.subscription_id)
      if subscription.present? && !subscription.is_installment_plan? && subscription.deactivated_at.nil?
        subscription.cancel_effective_immediately!(by_buyer: true)
      end
      purchase.mark_giftee_purchase_as_chargeback if purchase.is_gift_sender_purchase

      purchase.mark_product_purchases_as_chargedback!
    end

    # TODO: Send failure email w/ settlement declined notification.
  end

  def handle_event_succeeded!(event)
    handle_event_informational!(event)

    return finalize_client_confirmed_charge!(event) if event.type == ChargeEvent::TYPE_PAYMENT_INTENT_SUCCEEDED && client_confirmed_charge?

    charged_purchases.each do |purchase|
      next unless purchase.in_progress?
      if event.type == ChargeEvent::TYPE_PAYMENT_INTENT_SUCCEEDED && purchase.membership_card_action
        # The buyer can close the page after approval. Use the same lock as browser confirmation.
        if event.processor_payment_intent_id.present? && event.processor_payment_intent_id == purchase.processor_payment_intent_id
          result = Purchase::ConfirmService.new(purchase:, params: {}).perform
          # Leave the event unprocessed so a retry can finish the charge.
          raise ChargeProcessorUnavailableError, result if result == Purchase::ConfirmService::PAYMENT_PENDING_MESSAGE
        end
        next
      end
      next unless purchase.is_an_async_off_session_charge_in_india?

      stripe_charge = ChargeProcessor.get_charge(StripeChargeProcessor.charge_processor_id,
                                                 event.charge_id,
                                                 merchant_account: purchase.merchant_account)
      purchase.with_lock do
        # The recovery pass can finalize this row while the processor lookup is in flight.
        next unless purchase.in_progress?

        purchase.save_charge_data(stripe_charge)
        # Recurring charges on Indian cards remain in processing for 26 hours after which we receive this charge.succeeded webhook.
        # Setting purchase.succeeded_at to be same as purchase.created_at here, instead of setting it as current timestamp,
        # as we use succeeded_at to calculate the membership period and termination dates etc. and do not want those to shift by a day.
        # For all other purchases, the succeeded_at and created_at are only a few seconds apart,
        # as all other charges succeed immediately in-sync and do not have an intermediate processing state.
        succeeded_at = Time.current > purchase.created_at + 1.hour ? purchase.created_at : nil
        if purchase.subscription.present?
          purchase.subscription.handle_purchase_success(purchase, succeeded_at:)
        else
          purchase.update_balance_and_mark_successful!
          ActivateIntegrationsWorker.perform_async(purchase.id)
        end
      end
    end
  end

  def handle_event_failed!(event)
    handle_event_informational!(event)

    # A client-confirm charge (card SCA drop-off, or a delayed-notification method like ACH whose
    # debit later fails) transitions its still-in_progress purchases to failed so the buyer is
    # returned to a resubmittable cart. The intent funds one charge, so every purchase in the group
    # fails together. The in_progress? guard below is what makes a re-delivered webhook safe:
    # mark_failed! only defines the in_progress -> failed transition, so calling it on an
    # already-terminal purchase would raise AASM::InvalidTransition.
    if client_confirmed_charge?
      # Async payment methods (Cash App Pay, Link, ACH) fail via this webhook instead of raising
      # a Stripe::CardError at confirm time, so this is the only chance to record why the payment
      # failed. Persist the decline reason the processor extracted from the intent's
      # last_payment_error, matching what the synchronous confirm path stores.
      stripe_error_code = event.extras.try(:[], "stripe_error_code")
      charged_purchases.each do |purchase|
        # Re-read under the row lock: a finalizer may have booked it since it was loaded.
        purchase.with_lock do
          next unless purchase.in_progress?
          purchase.stripe_error_code = stripe_error_code if stripe_error_code.present?
          purchase.mark_failed!
        end
      end
      # Keep any buyer-currency presentment snapshot: the intent returns to
      # requires_payment_method and can still succeed, and booking that success needs the
      # snapshot's amount and currency. A retry never reuses these purchases.
      return
    end

    stripe_error_code = event.extras.try(:[], "stripe_error_code")
    charged_purchases.each do |purchase|
      next unless purchase.in_progress?
      if purchase.membership_card_action
        next unless event.processor_payment_intent_id.present? && event.processor_payment_intent_id == purchase.processor_payment_intent_id

        # The first attempt can fail before the same intent asks the buyer to approve it.
        intent = ChargeProcessor.get_charge_intent(purchase.merchant_account, event.processor_payment_intent_id)
        if intent&.canceled? || intent&.requires_payment_method?
          purchase.with_lock do
            next unless purchase.in_progress?
            purchase.stripe_error_code = stripe_error_code if stripe_error_code.present?
            if intent.canceled?
              Purchase::MarkFailedService.new(purchase).perform
            else
              purchase.cancel_charge_intent
            end
          end
        end
      elsif purchase.is_an_async_off_session_charge_in_india?
        purchase.stripe_error_code = stripe_error_code if stripe_error_code.present?
        if purchase.subscription.present?
          purchase.subscription.handle_purchase_failure(purchase)
        else
          purchase.mark_failed!
        end
      end
    end
  end

  def handle_event_processing!(event)
    handle_event_informational!(event)
  end

  def handle_event_informational!(event)
    transaction_fee_cents = event.extras.try(:[], "fee_cents")
    update_processor_fee_cents!(processor_fee_cents: transaction_fee_cents) if transaction_fee_cents
  end

  private
    def client_confirmed_charge?
      is_a?(Charge) && client_confirmed?
    end

    def finalize_client_confirmed_charge!(event = nil)
      # Scoped to this charge: multi-seller orders hold several client-confirmed charges, and
      # finalizing another group from this event would save the wrong charge data. Recover a
      # missing PI id from the webhook when an uncertain resume set client_confirmed only.
      if is_a?(Charge) && stripe_payment_intent_id.blank? && event&.processor_payment_intent_id.present?
        # Retrieve on this charge's Stripe account and require our transfer_group before saving.
        # A crafted webhook can point transfer_group at another CH- id; never trust the event id alone.
        begin
          stripe_opts = if merchant_account&.is_a_stripe_connect_account?
            { stripe_account: merchant_account.charge_processor_merchant_id }
          else
            {}
          end
          stripe_intent = Stripe::PaymentIntent.retrieve(event.processor_payment_intent_id, stripe_opts)
          if stripe_intent.present? && stripe_intent.transfer_group.to_s == id_with_prefix
            update!(stripe_payment_intent_id: event.processor_payment_intent_id)
            purchases.each do |purchase|
              next if purchase.processor_payment_intent.present?
              purchase.create_processor_payment_intent!(intent_id: event.processor_payment_intent_id)
            end
          end
        rescue Stripe::StripeError => e
          Rails.logger.info("Skipping unverified PaymentIntent recovery for charge #{id}: #{e.message}")
        end
      end
      promote_confirmed_setup_intents_for_client_confirmed_charge!
      Order::FinalizeConfirmedChargeService.new(order:, charge: self).perform
    end

    def promote_confirmed_setup_intents_for_client_confirmed_charge!
      return unless is_a?(Charge)

      purchases.each do |purchase|
        card = purchase.credit_card
        setup_intent_id = purchase.processor_setup_intent_id
        next if card.blank? || setup_intent_id.blank? || !card.requires_mandate?

        setup_intent = ChargeProcessor.get_setup_intent(purchase.merchant_account, setup_intent_id)
        next unless setup_intent&.succeeded?

        existing_id = card.merchant_scoped_setup_intent_id_for(purchase.merchant_account)
        if existing_id.present? && existing_id.to_s != setup_intent_id.to_s
          existing_si = ChargeProcessor.get_setup_intent(purchase.merchant_account, existing_id)
          existing_amount = existing_si&.card_mandate_options&.[](:amount) ||
                            existing_si&.card_mandate_options&.[]("amount") ||
                            existing_si&.card_mandate_options&.try(:amount)
          new_amount = setup_intent.card_mandate_options&.[](:amount) ||
                       setup_intent.card_mandate_options&.[]("amount") ||
                       setup_intent.card_mandate_options&.try(:amount)
          # Keep a newer/higher mandate; still promote replacements that raise the cap.
          next if existing_amount.present? && new_amount.present? && existing_amount.to_i >= new_amount.to_i
        end

        card.store_stripe_setup_intent_id!(purchase.merchant_account, setup_intent_id)
      end
    rescue StandardError => e
      ErrorNotifier.notify(e, charge_id: try(:id))
    end
end
