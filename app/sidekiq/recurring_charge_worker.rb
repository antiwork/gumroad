# frozen_string_literal: true

class RecurringChargeWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default, lock: :until_executed

  def perform(subscription_id, ignore_consecutive_failures = false, _deprecated = nil, retry_of = nil)
    ApplicationRecord.connected_to(role: :writing) do
      SuoSemaphore.recurring_charge(subscription_id).lock do
        Rails.logger.info("Processing RecurringChargeWorker#perform(#{subscription_id})")
        # Wait for an offer acceptance to commit before reading the plan. Release the row before charging.
        subscription = Subscription.transaction { Subscription.lock.find(subscription_id) }
        return if subscription.link.user.suspended?
        return unless subscription.alive?(include_pending_cancellation: false)
        indian_card_mandate_recovered = false
        if subscription.india_card_mandate_reliability_enabled? && subscription.renewal_disabled_due_to_indian_card_mandate?
          if subscription.indian_card_mandate_held?
            return unless subscription.resume_held_indian_card_mandate!
            subscription.log_indian_card_mandate_hold_event("renewal_resumed")
          else
            # Keep access active while the charge waits for a mandate that Stripe can use.
            return if subscription.end_refused_indian_card_mandate!
            return unless subscription.refresh_indian_card_mandate! == "active"
            subscription.reload
            return if subscription.renewal_disabled_due_to_indian_card_mandate?
          end
          indian_card_mandate_recovered = true
        end
        return if subscription.is_test_subscription || subscription.current_subscription_price_cents == 0
        return if subscription.charges_completed?
        # An installment plan whose every prior installment was charged back cannot be cancelled
        # (see Subscription#all_charges_disputed?), so without this guard it keeps its schedule and
        # charges the disputing buyer again. Placed before in_free_trial? so it applies regardless of
        # trial state, and returns rather than failing the subscription: a reversed chargeback should
        # let the plan resume by itself on the next tick.
        if subscription.all_charges_disputed?
          Rails.logger.info(
            "RecurringChargeWorker#perform(#{subscription_id}): skipping charge, " \
            "installment plan has a standing chargeback on every installment"
          )
          return
        end
        return if subscription.in_free_trial?
        last_successful_purchase = subscription.purchases.successful.last
        return if last_successful_purchase && (last_successful_purchase.created_at + subscription.period) > Time.current

        return if renewal_already_charged?(subscription, after: last_successful_purchase)

        last_purchase = subscription.purchases.last

        return if last_purchase.in_progress? && last_purchase.sync_status_with_charge_processor
        return if subscription.has_a_charge_in_progress?
        # A newer try may have charged.
        return if retry_of && last_purchase.id != retry_of
        if ignore_consecutive_failures && last_purchase.failed? && !indian_card_mandate_recovered
          if subscription.seconds_overdue_for_charge > Subscription::ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE
            Rails.logger.info("RecurringChargeWorker#perform(#{subscription_id}): marking subscription failed")
            subscription.unsubscribe_and_fail!
          end
          return
        end

        # Check if the user has initiated any plan changes that must be applied at
        # the end of the current billing period. If so, apply the most recent change
        # before charging.
        plan_changes = subscription.subscription_plan_changes.alive
        latest_applicable_plan_change = subscription.latest_applicable_plan_change
        check_mandate_terms_after_plan_change = latest_applicable_plan_change.present? &&
          subscription.india_card_mandate_reliability_enabled? &&
          subscription.credit_card_to_charge&.stripe_charge_processor? &&
          subscription.credit_card_to_charge.requires_mandate?
        mandate_terms_before_plan_change = if check_mandate_terms_after_plan_change
          subscription.indian_card_mandate_terms
        end
        stored_mandate_setup_intent = subscription.active_indian_card_mandate_setup_intent if check_mandate_terms_after_plan_change
        override_params = {}
        if latest_applicable_plan_change.present?
          mandate_reauthorization_required = false
          begin
            if subscription.link.is_legacy_subscription? && !subscription.link.allow_parallel_purchases?
              inventory = Purchase::CreateService.inventory_lock_for(subscription.link)
              token = inventory.lock
              raise "Could not lock inventory for membership #{subscription_id}" unless token
              return unless subscription.reload.alive?(include_pending_cancellation: false)
              change = subscription.latest_applicable_plan_change
              # Retry from the start so the worker also rechecks whether a charge is due.
              raise "Plan changed during renewal for membership #{subscription_id}" unless change == latest_applicable_plan_change

              latest_applicable_plan_change = change
            end

            previous_versions = subscription.original_purchase.variant_attributes.to_set
            new_price = subscription.link.prices.is_buy.alive.find_by(recurrence: latest_applicable_plan_change.recurrence) ||
              subscription.link.prices.is_buy.find_by(recurrence: latest_applicable_plan_change.recurrence) # use live price if exists, else deleted price
            tier, quantity, amount = renewal_terms(subscription, latest_applicable_plan_change)

            skip_preparing_for_charge = false
            begin
              ActiveRecord::Base.transaction do
                subscription.update_current_plan!(
                  new_variants: [tier],
                  new_price:,
                  new_quantity: quantity,
                  perceived_price_cents: amount,
                  is_applying_plan_change: true,
                  skip_preparing_for_charge:,
                  defer_tax_location_check: false, # this plan is kept, unlike a price lookup
                )
                latest_applicable_plan_change.update!(applied: true)
                subscription.reload

                mandate_reauthorization_required = check_mandate_terms_after_plan_change &&
                  subscription.indian_card_mandate_terms != mandate_terms_before_plan_change &&
                  !subscription.indian_card_setup_intent_terms_match?(stored_mandate_setup_intent)
                if mandate_reauthorization_required
                  subscription.require_indian_card_mandate_reauthorization!(clear_existing_mandate: true)
                end
                plan_changes.map(&:mark_deleted!)
              end
            rescue Subscription::UpdateFailed
              subscription.reload
              raise if skip_preparing_for_charge || !apply_without_card?(subscription, latest_applicable_plan_change)
              # A missing or unreachable card must not block the plan. The charge below handles the card.
              skip_preparing_for_charge = true
              retry
            end
          rescue Subscription::UpdateFailed => e
            Rails.logger.info("RecurringChargeWorker#perform(#{subscription_id}) failed: #{e.class} (#{e.message})")
            return
          ensure
            inventory.unlock(token) if token
          end
          same_tier = subscription.reload.original_purchase.variant_attributes.to_set == previous_versions
          subscription.original_purchase.schedule_workflows_for_variants unless same_tier
          override_params[:is_upgrade_purchase] = true # avoid double charged error
          subscription.reload

          UpdateIntegrationsOnTierChangeWorker.perform_async(subscription.id) unless same_tier
          return if mandate_reauthorization_required
        end

        subscription.charge!(override_params:)
        Rails.logger.info("Completed processing RecurringChargeWorker#perform(#{subscription_id})")
      end
    end
  end

  # A paid renewal books the next one while this job still holds its lock, which drops a booking with
  # the same arguments. Book it again once the lock is free. If the first booking got through, the lock
  # drops this one.
  def self.after_unlock(item)
    ApplicationRecord.connected_to(role: :writing) do
      subscription = Subscription.find_by(id: item["args"].first)
      return unless subscription&.alive?(include_pending_cancellation: false)
      return if subscription.charges_completed?

      last_purchase = subscription.purchases.successful.last
      return if last_purchase&.succeeded_at.nil?

      next_charge_at = last_purchase.succeeded_at + subscription.period
      subscription.schedule_charge(next_charge_at) if next_charge_at.future?
    end
  end

  private
    # After a processor error the answer may be lost, not the charge. Ask before charging again. An
    # error here fails the job, so nothing is charged while the answer is unknown.
    def renewal_already_charged?(subscription, after:)
      unanswered = subscription.purchases.failed
        .where("purchases.id > ? AND purchases.created_at > ?", after&.id.to_i, Subscription::ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE.ago)
        .select { _1.has_payment_network_error? && renewal_try?(_1, subscription, after:) }

      unanswered.any? do |purchase|
        charge = charge_at_processor(purchase)
        next false if charge.nil?

        Rails.logger.info("RecurringChargeWorker#perform(#{subscription.id}): failed purchase #{purchase.id} has a charge")
        # Records the payment, or leaves the purchase in progress until the charge settles. A charge
        # that was refunded or disputed is not a payment to record, nor a reason to charge again.
        unless money_returned?(charge)
          Purchase::SyncStatusWithChargeProcessorService.new(purchase, require_final_charge_status: true).perform
        end
        true
      end
    end

    # The updater's charge for an upgrade has the same flag as a renewal that applied a scheduled plan
    # change. Only this worker marks a plan change applied, and only once the renewal is due.
    def renewal_try?(purchase, subscription, after:)
      return true unless purchase.is_upgrade_purchase?
      return false if after.nil?

      due_at = after.created_at + subscription.period
      purchase.created_at >= due_at && subscription.subscription_plan_changes.applied.where("updated_at >= ?", due_at).exists?
    end

    def charge_at_processor(purchase)
      charge = ChargeProcessor.get_or_search_charge(purchase)
      return if charge.nil?

      charge if money_returned?(charge) || charge.status.in?(ChargeProcessor.charge_processor_success_statuses(purchase.charge_processor_id))
    rescue ChargeProcessorOrderNotFoundError
      nil
    end

    def money_returned?(charge)
      charge.try(:refunded) || charge.try(:disputed)
    end

    # If the charge then fails, a longer period would look paid until it ends, and an Indian card
    # would have lost its mandate. Try those again on the next run instead.
    def apply_without_card?(subscription, change)
      change.recurrence == subscription.recurrence && !subscription.credit_card_to_charge&.requires_mandate?
    end

    def renewal_terms(subscription, change)
      tier = change.tier
      amount = change.perceived_price_cents
      product = subscription.link
      return [tier, change.quantity, amount] unless product.is_legacy_subscription?

      original = subscription.original_purchase
      quantity = change.quantity || original.quantity
      current = original.variant_attributes.to_a
      selected = subscription.variants_for_plan_change([tier], scheduled: true)
      # A scheduled switch does not reserve seats on the replacement version.
      if (selected - current).any? { |version| version.max_purchase_count && version.quantity_left < quantity }
        tier = nil
        selected = current
      end

      extra = quantity - original.quantity
      if extra.positive? && ((product.max_purchase_count && product.sales_count_for_inventory.to_i + extra > product.max_purchase_count) ||
          (selected & current).any? { |version| version.max_purchase_count && version.quantity_left < extra })
        # Keep the agreed price per seat when only the original seats can renew.
        amount = Rational(amount * original.quantity, quantity).round
        quantity = original.quantity
      end

      [tier, quantity, amount]
    end
end
