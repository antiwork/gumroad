# frozen_string_literal: true

# Finalizes the purchase once the charge has been confirmed by the user on the front-end.
class Purchase::ConfirmService < Purchase::BaseService
  # Long enough for the first confirm's Stripe call and success hooks.
  LOCK_ACQUISITION_TIMEOUT = 20
  MEMBERSHIP_ENDED_MESSAGE = "Your membership ended before the bank approved the payment. We will refund the charge."
  PAYMENT_PENDING_MESSAGE = "We are still checking your payment. Please wait before trying again."
  COMPLETED_STATES = %w[successful not_charged preorder_authorization_successful].freeze
  private_constant :LOCK_ACQUISITION_TIMEOUT, :COMPLETED_STATES

  attr_reader :params

  def initialize(purchase:, params:)
    @purchase = purchase
    @preorder = purchase.preorder
    @params = params
  end

  # The browser can post the same confirmation twice at the same time. The second request waits for
  # the first, then sees its result. This lock is not the row lock, which would stay held during the
  # Stripe call. If the wait runs out, go on: Purchase still books each credit only once.
  def perform
    lock = SuoSemaphore.purchase_confirmation(purchase.id, acquisition_timeout: LOCK_ACQUISITION_TIMEOUT)
    token = lock.lock
    reload_if_state_changed
    result = confirm
    purchase.membership_ended_before_approval ? MEMBERSHIP_ENDED_MESSAGE : result
  ensure
    lock&.unlock(token) if token
  end

  # True when the purchase was complete before this call, so its success was already recorded.
  def already_completed?
    @already_completed == true
  end

  private
    def confirm
      # Free purchases, free trials (not_charged), and authorized preorders are already done
      # before a follow-on confirm POST. Treat all completed checkout states as idempotent so a
      # later sibling authentication round does not convert them into retryable failures.
      if completed?
        @already_completed = true
        return
      end

      # The failure webhook can finish before the browser reports the bank's refusal.
      if purchase.failed? && purchase.membership_card_action
        codes = [purchase.stripe_error_code, CardParamsHelper.check_for_errors(params)&.card_error_code]
        return PurchaseErrorCode::MEMBERSHIP_BANK_DID_NOT_APPROVE_MESSAGE if codes.intersect?(PurchaseErrorCode::BANK_DID_NOT_APPROVE_ERROR_CODES)
      end

      # If the purchase has changed its state and is no longer in_progress, we can't confirm it.
      # Example 1: the time to complete SCA has expired and we have marked this purchase as failed in the background.
      # Example 2: user has purchased the same product in another tab and we canceled this purchase as potential duplicate.
      return "There is a temporary problem, please try again (your card was not charged)." unless purchase.in_progress?

      # The first confirmation already announced this change. The settlement job finishes the purchase.
      return if purchase.membership_ended_before_approval
      return if purchase.previous_original_purchase_id.present? && purchase.pending_processor_settlement?

      error_message = check_for_card_handling_error
      return error_message if error_message.present?

      # Recurring registrations on a setup intent (multi-product checkouts, free trials, preorders) complete
      # asynchronously when the buyer had to authenticate (3DS), so the synchronous mandate
      # check in Order::ChargeService never saw the succeeded intent. Re-check now that the
      # buyer has confirmed — in the background, because the check retrieves the setup intent
      # from Stripe and this is a buyer-facing request. Observability only — it never fails
      # the purchase.
      if purchase.processor_setup_intent_id.present? && purchase.credit_card&.requires_mandate?
        CheckIndianCardMandateRegistrationJob.perform_async(purchase.id)
      end

      # Free trials and preorder authorizations finalize from SetupIntent alone. When a sibling
      # group's debit is already processing, the browser suppresses stripe_error so charged
      # groups are not failed — resolve this group's own SetupIntent before marking success.
      if (purchase.is_free_trial_purchase? || purchase.is_preorder_authorization?) &&
         purchase.processor_setup_intent_id.present? &&
         purchase.processor_payment_intent_id.blank?
        # get_setup_intent needs a Stripe merchant_account; without one, fail closed below.
        setup_intent = if purchase.merchant_account.present?
          ChargeProcessor.get_setup_intent(purchase.merchant_account, purchase.processor_setup_intent_id)
        end
        unless setup_intent&.succeeded?
          purchase.stripe_error_code ||= "setup_intent_authentication_failed"
          purchase.errors.add(:base, "We couldn't authorize your card for this payment. Please try again or use a different payment method.") if purchase.errors.empty?
          error_message = purchase.errors.full_messages[0]
          handle_purchase_failure
          return error_message
        end
      end

      if purchase.is_preorder_authorization?
        mark_preorder_authorized
        return
      end

      # Paid purchase with only a SetupIntent was never charged (gp#2437): finalizing would
      # book balances with no money moved. Refuse unless ConfirmService already created the charge.
      if purchase.processor_setup_intent_id.present? &&
         purchase.processor_payment_intent_id.blank? &&
         purchase.stripe_transaction_id.blank? &&
         !purchase.free_purchase? && !purchase.is_free_trial_purchase? && !purchase.is_test_purchase?
        purchase.errors.add(:base, "There is a temporary problem, please try again (your card was not charged).") if purchase.errors.empty?
        error_message = purchase.errors.full_messages[0]
        handle_purchase_failure
        return error_message
      end

      purchase.confirm_charge_intent!

      # A webhook or the status sync can finish the purchase during the Stripe call.
      reload_if_completed_elsewhere
      if completed?
        @already_completed = true
        return
      end

      if purchase.membership_payment_reversed?
        handle_purchase_failure
        return "The payment was refunded or disputed. Your membership has not changed."
      end

      if purchase.errors.present?
        # A failed lookup can follow a successful charge. Let status sync resolve the payment.
        if purchase.previous_original_purchase_id.present? && purchase.processor_payment_intent_id.present? &&
           (purchase.error_code.in?([PurchaseErrorCode::STRIPE_UNAVAILABLE, PurchaseErrorCode::PROCESSOR_INVALID_REQUEST]) ||
             purchase.charge_intent&.succeeded? || purchase.charge_intent&.processing?)
          return PAYMENT_PENDING_MESSAGE
        end

        error_message = purchase.errors.full_messages[0]
        handle_purchase_failure
        return error_message
      end

      if purchase.pending_buyer_presentment_settlement?
        purchase.subscription.complete_pending_plan_change!(purchase) if purchase.previous_original_purchase_id.present?
        # The card was charged but Stripe settlement data is not available yet; leave the
        # purchase in_progress and let the finalization job book balances and send the
        # receipt once real settlement data exists. Standalone confirms (subscription
        # upgrades/resubscriptions) have no Charge row, so they use the purchase-level job.
        if purchase.charge.present?
          FinalizeBuyerPresentmentChargeJob.perform_in(FinalizeBuyerPresentmentChargeJob::INITIAL_DELAY, purchase.charge.id)
        else
          FinalizeBuyerPresentmentPurchaseJob.perform_in(FinalizeBuyerPresentmentPurchaseJob::INITIAL_DELAY, purchase.id)
        end
        return
      end

      if membership_change_charge?
        pending_plan_change = purchase.pending_membership_purchase_id.present?
        purchase.subscription.handle_purchase_success(purchase)
        return if purchase.membership_ended_before_approval

        purchase.subscription.complete_pending_restart!(purchase)
        UpdateIntegrationsOnTierChangeWorker.perform_async(purchase.subscription.id, purchase.previous_original_purchase_id) unless pending_plan_change
      else
        handle_purchase_success
      end
      nil
    end

    # Charges from Subscription::UpdaterService: upgrades, restarts and overdue payments.
    def membership_change_charge?
      purchase.is_upgrade_purchase? ||
        purchase.previous_original_purchase_id.present? ||
        purchase.subscription&.is_resubscription_pending_confirmation?
    end

    def reload_if_state_changed
      # A concurrent confirmation can save the charge ID without changing the purchase state.
      state, charge_id = ApplicationRecord.connected_to(role: :writing) do
        Purchase.where(id: purchase.id).pick(:purchase_state, :stripe_transaction_id)
      end
      purchase.reload if state != purchase.purchase_state || (purchase.previous_original_purchase_id.present? && charge_id != purchase.stripe_transaction_id)
    end

    # Only a completed state replaces this copy, which can carry charge data that is not saved yet.
    def reload_if_completed_elsewhere
      purchase.reload if stored_purchase_state.in?(COMPLETED_STATES)
    end

    def stored_purchase_state
      ApplicationRecord.connected_to(role: :writing) { Purchase.where(id: purchase.id).pick(:purchase_state) }
    end

    def completed?
      purchase.purchase_state.in?(COMPLETED_STATES)
    end

    def check_for_card_handling_error
      card_data_handling_error = CardParamsHelper.check_for_errors(params)
      if card_data_handling_error.present?
        purchase.stripe_error_code = card_data_handling_error.card_error_code
        report_subscription_browser_error if purchase.subscription.present?
        if purchase.previous_original_purchase_id.present? && purchase.processor_payment_intent_id.present?
          # The browser can lose the response after the bank has approved the payment.
          return PAYMENT_PENDING_MESSAGE unless purchase.cancel_charge_intent
        else
          handle_purchase_failure
        end

        if purchase.subscription.present? && purchase.stripe_error_code.in?(PurchaseErrorCode::BANK_DID_NOT_APPROVE_ERROR_CODES)
          PurchaseErrorCode::MEMBERSHIP_BANK_DID_NOT_APPROVE_MESSAGE
        else
          PurchaseErrorCode.customer_error_message(card_data_handling_error.error_message)
        end
      end
    end

    # Stripe never sees a browser-side 3DS error, and a codeless one leaves stripe_error_code blank,
    # so this report is the only record of it. It is best-effort: the buyer must still get the error.
    def report_subscription_browser_error
      stripe_error = params[:stripe_error]
      ErrorNotifier.notify(
        "Subscription confirm browser error",
        purchase_id: purchase.id,
        subscription_id: purchase.subscription_id,
        stripe_error_type: stripe_error[:type].to_s.first(100),
        stripe_error_code: stripe_error[:code].to_s.first(100),
        stripe_error_decline_code: stripe_error[:decline_code].to_s.first(100),
        stripe_error_message: stripe_error[:message].to_s.first(500),
      )
    rescue StandardError => e
      Rails.logger.error("Subscription confirm browser error report failed for purchase #{purchase.id}: #{e.class}: #{e.message}")
    end
end
