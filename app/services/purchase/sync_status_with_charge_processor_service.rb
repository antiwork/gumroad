# frozen_string_literal: true

# Syncs the purchase status with Stripe/PayPal
class Purchase::SyncStatusWithChargeProcessorService
  # Charge statuses that count as success but are not final: the money may still settle or still
  # fail, so a purchase sitting behind one of these is waiting, not stuck.
  PENDING_CHARGE_STATUSES = %w[pending created approved].freeze

  attr_accessor :purchase, :mark_as_failed
  # Why the last #perform did not succeed, for callers that report on rows they could not heal:
  # :succeeded means the charge is genuinely good and the purchase still could not be finalized.
  # nil until #perform has actually consulted the processor.
  attr_reader :charge_outcome

  def initialize(purchase, mark_as_failed: false, require_final_charge_status: false, enqueue_charge_receipt: true)
    @purchase = purchase
    @mark_as_failed = mark_as_failed
    @require_final_charge_status = require_final_charge_status
    @enqueue_charge_receipt = enqueue_charge_receipt
  end

  def perform
    return false unless purchase.in_progress? || purchase.failed?

    # Client-confirmed recovery must use the PaymentIntent finalizer so recurring instruments are
    # persisted before fulfillment. The delegated finalizer owns its own row lock, and a failed
    # purchase stays failed here: only the finalizer's late-success guards may revive it.
    if client_confirmed_charge?
      # Scope to this purchase's charge: a multi-seller order can hold several
      # client-confirmed charges, and the order-wide finalizer would pick one arbitrarily.
      finalizer_args = { order: purchase.charge.order, charge: purchase.charge }
      if @require_final_charge_status
        charge_intent = ChargeProcessor.get_charge_intent(
          purchase.charge.merchant_account,
          purchase.charge.stripe_payment_intent_id
        )
        @charge_outcome = classify_charge_intent(charge_intent)
        return false unless @charge_outcome == :succeeded

        finalizer_args[:charge_intent] = charge_intent
      end
      finalizer = Order::FinalizeConfirmedChargeService.new(**finalizer_args)
      begin
        finalizer.perform
      ensure
        @charge_outcome = classify_charge_intent(finalizer.charge_intent)
      end
      return purchase.reload.successful?
    end

    return sync_giftee_purchase_with_gifter if purchase.is_gift_receiver_purchase?

    # The generic path has no unique balance-transaction guard, so hold the row through fulfillment.
    purchase.with_lock do
      # Re-read under the lock: whoever we queued behind may have just finalized this row.
      next false unless purchase.in_progress? || purchase.failed?

      restore_failed_purchase_to_in_progress!

      # The processor lookup scopes by purchase.merchant_account, so a missing or stale
      # Gumroad account must be repaired from the charge before the lookup: a seller's
      # direct charge is invisible to a platform-scoped retrieve, and the raise would skip
      # a repair placed after it. A nil charge account stays nil (fail closed).
      charge_merchant_account = purchase.charge&.merchant_account
      if charge_merchant_account.present? && charge_merchant_account != purchase.merchant_account &&
         purchase.merchant_account&.user_id.blank?
        purchase.update!(merchant_account: charge_merchant_account)
      end

      approved_paypal_order = purchase.charge&.buyer_approved_paypal_order?
      charge = if approved_paypal_order
        ChargeProcessor.search_charge(charge_processor_id: purchase.charge_processor_id, purchase:)
      else
        ChargeProcessor.get_or_search_charge(purchase)
      end
      if approved_paypal_order && charge&.status != "completed"
        if charge&.status.in?(%w[denied declined failed refunded partially_refunded reversed voided])
          @charge_outcome = charge.refunded ? :refunded : :unsuccessful
          purchase.stripe_status = charge.status
          purchase.mark_failed!
        else
          @charge_outcome = :pending
        end
        next false
      end
      success_statuses = ChargeProcessor.charge_processor_success_statuses(purchase.charge_processor_id)
      @charge_outcome = classify(charge, success_statuses)
      charge_succeeded = charge && success_statuses.include?(charge.status) &&
                         !charge.try(:refunded) && !charge.try(:refunded?) && !charge.try(:disputed)
      charge_succeeded &&= @charge_outcome == :succeeded if @require_final_charge_status

      if charge_succeeded && @charge_outcome == :succeeded && charge.flow_of_funds.nil? &&
         !purchase.stripe_charge_processor? && purchase.is_part_of_combined_charge?
        # Non-Stripe processors never produce a flow of funds (PaypalCharge deliberately skips
        # building one), so "nil, wait for settlement" would wait forever. Synthesize the same
        # simple flow of funds the normal success path does in Purchase#load_flow_of_funds,
        # sized to the whole combined charge because the split below divides by it.
        charge.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, purchase.charge.amount_cents)
      end

      if charge_succeeded && charge.flow_of_funds.nil? &&
         (purchase.processor_settlement_deferrable? || purchase.is_part_of_combined_charge?)
        # The charge succeeded but the processor has not produced the balance transaction the flow
        # of funds is read from, so retry later rather than failing a purchase whose money moved.
        # Combined charges defer regardless of ownership: the per-purchase split needs real
        # settlement data and this path has no Stripe USD fallback, so proceeding would book
        # balances from a nil flow. Only the uncredited-destination-payment cause is bounded (by
        # StripeCharge::DESTINATION_PAYMENT_SETTLEMENT_GRACE); every other cause waits
        # indefinitely, and the retry jobs stop scanning at
        # Purchase::UnstickStuckInProgressService::MAX_AGE.
        false
      elsif charge_succeeded
        if approved_paypal_order
          purchase.stripe_status = PaypalApiPaymentStatus::COMPLETED
          purchase.save_charge_data(charge)
        end
        purchase.flow_of_funds = if purchase.is_part_of_combined_charge?
          purchase.build_flow_of_funds_from_combined_charge(charge.flow_of_funds)
        else
          charge.flow_of_funds
        end
        purchase.stripe_transaction_id = charge.id unless purchase.stripe_transaction_id.present?
        purchase.charge.processor_transaction_id = charge.id if purchase.charge.present? && purchase.charge.processor_transaction_id.blank?
        purchase.merchant_account = purchase.send(:prepare_merchant_account, purchase.charge_processor_id) unless purchase.merchant_account.present?
        if purchase.balance_transactions.exists?
          purchase.mark_successful!
        elsif purchase.is_recurring_subscription_charge && purchase.subscription.original_purchase.present?
          # handle_purchase_success always touches original_purchase; a first purchase that
          # already has a subscription row but no original still goes through MarkSuccessfulService.
          purchase.subscription.handle_purchase_success(purchase)
        else
          Purchase::MarkSuccessfulService.new(purchase).perform
        end
        # Any row that can defer on settlement data may be a preorder charge or commission
        # completion whose owner still needs to be marked done once the purchase succeeds.
        complete_later_charge_owner if purchase.processor_settlement_deferrable?
        if @enqueue_charge_receipt && purchase.successful? && purchase.uses_charge_receipt?
          # Sidekiq pushes immediately; the receipt must only see committed fulfillment.
          AfterCommitEverywhere.after_commit do
            receipt_charge = purchase.charge
            next if receipt_charge.receipt_sent?

            SendChargeReceiptJob.perform_async(receipt_charge.id)
          rescue StandardError => e
            # Receipt dispatch failed after commit; fulfillment must stay successful.
            ErrorNotifier.notify(e) { |report| report.add_metadata(:purchase, { id: purchase.id }) }
          end
        end
        true
      elsif charge.nil? && purchase.free_purchase?
        Purchase::MarkSuccessfulService.new(purchase).perform
        true
      else
        fail_unpaid_purchase if mark_as_failed
        false
      end
    end
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked => e
    # Another caller holds the row and is deciding this purchase's outcome right now. Failing it
    # here would contradict whatever they land on, so report and leave the row to them.
    ErrorNotifier.notify(e) { |report| report.add_metadata(:purchase, { id: purchase.id }) }
    false
  rescue StandardError => e
    ErrorNotifier.notify(e) { |report| report.add_metadata(:purchase, { id: purchase.id }) }
    # An unavailable client-confirm finalizer cannot prove the PaymentIntent failed; it may already
    # have captured funds. Leave it recoverable rather than telling the buyer payment failed.
    # A giftee only mirrors its gifter, so a failed completion is retried rather than failed.
    unknown_paypal_outcome = purchase.charge&.buyer_approved_paypal_order? && !e.is_a?(ChargeProcessorInvalidRequestError)
    return false if membership_change_intent?

    purchase.mark_failed! if mark_as_failed && !client_confirmed_charge? && !purchase.is_gift_receiver_purchase? && !unknown_paypal_outcome
    false
  end

  private
    def membership_change_intent?
      purchase.previous_original_purchase_id.present? && purchase.processor_payment_intent_id.present?
    end

    # A missing charge does not mean a buyer can no longer approve the intent.
    def fail_unpaid_purchase
      return purchase.mark_failed! unless membership_change_intent?
      return Purchase::MarkFailedService.new(purchase).perform if charge_outcome.in?([:refunded, :disputed])

      intent = ChargeProcessor.get_charge_intent(purchase.merchant_account, purchase.processor_payment_intent_id)
      if intent&.canceled?
        Purchase::MarkFailedService.new(purchase).perform
      elsif intent && purchase.created_at < ChargeProcessor::TIME_TO_COMPLETE_SCA.ago && !intent.succeeded? && !intent.processing?
        purchase.cancel_charge_intent!
      end
    end

    def client_confirmed_charge?
      purchase.charge&.client_confirmed?
    end

    def classify(charge, success_statuses)
      return :missing if charge.nil?
      return :refunded if charge.try(:refunded) || charge.try(:refunded?)
      return :disputed if charge.try(:disputed)
      return :unsuccessful unless success_statuses.include?(charge.status)
      return :pending if charge.status.in?(PENDING_CHARGE_STATUSES)

      :succeeded
    end

    def classify_charge_intent(charge_intent)
      return if charge_intent.nil?

      if charge_intent.succeeded?
        success_statuses = ChargeProcessor.charge_processor_success_statuses(purchase.charge_processor_id)
        classify(charge_intent.charge, success_statuses)
      elsif charge_intent.processing? || charge_intent.awaiting_customer_initiated_payment?
        :pending
      else
        :unsuccessful
      end
    end

    # A giftee purchase is $0 and never charged, so the processor cannot vouch for it: it only
    # ever mirrors its gifter purchase, and stays put while the gifter is undecided.
    def sync_giftee_purchase_with_gifter
      purchase.with_lock do
        next false unless purchase.in_progress?

        gifter_purchase = purchase.gift_received&.gifter_purchase
        # Gift#mark_successful! requires a successful gifter, so other success states stay put.
        if gifter_purchase&.successful?
          Purchase::CompleteGiftLegsService.new(gifter_purchase).perform
          purchase.reload.gift_receiver_purchase_successful?
        else
          purchase.mark_gift_receiver_purchase_failed! if gifter_purchase&.failed?
          false
        end
      end
    end

    def restore_failed_purchase_to_in_progress!
      return unless purchase.failed?

      purchase.update!(purchase_state: "in_progress")
      return unless purchase.is_gift_sender_purchase

      # Only undo what the gifter's failure did; a leg that already succeeded keeps its access.
      # Older syncs failed giftees with the generic failed state, so both failed states restore.
      gift = purchase.gift_given
      gift.update!(state: "in_progress") if gift&.failed?
      giftee_purchase = gift&.giftee_purchase
      giftee_purchase.update!(purchase_state: "in_progress") if giftee_purchase&.purchase_state.in?(%w[failed gift_receiver_purchase_failed])
    end

    def complete_later_charge_owner
      if purchase.is_preorder_charge? && purchase.preorder.is_authorization_successful?
        purchase.preorder.mark_charge_successful!
      elsif purchase.is_commission_completion_purchase? && purchase.commission.present? && !purchase.commission.is_completed?
        purchase.commission.update!(status: Commission::STATUS_COMPLETED, completion_purchase: purchase)
      end
    end
end
