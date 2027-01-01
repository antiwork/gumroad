# frozen_string_literal: true

class Subscription::UpdaterService
  include CurrencyHelper

  MANDATE_PENDING_RESTART_MESSAGE = "Your bank is still confirming this card for recurring payments. You haven't been charged, and your membership hasn't restarted yet. Please try again later."
  MANDATE_PENDING_RENEWAL_MESSAGE = "Your bank is still confirming this card for recurring payments. We saved the card and haven't charged you. Your membership stays active, and automatic renewals resume once your bank confirms."
  MANDATE_PENDING_PLAN_CHANGE_MESSAGE = "Your bank is still confirming this card for recurring payments. You haven't been charged, and your plan hasn't changed. Please try again once your bank confirms."
  MANDATE_PENDING_SAVED_CARD_MESSAGE = "Your bank is still confirming your saved card for recurring payments. You haven't been charged, and nothing was changed. Your membership stays active, and automatic renewals resume once your bank confirms."
  MANDATE_PENDING_SAVED_CARD_RETRY_MESSAGE = "Your bank is still confirming your saved card for recurring payments. You haven't been charged, and nothing was changed. Please try again once your bank confirms."
  HELD_MANDATE_ENDED_MESSAGE = "We could not verify this card for recurring payments. Please use a different payment method."
  BANK_STILL_ASKING_MESSAGE = "Your last payment is still pending. If your bank asks for approval, complete that step before trying again."
  MEMBER_CONFIRMATION_MESSAGE = "Confirm this change with the link in the email that we send. Nothing changes until then."
  PRICE_TOO_LARGE_MESSAGE = "Sorry, the price entered is too large."
  # Buyer-submitted amounts, coerced to Integer in #initialize, that can end up on the new purchase's price_cents.
  PRICE_PARAMS = %i[price_range perceived_price_cents perceived_upgrade_price_cents submitted_pre_discount_price_cents].freeze

  attr_reader :subscription, :gumroad_guid, :params, :logged_in_user, :remote_ip, :manage_cookie_verified
  attr_accessor :original_purchase, :original_price, :original_price_cents, :new_purchase, :upgrade_purchase,
                :overdue_for_charge, :is_resubscribing, :is_pending_cancellation,
                :calculate_upgrade_cost_as_of, :prorated_discount_price_cents,
                :card_data_handling_mode, :card_data_handling_error, :chargeable,
                :api_notification_sent, :indian_card_mandate_pending, :had_indian_card_mandate_stop

  def initialize(subscription:, params:, logged_in_user:, gumroad_guid:, remote_ip:, manage_cookie_verified: false, member_confirms_raises: false)
    @subscription = subscription
    @member_confirms_raises = member_confirms_raises
    @manage_cookie_verified = manage_cookie_verified
    @params = params
    @logged_in_user = logged_in_user
    @gumroad_guid = gumroad_guid
    @remote_ip = remote_ip
    @api_notification_sent = false

    [:price_range, :perceived_price_cents, :perceived_upgrade_price_cents, :quantity, :submitted_pre_discount_price_cents].each do |param|
      params[param] = params[param].to_i if params[param]
    end
    if params[:once_per_cart_discount_allocation]
      params[:once_per_cart_discount_allocation] = params[:once_per_cart_discount_allocation].to_h.symbolize_keys
      params[:once_per_cart_discount_allocation][:offer_code_id] = params[:once_per_cart_discount_allocation][:offer_code_id].to_i
      params[:once_per_cart_discount_allocation][:amount_cents] = params[:once_per_cart_discount_allocation][:amount_cents].to_i
    end

    if params[:contact_info].present?
      params[:contact_info] = params[:contact_info].transform_values do |value|
        value == "" ? nil : value
      end
    end
  end

  def perform(inventory_locked: false)
    # Keep checkout and Manage under the same lock until the inventory callbacks run after commit.
    if !inventory_locked && (product.is_legacy_subscription? || restarting_call?) && !product.allow_parallel_purchases?
      inventory = Purchase::CreateService.inventory_lock_for(product)
      token = inventory.lock
      return { success: false, error_message: "Sorry, something went wrong. Please try again." } unless token
    end

    # The pending charge only becomes visible after the transaction commits.
    update_lock = SuoSemaphore.subscription_update(subscription.id)
    update_token = update_lock.lock
    return { success: false, error_message: "Your membership is still updating. Please try again shortly." } unless update_token

    error_message = validate_params
    return { success: false, error_message: } if error_message.present?
    error_message = pending_change_message
    return { success: false, error_message: } if error_message.present?

    # Store existing, pre-updated values
    self.original_purchase = subscription.original_purchase
    self.original_price = subscription.price
    self.original_price_cents = subscription.price_cents_before_plan_change(authenticated_offer_code_buyer: logged_in_user)
    self.overdue_for_charge = subscription.overdue_for_charge?
    self.is_resubscribing = !subscription.alive?(include_pending_cancellation: false)
    self.is_pending_cancellation = subscription.pending_cancellation?
    self.calculate_upgrade_cost_as_of = Time.current.end_of_day
    self.prorated_discount_price_cents = subscription.prorated_discount_price_cents(calculate_as_of: calculate_upgrade_cost_as_of)

    if is_resubscribing && product.deleted?
      return { success: false, error_message: "This product is no longer available, so this membership can't be restarted." }
    end

    # A pending cancellation is still the member's current term. Only an ended membership is a restart.
    if is_resubscribing && !is_pending_cancellation && restart_tiers.any?(&:closed_to_new_buyers?)
      return { success: false, error_message: "Sold out, please go back and pick another option." }
    end

    if is_resubscribing && subscription.cancelled_by_seller? && use_existing_card?
      return {
        success: false,
        error_message: "This membership was cancelled by the creator. To continue, please subscribe again from the product page.",
        restart_at_checkout_url: product.long_url,
      }
    end

    if is_resubscribing && subscription.is_installment_plan? && subscription.charges_completed?
      return { success: false, error_message: "This installment plan has already been completed and cannot be restarted." }
    end

    # Before anything reaches a payment processor: a raise that waits for the member saves no card either.
    unconfirmed = result_for_unconfirmed_raise if @member_confirms_raises
    return unconfirmed if unconfirmed

    result = nil
    terminated_or_scheduled_for_termination = subscription.termination_date.present?
    self.had_indian_card_mandate_stop = subscription.renewal_disabled_due_to_indian_card_mandate?
    # Resume a held mandate on the unchanged plan first, so a plan change below is checked like any active mandate.
    pre_resumed = false
    if use_existing_card? && !is_resubscribing && subscription.indian_card_mandate_held?
      pre_resumed = subscription.resume_held_indian_card_mandate!
      return { success: false, error_message: HELD_MANDATE_ENDED_MESSAGE } if subscription.indian_card_mandate_requires_reauthorization?
      # Resuming reloads the subscription, so drop the stale copy before contact edits are written to it.
      self.original_purchase = subscription.original_purchase
    end
    replacement_card = nil
    had_saved_card = false
    seller_price_changed = is_resubscribing && price_changed?
    plan_or_price_changed = !same_plan_and_price? || seller_price_changed
    original_discount = subscription.original_purchase.purchase_offer_code_discount
    discount_changed = if params[:once_per_cart_discount_allocation].present? || purchasing_power_parity_restart? || tax_inclusive_pricing_changed?
      true
    elsif params[:clear_discount]
      true
    elsif params[:offer_code].present? && original_discount.present?
      params[:offer_code] != original_discount.offer_code ||
        params[:offer_code].amount != original_discount.offer_code_amount ||
        params[:offer_code].is_percent? != original_discount.offer_code_is_percent ||
        params[:offer_code].once_per_cart? != original_discount.once_per_cart? ||
        params[:offer_code].duration_in_billing_cycles != original_discount.duration_in_billing_cycles
    else
      params[:offer_code].present?
    end
    mandate_billing_info_changed = mandate_billing_info_changed?
    saved_card = params[:account_card] || subscription.credit_card_to_charge
    check_saved_card_mandate_terms_after_update = (plan_or_price_changed || discount_changed || mandate_billing_info_changed) && use_existing_card? &&
      subscription.india_card_mandate_reliability_enabled? &&
      saved_card&.stripe_charge_processor? &&
      saved_card.requires_mandate?
    mandate_terms_before_update = if check_saved_card_mandate_terms_after_update
      subscription.indian_card_mandate_terms(
        billing_info: original_purchase.slice(:country, :state, :zip_code),
        authenticated_offer_code_buyer: logged_in_user
      )
    end
    saved_card_mandate_terms_changed = false

    begin
      ActiveRecord::Base.transaction do
        # A slow processor call can outlast the Redis lock. Check again under the database lock.
        current = Subscription.lock.find(subscription.id)
        # Recovery locks the purchase first. Read its last committed state without waiting on that lock.
        Subscription.uncached do
          pending_message = pending_change_message
          raise Subscription::UpdateFailed, pending_message if pending_message
          if current.original_purchase != original_purchase || current.price != original_price ||
             current.overdue_for_charge? != overdue_for_charge || is_resubscribing != !current.alive?(include_pending_cancellation: false)
            raise Subscription::UpdateFailed, "Your membership has changed. Refresh the page and try again."
          end
        end

        # Update subscription contact info
        if params[:contact_info].present?
          params[:contact_info][:country] = ISO3166::Country[params[:contact_info][:country]]&.common_name if params[:contact_info].key?(:country)
          original_purchase.is_updated_original_subscription_purchase = true
          original_purchase.update!(params[:contact_info])
        end

        # Update card if necessary
        if params[:account_card] || !use_existing_card?
          had_saved_card = subscription.credit_card.present?
          former_card = subscription.slice(*Subscription::RENEWAL_CARD_ATTRIBUTES)
          former_account_card_id = subscription.user&.credit_card_id
        end

        if params[:account_card]
          update_subscription_credit_card!(params[:account_card], clear_mandate_stop: true)
        elsif !use_existing_card?
          # (a) Get chargeable. Return if error
          error_message = get_chargeable
          if error_message.present?
            logger.info("SubscriptionUpdater: Error fetching chargeable for subscription #{subscription.external_id}: #{error_message}")
            raise Subscription::UpdateFailed, error_message
          end

          # (b) Create new credit card. Return if error.
          replacement_card = CreditCard.create(chargeable, card_data_handling_mode, logged_in_user)

          unless replacement_card.errors.empty?
            logger.info("SubscriptionUpdater: Error creating new credit card for subscription #{subscription.external_id}: #{replacement_card.errors.full_messages}")
            raise Subscription::UpdateFailed, replacement_card.errors.messages[:base].first
          end

          if indian_card_mandate_validation_required?(replacement_card)
            # A plan update builds its replacement purchase before mandate validation. Keep the
            # new card available for that build, but persist it only after validation succeeds.
            subscription.credit_card = replacement_card
          else
            associate_replacement_card!(replacement_card, had_saved_card:, **validate_indian_card_mandate!(replacement_card))
            replacement_card = nil
          end
        end

        update_plan!(original_discount) if !same_plan_and_price? || (is_resubscribing && discount_changed) || seller_price_changed

        if !same_plan_and_price? || overdue_for_charge
          # Validate that prices matches what the user was shown for prorated upgrade
          # price and ongoing subscription price. Skip this step if the plan is not
          # changing.
          validate_perceived_prices_match
        end

        # Checkout omits the card for free orders. Verify the new plan before reusing any saved method.
        if params[:checkout_without_payment] && (should_charge_user? || future_subscription_charge?)
          raise Subscription::UpdateFailed, "Your membership price has changed. Refresh checkout and select your payment method again."
        end

        if replacement_card.present?
          mandate_validation = validate_indian_card_mandate!(replacement_card)
          associate_replacement_card!(replacement_card, had_saved_card:, **mandate_validation)
        end

        # Do not allow a restart or renewal resume when the payment method that
        # future charges will use is no longer supported by the product creator.
        #
        # We check `Subscription#credit_card_to_charge` — the same card recurring
        # charges use (it prefers the subscription's own card over the user's
        # default card) — so a supported default card on the user can't mask an
        # unsupported card stored on the subscription itself. Subscriptions with
        # no chargeable card (e.g. free memberships) have nothing to reject, and
        # a new payment method supplied at checkout has already been validated
        # and associated with the subscription above, so it is covered here too.
        if (is_resubscribing || had_indian_card_mandate_stop) && !params[:checkout_without_payment]
          card_to_charge = subscription.credit_card_to_charge
          if card_to_charge.present? && !subscription.link.user.supports_card?(card_to_charge.as_json)
            error_message = if card_to_charge.charge_processor_id == PaypalChargeProcessor.charge_processor_id
              "There is a problem with creator's PayPal account, please try again later (your card was not charged)."
            else
              "The payment method saved on this membership is no longer supported by the creator. Please use a different payment method (your card was not charged)."
            end
            raise Subscription::UpdateFailed, error_message
          end

          validate_saved_indian_card_mandate! if use_existing_card?
        end

        # Keep the card, with renewal stopped, but neither restart nor charge until the bank confirms the mandate.
        if indian_card_mandate_pending
          log_mandate_pending_hold(subscription.stripe_mandate_id, card: "new")
          result = { success: false, error_message: mandate_pending_message }
          next
        end

        if !same_plan_and_price? || overdue_for_charge
          changes = subscription.subscription_plan_changes.alive
          replaced_change_ids = changes.not_applied.ids if should_charge_user?
          changes.update_all(deleted_at: Time.current)
        end
        drop_scheduled_plan_change! if keep_current_plan? && same_plan_and_price?

        if !apply_plan_change_immediately?
          # If not an upgrade or changing plans during trial period, roll back changes
          # made by `Subscription#update_current_plan!`
          restore_original_purchase!
          # If purchase is missing tier and user is not upgrading, associate default tier.
          if tiered_membership? && original_purchase.variant_attributes.empty?
            default_tier = product.default_tier
            original_purchase.update!(variant_attributes: [default_tier])
            if original_purchase.counts_towards_inventory? && original_purchase.quantity.to_i > 0
              BaseVariant.where(id: default_tier.id).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{original_purchase.quantity.to_i}")
            end
          end
        end

        saved_card_mandate_terms_changed = check_saved_card_mandate_terms_after_update &&
          saved_card_update_requires_reauthorization?(
            mandate_terms_before_update,
            plan_or_price_changed:,
            mandate_billing_info_changed:,
            discount_changed:,
            seller_price_changed:
          )
        if is_resubscribing
          check_restart_inventory! if subscription.deactivated? && product.is_legacy_subscription?
          raise Subscription::UpdateFailed, "Your call time has been booked by someone else, so this plan can't be restarted." if original_call&.resold?
          subscription.resubscribe! unless should_charge_user?
        end

        if saved_card_mandate_terms_changed && !should_charge_user?
          subscription.require_indian_card_mandate_reauthorization!
        end

        if (same_plan_and_price? || subscription.in_free_trial?) && !overdue_for_charge
          send_subscription_updated_api_notification if apply_plan_change_immediately?

          # return if not changing tier or price (and the user isn't resubscribing
          # or changing plan during their free trial period) - no need to update
          # these or charge the user.
          result = { success: true, success_message: }
        else
          if downgrade? && !should_charge_user?
            unless apply_plan_change_immediately?
              plan_change = record_plan_change!
              ContactingCreatorMailer.subscription_downgraded(subscription.id, plan_change.id).deliver_later(queue: "critical")
            end
            send_subscription_updated_api_notification
          end

          # Charge user if necessary
          if should_charge_user?
            result = charge_user!
            if upgrade_purchase&.in_progress?
              upgrade_purchase.replaced_plan_change_ids = replaced_change_ids if replaced_change_ids.present?
              if result[:requires_card_action]
                upgrade_purchase.membership_card_action = true
                upgrade_purchase.reauthorize_mandate_on_restart = true if is_resubscribing && saved_card_mandate_terms_changed
                if former_card && (params[:account_card] || upgrade_purchase.ask_buyer_when_bank_requires)
                  hold_replacement_card!(former_card, former_account_card_id)
                end
              else
                # The plan is already active, but a reversal before settlement can still undo it.
                upgrade_purchase.approved_membership_purchase_id = subscription.original_purchase.id
                subscription.record_restart_state(upgrade_purchase) if is_resubscribing
              end
              upgrade_purchase.save!
            end
            if is_resubscribing && result[:success]
              if result[:requires_card_action]
                subscription.update!(is_resubscription_pending_confirmation: true)
              else
                subscription.resubscribe!
              end
            end
            record_mandate_presentment_after_charge! if result[:success]
            if saved_card_mandate_terms_changed && result[:success] && !(is_resubscribing && result[:requires_card_action])
              subscription.require_indian_card_mandate_reauthorization!(notify_buyer: false)
            end
          else
            result = { success: true, success_message: }
          end
        end
      end
    rescue ActiveRecord::RecordInvalid, Subscription::UpdateFailed => e
      logger.info("SubscriptionUpdater: Error updating subscription #{subscription.external_id}: #{e.message}")
      result = { success: false, error_message: e.message }
      result[:card_refused] = true if card_refused?(replacement_card)
    end

    # The rollback undid ending the hold, so end it again outside the transaction for the reauthorization and email to commit.
    subscription.reload.resume_held_indian_card_mandate! if @held_indian_card_mandate_ended

    # Charge a membership the failed update left resumed: the scan skips unpaid ones and those whose last charge failed.
    if pre_resumed && !result[:success] && subscription.reload.overdue_for_charge?
      RecurringChargeWorker.perform_async(subscription.id)
    end

    if apply_plan_change_immediately? && !same_variants? && result[:success] && !result[:requires_card_action]
      UpdateIntegrationsOnTierChangeWorker.perform_async(subscription.id, original_purchase.id)
    end

    subscription.send_restart_notifications! if is_resubscribing && result[:success] && !result[:requires_card_action] && terminated_or_scheduled_for_termination

    # A restart that still needs card approval is logged by Purchase::ConfirmService once the buyer approves.
    subscription.log_indian_card_mandate_restart if is_resubscribing && result[:success] && !result[:requires_card_action]

    if result[:requires_card_action] && upgrade_purchase.charge_intent.is_a?(StripeChargeIntent::Unconfirmed)
      # A success webhook can arrive before the purchase transaction commits.
      AfterCommitEverywhere.after_commit { ReconcileMembershipPaymentJob.perform_in(10.seconds, upgrade_purchase.id) }
      return { success: false, error_message: Purchase::ConfirmService::PAYMENT_PENDING_MESSAGE }
    end
    result
  ensure
    update_lock.unlock(update_token) if update_token
    inventory.unlock(token) if token
  end

  def selected_plan_indian_card_mandate_terms(billing_info:)
    error_message = validate_params
    raise Subscription::UpdateFailed, error_message if error_message.present?

    self.original_purchase = subscription.original_purchase
    self.original_price = subscription.price
    self.original_price_cents = subscription.price_cents_before_plan_change(authenticated_offer_code_buyer: logged_in_user)
    self.is_resubscribing = !subscription.alive?(include_pending_cancellation: false)
    return if same_plan_and_price?

    terms_with_rate = nil
    ActiveRecord::Base.transaction do
      archive_other_unarchived_originals! if is_resubscribing
      subscription.update_current_plan!(
        new_variants: variants,
        new_price: price,
        new_quantity: params[:quantity],
        perceived_price_cents: purchase_perceived_price_cents(original_purchase.purchase_offer_code_discount),
        clear_deleted_discount: should_clear_original_discount?,
        authenticated_offer_code_buyer: logged_in_user,
        submitted_pre_discount_price_cents: params[:submitted_pre_discount_price_cents] || params[:price_range],
        skip_preparing_for_charge: true,
      )
      terms_with_rate = subscription.reload.indian_card_mandate_terms_with_rate(billing_info:, authenticated_offer_code_buyer: logged_in_user)
      raise ActiveRecord::Rollback
    end
    terms_with_rate
  ensure
    subscription.reload
  end

  private
    # Stops an update that would make the member pay more, now or at a renewal, and says what they were asked to accept.
    # The price comes from the plan change itself, which is then rolled back.
    def result_for_unconfirmed_raise
      current_terms = subscription.next_payment_terms(authenticated_offer_code_buyer: logged_in_user)
      requested = nil
      ActiveRecord::Base.transaction do
        update_plan!(original_purchase.purchase_offer_code_discount, skip_preparing_for_charge: true) if !same_plan_and_price? || (is_resubscribing && price_changed?)
        validate_perceived_prices_match if !same_plan_and_price? || overdue_for_charge
        new_terms = {
          price_cents: new_price_cents,
          regular_price_cents: subscription.regular_price_cents(authenticated_offer_code_buyer: logged_in_user),
          recurrence: new_recurrence,
        }
        if raises_payments?(current_terms, new_terms)
          requested = new_terms.merge(
            quantity: params[:quantity] || original_purchase.quantity,
            option_id: new_tier&.external_id,
            restart: is_resubscribing,
            keeps_plan: same_plan_and_price?,
          )
        end
        raise ActiveRecord::Rollback
      end
      { success: false, requires_member_confirmation: true, error_message: MEMBER_CONFIRMATION_MESSAGE, requested: } if requested
    rescue ActiveRecord::RecordInvalid, Subscription::UpdateFailed => e
      { success: false, error_message: e.message }
    ensure
      self.new_purchase = nil
      self.original_purchase = subscription.reload.original_purchase
    end

    def raises_payments?(current_terms, new_terms)
      return true if is_resubscribing || (upgrade? && should_charge_user?)
      return false if same_plan_and_price? && (subscription.scheduled_plan_change.nil? || !(overdue_for_charge || keep_current_plan?))

      # While a discount lasts, a dearer plan can cost the same as the current one.
      [:price_cents, :regular_price_cents].any? do |price|
        new_terms[price] > current_terms[price] ||
          price_per_month(new_terms[price], new_terms[:recurrence]) > price_per_month(current_terms[price], current_terms[:recurrence])
      end
    end

    def price_per_month(cents, recurrence) = cents.fdiv(BasePrice::Recurrence.number_of_months_in_recurrence(recurrence))

    def update_plan!(original_discount, **options)
      archive_other_unarchived_originals! if is_resubscribing
      self.new_purchase = subscription.update_current_plan!(
        new_variants: variants,
        new_price: price,
        new_quantity: params[:quantity],
        perceived_price_cents: purchase_perceived_price_cents(original_discount),
        offer_code: params[:offer_code],
        clear_discount: params[:clear_discount],
        clear_deleted_discount: should_clear_original_discount?,
        authenticated_offer_code_buyer: logged_in_user,
        submitted_pre_discount_price_cents: params[:submitted_pre_discount_price_cents] || params[:price_range],
        pre_discount_unit_price_cents: params[:pre_discount_unit_price_cents],
        once_per_cart_discount_allocation: params[:once_per_cart_discount_allocation],
        purchasing_power_parity_country: (params[:purchasing_power_parity_country] if purchasing_power_parity_restart?),
        tax_inclusive_pricing: params[:tax_inclusive_pricing],
        **options,
      )
      subscription.reload
    end

    def validate_params
      price_error = submitted_price_range_error
      return price_error if price_error.present?

      return version_selection_error if product.is_legacy_subscription? && params[:variants].present?

      return if !tiered_membership? || (variants.present? && price.present?)

      "Please select a valid tier and payment option."
    end

    # The submitted prices are integers the client controls, and a plan change writes them into the new
    # purchase's price_cents. A value past the 4-byte column therefore raised ActiveModel::RangeError out of
    # the INSERT and 500ed the request (Sentry GUMROAD-2BS). Reject it here, the way BasePrice::Shared does
    # for a product price, so the buyer sees a normal message instead.
    def submitted_price_range_error
      submitted = params.slice(*PRICE_PARAMS).values.compact
      return unless submitted.any? { |cents| cents > BasePrice::Shared::MAX_PRICE_CENTS }

      PRICE_TOO_LARGE_MESSAGE
    end

    def validate_perceived_prices_match
      unless new_price_cents == params[:perceived_price_cents] && amount_owed == params[:perceived_upgrade_price_cents]
        logger.info("SubscriptionUpdater: Error updating subscription - perceived prices do not match: id: #{subscription.external_id} ; new_price_cents: #{new_price_cents} ; amount_owed: #{amount_owed}")
        raise Subscription::UpdateFailed, "The price just changed! Refresh the page for the updated price."
      end
    end

    def purchase_perceived_price_cents(original_discount)
      return params[:price_range] unless pwyw? && params[:price_range].present?

      fixed_once_per_cart = if params[:offer_code].present?
        params[:offer_code].is_cents? && params[:offer_code].once_per_cart?
      else
        original_discount.present? && !original_discount.offer_code_is_percent && original_discount.once_per_cart?
      end
      return params[:price_range] unless fixed_once_per_cart

      params[:perceived_price_cents]
    end

    # A restart that owes a payment can use the regional price that checkout shows. The server works out the
    # price again, and `Subscription#update_current_plan!` checks the card's country before any charge.
    def purchasing_power_parity_restart?
      return false unless is_resubscribing && overdue_for_charge && params[:purchasing_power_parity_country].present?
      return false if subscription.has_fixed_length? || !product.purchasing_power_parity_enabled?

      country_code = Compliance::Countries.find_by_name(params[:purchasing_power_parity_country])&.alpha2
      PurchasingPowerParityService.new.get_factor(country_code, product.user) < 1
    end

    # Only a restart at checkout sends this. A restart on the Manage page keeps the rule the membership was sold under.
    def tax_inclusive_pricing_changed?
      is_resubscribing && !params[:tax_inclusive_pricing].nil? &&
        params[:tax_inclusive_pricing] != original_purchase.was_priced_tax_inclusive?
    end

    def should_clear_original_discount?
      params[:offer_code].blank? && original_purchase.offer_code&.deleted?
    end

    def new_price_cents
      new_purchase.present? ? new_purchase.displayed_price_cents : current_subscription_price_cents
    end

    def current_subscription_price_cents
      subscription.current_subscription_price_cents(authenticated_offer_code_buyer: logged_in_user)
    end

    def get_chargeable
      self.card_data_handling_mode = CardParamsHelper.get_card_data_handling_mode(params)
      self.card_data_handling_error = CardParamsHelper.check_for_errors(params)
      self.chargeable = CardParamsHelper.build_chargeable(params.merge(product_permalink: subscription.link.unique_permalink))

      # return error message if necessary
      if card_data_handling_error.present?
        logger.info("SubscriptionUpdater: Error building chargeable for subscription #{subscription.external_id}: #{card_data_handling_error.error_message} #{card_data_handling_error.card_error_code}")
        Rails.logger.error("Card data handling error at update stored card: " \
                           "#{card_data_handling_error.error_message} #{card_data_handling_error.card_error_code}")
        card_data_handling_error.is_card_error? ? PurchaseErrorCode.customer_error_message(card_data_handling_error.error_message) : "There is a temporary problem, please try again (your card was not charged)."
      elsif !chargeable.present?
        "We couldn't charge your card. Try again or use a different card."
      end
    end

    # Whether the update failed because the card was refused, so that the page can mark the card field.
    # A purchase keeps the processor's code of every failure, so only the codes of a refusal count.
    def card_refused?(replacement_card)
      return true if card_data_handling_error&.is_card_error?
      return true if replacement_card && replacement_card.errors.any? && replacement_card.error_code.blank?
      return false unless upgrade_purchase&.stripe_charge_processor?

      upgrade_purchase.stripe_error_code.to_s.start_with?("card_declined") || upgrade_purchase.formatted_error_message.present?
    end

    def validate_indian_card_mandate!(credit_card)
      return { clear_mandate_stop: true, stripe_mandate_id: nil } unless subscription.india_card_mandate_reliability_enabled?
      return { clear_mandate_stop: true, stripe_mandate_id: nil } unless credit_card.stripe_charge_processor?
      return { clear_mandate_stop: true, stripe_mandate_id: nil } unless credit_card.requires_mandate?
      return { clear_mandate_stop: true, stripe_mandate_id: nil } unless future_subscription_charge?

      merchant_account = subscription.renewal_merchant_account
      setup_intent_id = credit_card.stripe_setup_intent_id
      setup_intent = ChargeProcessor.get_setup_intent(merchant_account, setup_intent_id) if setup_intent_id.present?
      mandate_id = setup_intent&.mandate if setup_intent&.succeeded?
      mandate = ChargeProcessor.get_mandate(merchant_account, mandate_id) if mandate_id.present?
      status = mandate&.status || "missing"
      payment_method_id = credit_card.processor_payment_method_id
      customer_matches = setup_intent&.customer_id == credit_card.stripe_customer_id
      binding_matches = setup_intent&.payment_method_id == payment_method_id &&
        StripeChargeProcessor.mandate_matches_payment_method?(mandate, payment_method_id)
      terms_match = subscription.indian_card_setup_intent_terms_match?(
        setup_intent,
        billing_info: params[:contact_info],
        authenticated_offer_code_buyer: logged_in_user
      )
      # Resume ends a hold whose mandate currency is not the in-force fixing's (or, unfixed, the listing's), so never create one.
      fixing = subscription.current_later_charge_presentment
      mandate_currency = setup_intent&.card_mandate_options&.currency.to_s.downcase
      hold_resumable = if fixing.present?
        subscription.indian_card_presentment_in_force?(fixing) && mandate_currency == fixing.presentment_currency
      else
        mandate_currency == subscription.indian_card_mandate_listing_currency
      end
      pending = status == "pending" && mandate_pending_hold_allowed? && (is_resubscribing || hold_resumable)

      unless (status == "active" || pending) && customer_matches && binding_matches && terms_match
        ErrorNotifier.notify(
          "Indian card update rejected without an active e-mandate",
          subscription: subscription.external_id,
          mandate_status: status,
          is_resubscribing:,
          renewal_paused_for_mandate: had_indian_card_mandate_stop,
          new_purchase_present: new_purchase.present?,
          member_verified: member_verified?,
          customer_matches:,
          binding_matches:,
          terms_match:,
          hold_resumable:
        )
        raise Subscription::UpdateFailed, "We could not verify this card for recurring payments. Please try the card again or use a different payment method."
      end

      if pending
        self.indian_card_mandate_pending = true
        return { clear_mandate_stop: true, stripe_mandate_id: mandate.id, mandate_pending: true }
      end

      stripe_chargeable = chargeable&.get_chargeable_for(StripeChargeProcessor.charge_processor_id)
      stripe_chargeable.validated_stripe_mandate_id = mandate.id if stripe_chargeable.respond_to?(:validated_stripe_mandate_id=)
      { clear_mandate_stop: true, stripe_mandate_id: mandate.id }
    rescue ChargeProcessorError => e
      ErrorNotifier.notify(e, subscription: subscription.external_id)
      raise Subscription::UpdateFailed, "We could not verify this card for recurring payments. Please try the card again or use a different payment method."
    end

    def indian_card_mandate_validation_required?(credit_card)
      subscription.india_card_mandate_reliability_enabled? &&
        credit_card.stripe_charge_processor? &&
        credit_card.requires_mandate?
    end

    # A plain restart, or a card update on a membership whose renewals the mandate paused, can wait for the bank.
    # A plan, price or discount change is applied only with its charge, so it still needs an active mandate.
    # The hold saves the card and contact details, so only the member may hold.
    def mandate_pending_hold_allowed?
      new_purchase.nil? && member_verified? && mandate_pending_hold_applies?
    end

    def mandate_pending_hold_applies?
      (is_resubscribing || had_indian_card_mandate_stop) && subscription.india_card_mandate_pending_restart_enabled?
    end

    def mandate_pending_message(saved_card: false)
      return MANDATE_PENDING_RESTART_MESSAGE if is_resubscribing
      # A plan change rolls back with the pending card, so the renewal message would promise a change that never happens.
      return MANDATE_PENDING_PLAN_CHANGE_MESSAGE if new_purchase.present?

      return MANDATE_PENDING_RENEWAL_MESSAGE unless saved_card

      # Only a hold is rechecked in the background; any other paused membership must come back and retry.
      subscription.indian_card_mandate_held? ? MANDATE_PENDING_SAVED_CARD_MESSAGE : MANDATE_PENDING_SAVED_CARD_RETRY_MESSAGE
    end

    def log_mandate_pending_hold(mandate_id, card:)
      subscription.log_indian_card_mandate_hold_event("held", mandate_id:, path: is_resubscribing ? "restart" : "live", card:)
    end

    def member_verified?
      manage_cookie_verified || (logged_in_user.present? && logged_in_user.id == subscription.user_id)
    end

    def update_subscription_credit_card!(credit_card, clear_mandate_stop: false, stripe_mandate_id: nil, mandate_pending: false)
      subscription.credit_card = credit_card
      if clear_mandate_stop
        subscription.stripe_mandate_id = stripe_mandate_id
        subscription.renewal_disabled_due_to_indian_card_mandate = mandate_pending
        # A restart hold waits for the buyer to retry; only a live membership resumes renewals by itself.
        subscription.indian_card_mandate_hold_pending = mandate_pending && !is_resubscribing
        subscription.indian_card_mandate_requires_reauthorization = false
      end
      subscription.save!
      return if stripe_mandate_id.blank? || mandate_pending

      # The validated setup intent carried the subscription's own mandate terms, so a mandate
      # here is in the terms currency. The fixing must exist before any charge below — an
      # overdue renewal bills it, and a prorated upgrade re-fixes its own amount from it —
      # and it is recorded again after the charge so an upgrade's prorated re-fix does not
      # linger as the renewal amount.
      subscription.record_indian_card_mandate_presentment!
      @record_mandate_presentment_after_charge = true
    end

    def record_mandate_presentment_after_charge!
      return unless @record_mandate_presentment_after_charge

      @record_mandate_presentment_after_charge = false
      subscription.record_indian_card_mandate_presentment!
    end

    def associate_replacement_card!(credit_card, had_saved_card:, **mandate_validation)
      update_subscription_credit_card!(credit_card, **mandate_validation)

      if !had_saved_card && subscription.gift? && !is_resubscribing
        AfterCommitEverywhere.after_commit do
          CustomerLowPriorityMailer.subscription_giftee_added_card(subscription.id).deliver_later unless upgrade_purchase&.membership_card_awaiting_approval
        end
      end
    end

    # The new card replaces the former one in Subscription#complete_pending_plan_change!, once the bank approves.
    def hold_replacement_card!(former_card, former_account_card_id)
      # Keep the selected card's verified mandate with the charge until the bank approves it.
      upgrade_purchase.membership_mandate_awaiting_approval = subscription.stripe_mandate_id if params[:account_card] && subscription.stripe_mandate_id.present?
      subscription.update!(former_card)
      upgrade_purchase.membership_card_awaiting_approval = true
      member = subscription.user
      return unless member && upgrade_purchase.credit_card_id && upgrade_purchase.credit_card_id != former_account_card_id

      # Only undo this payment's account change. Another checkout can save a card during the bank request.
      member.with_lock do
        if member.credit_card_id == upgrade_purchase.credit_card_id
          member.update_column(:credit_card_id, former_account_card_id)
          upgrade_purchase.account_card_awaiting_approval = { "user_id" => member.id, "credit_card_id" => former_account_card_id }
        end
      end
    end

    def validate_saved_indian_card_mandate!
      return unless subscription.india_card_mandate_reliability_enabled?

      credit_card = subscription.credit_card_to_charge
      return if credit_card.nil?

      unless future_subscription_charge? && credit_card.stripe_charge_processor? && credit_card.requires_mandate?
        subscription.clear_indian_card_mandate_state!(expected_credit_card_id: credit_card.id)
        return
      end

      mandate, status, = subscription.indian_card_mandate_for(credit_card.id)
      if status == "pending" && mandate_pending_hold_applies?
        log_mandate_pending_hold(mandate&.id, card: "saved")
        raise Subscription::UpdateFailed, mandate_pending_message(saved_card: true)
      end
      unless status == "active"
        raise Subscription::UpdateFailed, "We could not verify this card for recurring payments. Please update the payment method before you restart this subscription."
      end

      if !is_resubscribing && subscription.indian_card_mandate_held?
        # Resuming checks the fixing against the plan, so never resume off a plan this update already changed.
        raise Subscription::UpdateFailed, "There is a temporary problem, please try again (your card was not charged)." if new_purchase.present?
        unless subscription.resume_held_indian_card_mandate!(mandate:, status:)
          if subscription.indian_card_mandate_requires_reauthorization?
            @held_indian_card_mandate_ended = true
            raise Subscription::UpdateFailed, HELD_MANDATE_ENDED_MESSAGE
          end
          raise Subscription::UpdateFailed, "There is a temporary problem, please try again (your card was not charged)."
        end
        return
      end

      subscription.update_renewal_for_indian_card_mandate!(
        "active",
        expected_credit_card_id: credit_card.id,
        mandate_id: mandate.id
      )
      # A restart held on a pending mandate saved the card without its price fixing. Recording the fixing during
      # the hold would size a checkout retry's reuse check off it instead of the rate stamped on the SetupIntent.
      subscription.record_indian_card_mandate_presentment! if is_resubscribing && subscription.india_card_mandate_pending_restart_enabled?
    rescue ChargeProcessorError => e
      ErrorNotifier.notify(e, subscription: subscription.external_id)
      raise Subscription::UpdateFailed, "We could not verify this card for recurring payments. Please update the payment method before you restart this subscription."
    end

    def future_subscription_charge?
      subscription.future_subscription_charge?(authenticated_offer_code_buyer: logged_in_user)
    end

    def mandate_billing_info_changed?
      submitted_info = params[:contact_info]&.slice(:country, :state, :zip_code)&.symbolize_keys
      return false if submitted_info.blank?

      stored_info = original_purchase.slice(:country, :state, :zip_code).symbolize_keys
      submitted_info[:country] = ISO3166::Country[submitted_info[:country]]&.common_name || submitted_info[:country]
      stored_info[:country] = ISO3166::Country[stored_info[:country]]&.common_name || stored_info[:country]

      submitted_info.any? { |key, value| value.presence != stored_info[key].presence }
    end

    def saved_card_update_requires_reauthorization?(previous_terms, plan_or_price_changed:, mandate_billing_info_changed:, discount_changed: false, seller_price_changed: false)
      return false unless future_subscription_charge?
      return false unless discount_changed || mandate_billing_info_changed || seller_price_changed || (plan_or_price_changed && apply_plan_change_immediately?)

      billing_info = params[:contact_info] if mandate_billing_info_changed
      subscription.indian_card_mandate_terms(
        billing_info:,
        authenticated_offer_code_buyer: logged_in_user
      ) != previous_terms
    end

    def record_plan_change!
      # A deferred change can store only one replacement version.
      changed = variants - original_purchase.variant_attributes.to_a
      if product.is_legacy_subscription? && changed.size > 1
        raise Subscription::UpdateFailed, "To change versions at renewal, select one new version at a time."
      end

      subscription.subscription_plan_changes.create!(
        tier: changed.first || new_tier,
        recurrence: price.recurrence,
        quantity: new_purchase.quantity,
        perceived_price_cents: new_price_cents,
      )
    end

    # The seller was told of the change when the buyer scheduled it, so the seller hears that it is off, too.
    def drop_scheduled_plan_change!
      plan_change = subscription.scheduled_plan_change
      return if plan_change.nil?

      plan_change.mark_deleted!
      AfterCommitEverywhere.after_commit do
        ContactingCreatorMailer.subscription_downgrade_taken_back(subscription.id).deliver_later(queue: "critical")
      end
      return unless tiered_membership?

      subscription.send_updated_notifification_webhook(
        plan_change_type: "upgrade",
        effective_as_of: subscription.end_time_of_last_paid_period,
        old_recurrence: plan_change.recurrence,
        new_recurrence: original_recurrence,
        old_tier: plan_change.tier,
        new_tier: original_purchase.tier || product.default_tier,
        old_price: plan_change.perceived_price_cents,
        new_price: original_purchase.displayed_price_cents,
        old_quantity: plan_change.quantity,
        new_quantity: original_purchase.quantity,
      )
    end

    def restore_original_purchase!
      if new_purchase.present?
        license = new_purchase.license
        license.update!(purchase_id: original_purchase.id) if license.present?
        email_infos = new_purchase.email_infos
        email_infos.each { |email| email.update!(purchase_id: original_purchase.id) }

        Comment.where(purchase: new_purchase).update_all(purchase_id: original_purchase.id)

        new_purchase.url_redirect.destroy! if new_purchase.url_redirect.present?
        new_purchase.events.destroy_all
        new_purchase.destroy!
        Rails.logger.info("Destroyed purchase #{new_purchase.id}")
      end
      original_purchase.update_flag!(:is_archived_original_subscription_purchase, false, true)
      @other_archived_originals&.each { _1.update_flag!(:is_archived_original_subscription_purchase, false, true) }
      subscription.last_payment_option.update!(price: original_price)
    end

    # `update_current_plan!` archives only the original it read. Any other unarchived original would still be
    # resolvable as `Subscription#original_purchase` after the restart, setting the charge floor and renewal price.
    def archive_other_unarchived_originals!
      @other_archived_originals = subscription.purchases.is_original_subscription_purchase
                                              .not_is_archived_original_subscription_purchase
                                              .where.not(id: original_purchase.id).to_a
      @other_archived_originals.each { _1.update_flag!(:is_archived_original_subscription_purchase, true, true) }
      reindex_original_flags_after_commit(@other_archived_originals.map(&:id))
    end

    # `update_flag!` skips callbacks, so mirror the purchase's own flags reindex. The worker reads the
    # committed row, which also covers a deferred restart that unarchived these again.
    def reindex_original_flags_after_commit(purchase_ids)
      return if purchase_ids.empty?

      AfterCommitEverywhere.after_commit do
        purchase_ids.each do |id|
          options = { "record_id" => id, "class_name" => "Purchase", "fields" => Purchase::ATTRIBUTE_TO_SEARCH_FIELDS["flags"] }
          ElasticsearchIndexerWorker.perform_in(4.seconds, "update", options)
          ElasticsearchIndexerWorker.perform_in(3.minutes, "update", options)
        end
      end
    end

    def charge_user!
      subscription.record_listed_currency_presentment! if params[:charge_shown_in] == :listed_currency
      purchase_params = {
        browser_guid: gumroad_guid,
        perceived_price_cents: amount_owed,
        prorated_discount_price_cents:,
        is_upgrade_purchase: upgrade?,
        # The manage page shows dollars. Checkout can show the buyer's currency.
        charge_shown_in: params[:charge_shown_in] || :usd,
        previous_original_purchase_id: original_purchase.id,
        is_membership_restart: is_resubscribing,
      }

      unless use_existing_card?
        purchase_params.merge!(
          card_data_handling_mode:,
          card_data_handling_error:,
          chargeable:,
        )
      end

      # When a SetupIntent already completed SCA (e.g. multi-seller cart checkout),
      # force off_session: true so the charge references the prior authentication
      # and Stripe doesn't prompt for SCA again.
      setup_intent_authenticated = params[:stripe_setup_intent_id].present?
      saved_payment_method = subscription.credit_card_to_charge

      if !setup_intent_authenticated && saved_payment_method&.requires_mandate?
        purchase_params.merge!(setup_future_charges: true)
      end

      # A saved UPI authorization is renewal-only. Buyer-present updates must not reuse its
      # full-period INR fixing in place of the prorated amount currently shown.
      mandate_payment_method = saved_payment_method&.requires_mandate? || saved_payment_method&.recurring_upi?
      off_session = setup_intent_authenticated || !mandate_payment_method

      # The first try stays off-session, so a card whose bank asks nothing pays in one step.
      # Some banks ask again at the payment, also for a card they have just approved in a SetupIntent.
      if !mandate_payment_method && card_action_enabled?
        purchase_params[:ask_buyer_when_bank_requires] = true
      end

      self.upgrade_purchase = subscription.charge!(
        override_params: purchase_params,
        from_failed_charge_email: ActiveModel::Type::Boolean.new.cast(params[:declined]),
        off_session:,
        authenticated_offer_code_buyer: logged_in_user,
      )

      error_message = upgrade_purchase.errors.full_messages.first || upgrade_purchase.error_code

      if error_message.nil? && (upgrade_purchase.successful? || upgrade_purchase.test_successful?)
        send_subscription_updated_api_notification
        subscription.original_purchase.schedule_workflows_for_variants(excluded_variants: original_purchase.variant_attributes) unless same_variants?
        {
          success: true,
          next: logged_in_user && Rails.application.routes.url_helpers.library_purchase_url(upgrade_purchase.external_id, host: "#{PROTOCOL}://#{DOMAIN}"),
          success_message:,
        }
      elsif error_message.nil? && upgrade_purchase.pending_buyer_presentment_settlement?
        # The card was charged but Stripe settlement data is pending;
        # FinalizeBuyerPresentmentPurchaseJob finalizes the purchase. The plan change is
        # already applied, so report success — but without a content link the buyer
        # cannot use yet.
        send_subscription_updated_api_notification
        subscription.original_purchase.schedule_workflows_for_variants(excluded_variants: original_purchase.variant_attributes) unless same_variants?
        {
          success: true,
          success_message:,
        }
      elsif upgrade_purchase.in_progress? && upgrade_purchase.waiting_for_card_confirmation?
        if new_purchase
          subscription.hold_plan_access!(upgrade_purchase, new_purchase, original_purchase, paid_price: original_price)
        elsif is_resubscribing && subscription.deactivated?
          upgrade_purchase.update!(pending_membership_purchase_id: original_purchase.id)
          original_purchase.is_pending_replacement = true
          original_purchase.save!(validate: false)
        end
        {
          success: true,
          requires_card_action: true,
          client_secret: upgrade_purchase.charge_intent.client_secret,
          purchase: {
            id: upgrade_purchase.secure_external_id(scope: "confirm", expires_at: 1.hour.from_now),
            stripe_connect_account_id: upgrade_purchase.merchant_account.is_a_stripe_connect_account? ? upgrade_purchase.merchant_account.charge_processor_merchant_id : nil
          }
        }
      else
        logger.info("SubscriptionUpdater: Error charging user for subscription #{subscription.external_id}: #{error_message}")
        error_message = PurchaseErrorCode::MEMBERSHIP_BANK_DID_NOT_APPROVE_MESSAGE if upgrade_purchase.stripe_error_code.in?(PurchaseErrorCode::BANK_DID_NOT_APPROVE_ERROR_CODES)
        raise Subscription::UpdateFailed, error_message
      end
    end

    def send_subscription_updated_api_notification
      return if api_notification_sent
      return unless tiered_membership?
      return if same_plan_and_price?
      unless new_purchase.present?
        ErrorNotifier.notify("SubscriptionUpdater: new_purchase missing when sending API notification")
        return
      end

      self.api_notification_sent = true
      subscription.send_updated_notifification_webhook(
        plan_change_type: downgrade? ? "downgrade" : "upgrade",
        effective_as_of: (downgrade? && !apply_plan_change_immediately?) ? subscription.end_time_of_last_paid_period : new_purchase.created_at,
        old_recurrence: original_recurrence,
        new_recurrence: price.recurrence,
        old_tier: original_purchase.tier || product.default_tier,
        new_tier:,
        old_price: original_purchase.displayed_price_cents,
        new_price: new_purchase.displayed_price_cents,
        old_quantity: original_purchase.quantity,
        new_quantity: new_purchase.quantity,
      )
    end

    def product
      @product ||= subscription.link
    end

    def variants
      @variants ||= (params[:variants] || []).map do |id|
        product.base_variants.find_by_external_id(id.is_a?(BaseVariant) ? id.external_id : id)
      end.compact
    end

    def version_selection_error
      unavailable = "This version isn't available. Choose another version."
      return unavailable unless variants.size == params[:variants].size
      current = subscription.original_purchase.variant_attributes
      return if variants.map(&:id).sort == current.map(&:id).sort
      return unavailable unless variants.all?(Variant)

      categories = variants.map(&:variant_category_id)
      existing = current.map(&:variant_category_id)
      if categories.one?
        unless existing.empty? || existing.include?(categories.first)
          return unavailable unless subscription.deactivated? && subscription.overdue_for_charge? && product.option_records.include?(variants.first)
        end
      elsif categories.uniq.size != categories.size
        return "Choose one version per category."
      elsif categories.sort != existing.sort
        return unavailable
      end

      quantity = params[:quantity] || subscription.original_purchase.quantity
      (variants - current).each do |version|
        return unavailable unless version.variant_category&.alive? && version.available?
        if quantity > 1 && version.max_purchase_count && version.quantity_left < quantity
          return "This version doesn't have enough seats. Choose fewer seats or another version."
        end
      end
      nil
    end

    def check_restart_inventory!
      # A lapse frees the seats. A deferred change restores the old purchase until renewal.
      purchase = new_purchase&.persisted? ? new_purchase : original_purchase
      product_full = product.max_purchase_count && product.sales_count_for_inventory.to_i + purchase.quantity > product.max_purchase_count
      version_full = purchase.variant_attributes.any? { |version| version.max_purchase_count && version.quantity_left < purchase.quantity }
      raise Subscription::UpdateFailed, "Sold out, please go back and pick another option." if product_full || version_full
    end

    def original_call
      subscription.original_purchase&.call
    end

    def restarting_call?
      original_call.present? && !subscription.alive?(include_pending_cancellation: false)
    end

    def restart_tiers
      variants.presence || subscription.original_purchase.variant_attributes
    end

    def new_tier
      variants.first
    end

    def price
      @price ||= product.prices.is_buy.find_by_external_id(params[:price_id])
    end

    def original_recurrence
      original_price.recurrence
    end

    def new_recurrence = price&.recurrence || original_recurrence

    def keep_current_plan? = ActiveModel::Type::Boolean.new.cast(params[:keep_current_plan])

    def card_action_enabled?
      Feature.active?(:membership_card_action, product.user)
    end

    # A reversal can still restore the old plan until settlement finishes.
    def pending_change_message
      purchase = subscription.purchases.in_progress.find { _1.previous_original_purchase_id.present? }
      return unless purchase
      return BANK_STILL_ASKING_MESSAGE unless purchase.pending_processor_settlement?

      "Your last payment is still processing. Wait for it to finish before changing your membership again."
    end

    def should_charge_user?
      amount_owed > 0
    end

    def use_existing_card?
      ActiveModel::Type::Boolean.new.cast(params[:use_existing_card])
    end

    def amount_owed
      return new_price_cents if overdue_for_charge || new_plan_is_free?
      return 0 if subscription.in_free_trial? || !upgrade?

      [new_price_cents - prorated_discount_price_cents, min_price_for(product.price_currency_type)].max
    end

    def downgrade?
      !same_plan_and_price? && original_price_cents > new_price_cents
    end

    def upgrade?
      !(downgrade? || same_plan_and_price?)
    end

    def same_plan_and_price?
      same_plan? && (!pwyw? || same_pwyw_price?) && same_quantity?
    end

    def same_plan?
      same_variants? && same_recurrence?
    end

    def apply_plan_change_immediately?
      subscription.in_free_trial? || should_charge_user? || new_plan_is_free?
    end

    def same_variants?
      variant_ids = subscription.variants_for_plan_change(variants).map(&:id)
      if tiered_membership? && original_purchase.variant_attributes.empty?
        # Handle older subscriptions whose original purchases don't have tiers associated.
        # We should allow these to update to the default tier without being charged.
        variant_ids == [product.default_tier.id]
      else
        variant_ids.sort == original_purchase.variant_attributes.to_a.map(&:id).sort
      end
    end

    def same_recurrence?
      !price.present? || original_recurrence == price.recurrence
    end

    def same_quantity?
      original_purchase.quantity == params[:quantity]
    end

    def pwyw?
      variants.any? { |v| v.customizable_price? }
    end

    def price_changed?
      !pwyw? && subscription.changed_tier_price_cents(authenticated_offer_code_buyer: logged_in_user).present?
    end

    def same_pwyw_price?
      pwyw? && original_price_cents == params[:perceived_price_cents]
    end

    def tiered_membership?
      subscription.link.is_tiered_membership
    end

    def new_plan_is_free?
      new_price_cents == 0
    end

    def success_message
      if is_resubscribing
        "#{subscription_entity.capitalize} restarted"
      elsif downgrade? && !apply_plan_change_immediately?
        "Your #{subscription_entity} will be updated at the end of your current billing cycle."
      else
        "Your #{subscription_entity} has been updated."
      end
    end

    def subscription_entity
      subscription.is_installment_plan ? "installment plan" : "membership"
    end
end
