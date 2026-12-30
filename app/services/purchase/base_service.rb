# frozen_string_literal: true

class Purchase::BaseService
  include AfterCommitEverywhere
  attr_accessor :purchase, :preorder

  protected
    def handle_purchase_success
      if purchase.free_purchase? && purchase.is_preorder_authorization?
        mark_preorder_authorized
        return
      end

      giftee_purchase = nil
      if purchase.is_gift_sender_purchase
        giftee_purchase = purchase.gift_given.giftee_purchase
        giftee_purchase.mark_gift_receiver_purchase_successful
      end

      create_subscription(giftee_purchase) if purchase.link.is_recurring_billing || purchase.is_installment_payment

      # UPI cannot use the ordinary canonical-USD fallback, so persist its INR terms first.
      if purchase.credit_card&.recurring_upi?
        fix_later_charge_presentment
        ensure_upi_later_charge_presentment!
      end

      purchase.update_balance_and_mark_successful!
      fix_later_charge_presentment unless purchase.credit_card&.recurring_upi?
      # A restored gifter can find its gift already successful from before it failed.
      purchase.gift_given.mark_successful! if purchase.is_gift_sender_purchase && !purchase.gift_given.successful?
      purchase.seller.save_gumroad_day_timezone
      after_commit do
        ActivateIntegrationsWorker.perform_async(purchase.id)
        # The recipient's own purchase never reaches the generic success hooks, so activate it here.
        ActivateIntegrationsWorker.perform_async(giftee_purchase.id) if giftee_purchase
      end
    end

    def fix_later_charge_presentment
      Purchase::FixLaterChargePresentmentService.new(purchase:).perform
    end

    def ensure_upi_later_charge_presentment!
      fixing = purchase.subscription&.current_later_charge_presentment
      return if fixing&.presentment_currency == Currency::INR

      error = RuntimeError.new("UPI Autopay signup completed without a durable INR renewal fixing")
      ErrorNotifier.notify(error, purchase_id: purchase.id)
      raise error
    end

    def create_subscription(giftee_purchase)
      return if purchase.subscription.present?

      is_gift = purchase.is_gift_sender_purchase
      charge_occurrence_count =
        if purchase.is_installment_payment
          purchase.link.installment_plan.number_of_installments
        elsif purchase.link.duration_in_months.present? && !purchase.renews_after_duration?
          purchase.link.duration_in_months / BasePrice::Recurrence.number_of_months_in_recurrence(purchase.price.recurrence)
        end

      subscription = purchase.link.subscriptions.build(
        user: is_gift ? giftee_purchase.purchaser : purchase.purchaser,
        credit_card: is_gift ? nil : purchase.credit_card,
        is_test_subscription: purchase.is_test_purchase?,
        is_installment_plan: purchase.is_installment_payment,
        charge_occurrence_count:,
        free_trial_ends_at: purchase.is_free_trial_purchase? ? purchase.created_at + purchase.link.free_trial_duration : nil,
        business_vat_id: purchase.purchase_sales_tax_info&.business_vat_id
      )
      payment_option = PaymentOption.new(
        price: purchase.price,
        installment_plan: purchase.is_installment_payment ? purchase.link.installment_plan : nil
      )

      if purchase.is_installment_payment && purchase.link.installment_plan.present?
        total_price = purchase.total_price_before_installments
        if total_price.present? && total_price > 0
          payment_option.build_installment_plan_snapshot(
            number_of_installments: purchase.link.installment_plan.number_of_installments,
            recurrence: purchase.link.installment_plan.recurrence,
            total_price_cents: total_price
          )
        end
      end

      subscription.payment_options << payment_option
      subscription.save!
      subscription.purchases << [purchase, giftee_purchase].compact
    end

    def handle_purchase_failure
      mark_items_failed
    end

    def mark_items_failed
      if purchase.is_preorder_authorization?
        mark_preorder_failed
      else
        purchase.mark_failed
      end

      purchase.fail_gift_legs! if purchase.is_gift_sender_purchase

      subscription = purchase.subscription
      if subscription&.is_resubscription_pending_confirmation?
        restore_previous_original_purchase(subscription) if purchase.previous_original_purchase_id.present?
        subscription.unsubscribe_and_fail!(preserve_access_for_mandate_failure: false) if subscription.alive?(include_pending_cancellation: false)
        subscription.update_flag!(:is_resubscription_pending_confirmation, false, true)
      elsif subscription.present?
        restore_previous_original_purchase(subscription)
        if purchase.is_upgrade_purchase? || purchase.pending_membership_purchase_id.present?
          subscription.restore_indian_card_mandate_after_failed_reauthorization!(expected_credit_card_id: purchase.credit_card_id)
        end
      end
    end

    # Puts the member back on the plan from before a change that was not paid.
    def restore_previous_original_purchase(subscription)
      if purchase.approved_membership_purchase_id.present?
        approved = subscription.purchases.find(purchase.approved_membership_purchase_id)
        current = approved == subscription.reload_original_purchase
        # Deactivate before the first plan save so the inventory callbacks see the released seat.
        if current && purchase.reactivated_membership && subscription.alive?
          subscription.unsubscribe_and_fail!(preserve_access_for_mandate_failure: false)
        elsif current && purchase.replaced_membership_cancellation.present?
          subscription.restore_membership_cancellation!(purchase.replaced_membership_cancellation)
        end
        if approved.id != purchase.previous_original_purchase_id
          approved.is_access_revoked = true
          approved.save!(validate: false)
          approved.url_redirect&.destroy!
        end
        return unless current
      end
      if purchase.replaced_plan_change_ids.present?
        subscription.subscription_plan_changes.not_applied.where(id: purchase.replaced_plan_change_ids).update_all(deleted_at: nil)
      end
      if purchase.pending_membership_purchase_id.present?
        # The paid plan stayed current. Only the reservation needs to be released.
        plan = subscription.purchases.is_pending_replacement.find_by(id: purchase.pending_membership_purchase_id)
        if plan
          plan.is_pending_replacement = false
          plan.pending_inventory_overlap = nil
          plan.save!(validate: false)
        end
        return
      end

      previous_original_purchase = if purchase.previous_original_purchase_id.present?
        subscription.purchases.find(purchase.previous_original_purchase_id)
      elsif purchase.is_upgrade_purchase?
        # Charges from before the id was recorded.
        subscription.purchases.is_archived_original_subscription_purchase.last
      end
      new_original_purchase = approved || subscription.original_purchase
      return if previous_original_purchase.nil? || previous_original_purchase == new_original_purchase

      Purchase.transaction do
        # Both saves must run the inventory callbacks to return the seat to the paid tier.
        new_original_purchase.is_archived_original_subscription_purchase = true
        new_original_purchase.save!(validate: false)
        previous_original_purchase.is_archived_original_subscription_purchase = false
        previous_original_purchase.save!(validate: false)
        new_original_purchase.license&.update!(purchase_id: previous_original_purchase.id)
        new_original_purchase.email_infos.each { |email_info| email_info.update!(purchase_id: previous_original_purchase.id) }
        Comment.where(purchase: new_original_purchase).update_all(purchase_id: previous_original_purchase.id)
        subscription.last_payment_option.update!(price: previous_original_purchase.price) if previous_original_purchase.price.present?
        if approved
          subscription.reload_original_purchase
          subscription.send_membership_plan_change_webhook(approved, previous_original_purchase, upgrade: !purchase.is_upgrade_purchase?, effective_as_of: Time.current)
          after_commit { UpdateIntegrationsOnTierChangeWorker.perform_async(subscription.id, approved.id) } if subscription.alive?
        end
      end
    end

    def mark_preorder_authorized
      if purchase.is_test_purchase?
        purchase.mark_test_preorder_successful!
        preorder.mark_test_authorization_successful!
      else
        purchase.mark_preorder_authorization_successful!
        preorder.mark_authorization_successful!
      end
    end

    def mark_preorder_failed
      if purchase.is_test_purchase?
        purchase.mark_test_preorder_successful!
        preorder&.mark_test_authorization_successful!
      else
        purchase.mark_preorder_authorization_failed
        preorder&.mark_authorization_failed!
      end
    end
end
