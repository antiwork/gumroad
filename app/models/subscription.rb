# frozen_string_literal: true

class Subscription < ApplicationRecord
  class DoubleChargeAttemptError < GumroadRuntimeError
    def initialize(subscription_id, purchase_id)
      super("Attempted to double charge subscription: #{subscription_id}, while purchase #{purchase_id} was in progress")
    end
  end

  class UpdateFailed < StandardError; end

  has_paper_trail
  include ExternalId
  include SecureExternalId
  include CurrencyHelper
  include FlagShihTzu
  include Subscription::PingNotification
  include Purchase::Searchable::SubscriptionCallbacks
  include AfterCommitEverywhere
  # Memberships AND installment plans are both Subscriptions internally, so this one include
  # covers two of the four product types in gumroad-private#1322.
  include HasLaterChargePresentments
  extend Restartable

  # time allowed after card declined for buyer to have a successful charge before ending the subscription
  ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE = 5.days
  # time before subscription fails to send reminder about card declined
  CHARGE_DECLINED_REMINDER_EMAIL = 2.days
  # most retries of a soft-declined renewal, after the first failed attempt
  MAX_SOFT_DECLINE_RETRIES = 4
  # time before free trial expires to send reminder email
  FREE_TRIAL_EXPIRING_REMINDER_EMAIL = 2.days
  # time to access membership manage page after requesting magic link
  TOKEN_VALIDITY = 24.hours
  MANAGE_SESSIONS_FEATURE = :membership_manage_sessions
  MANAGE_SESSION_VALIDITY = 1.hour
  ALLOWED_TIME_BEFORE_SENDING_REPEATED_CANCELLATION_EMAIL_TO_CREATOR = 7.days

  CARD_ATTRIBUTES = %i[charge_processor_id merchant_account_id stripe_fingerprint card_type card_visual card_country card_expiry_month card_expiry_year credit_card_zipcode].freeze
  # The card that renewals use, and the state of its Indian mandate.
  RENEWAL_CARD_ATTRIBUTES = %i[credit_card_id stripe_mandate_id renewal_disabled_due_to_indian_card_mandate indian_card_mandate_hold_pending indian_card_mandate_requires_reauthorization].freeze

  AutoRenewalDiscount = Struct.new(:offer_code, :offer_code_amount, :offer_code_is_percent, keyword_init: true) do
    def resolved_percent
      offer_code_amount if offer_code_is_percent
    end
  end
  private_constant :AutoRenewalDiscount

  AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED = Object.new
  INDIA_CARD_MANDATE_PENDING_RESTART_FEATURE = :india_card_mandate_pending_restart
  INDIAN_CARD_MANDATE_REFUSAL_LIMIT = 3
  private_constant :AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED

  module ResubscriptionReason
    PAYMENT_ISSUE_RESOLVED = "payment_issue_resolved"
  end

  has_flags 1 => :is_test_subscription,
            2 => :cancelled_by_buyer,
            3 => :cancelled_by_admin,
            4 => :DEPRECATED_flat_fee_applicable,
            5 => :is_resubscription_pending_confirmation,
            6 => :mor_fee_applicable,
            7 => :is_installment_plan,
            8 => :renewal_disabled_due_to_indian_card_mandate,
            9 => :indian_card_mandate_requires_reauthorization,
            10 => :vat_exempt_territory,
            11 => :indian_card_mandate_hold_pending,
            12 => :is_transferred,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  belongs_to :link, optional: true
  belongs_to :user, optional: true
  belongs_to :seller, class_name: "User"
  belongs_to :credit_card, optional: true
  belongs_to :last_payment_option, class_name: "PaymentOption", optional: true

  has_many :purchases
  has_one :original_purchase, -> { is_original_subscription_purchase.not_is_archived_original_subscription_purchase }, class_name: "Purchase"
  has_one :true_original_purchase, -> { is_original_subscription_purchase.order(:id) }, class_name: "Purchase"
  has_one :last_successful_purchase, -> { successful.order(created_at: :desc) }, class_name: "Purchase"
  has_many :url_redirects
  has_many :payment_options
  has_many :subscription_plan_changes
  has_one :latest_plan_change, -> { alive.order(created_at: :desc) }, class_name: "SubscriptionPlanChange"
  has_one :latest_applicable_plan_change, -> { alive.currently_applicable.order(created_at: :desc) }, class_name: "SubscriptionPlanChange"
  has_one :offer_code, through: :original_purchase
  has_many :subscription_events

  before_validation :assign_seller, on: :create

  validate :must_have_payment_option
  validate :installment_plans_cannot_be_cancelled_by_buyer

  before_create :enable_mor_fee
  before_save :end_indian_card_mandate_hold, unless: :indian_card_mandate_held?
  after_create :update_last_payment_option
  after_save :create_interruption_event, if: -> { deactivated_at_previously_changed? }
  after_create :create_interruption_event, if: -> { deactivated_at.present? } # needed in addition to the `after_save`. See https://github.com/gumroad/web/pull/26305#discussion_r1336425626
  after_save :sync_inventory_counter_caches_for_purchases, if: -> { saved_change_to_deactivated_at? }
  after_update :cancel_pending_membership_changes, if: -> { (saved_change_to_deactivated_at? && deactivated?) || saved_change_to_cancelled_at?(from: nil) }
  after_commit :send_ended_notification_webhook, if: Proc.new { |subscription|
    subscription.deactivated_at.present? &&
      subscription.deactivated_at_previously_changed? &&
      subscription.deactivated_at_previous_change.first.nil?
  }
  after_commit :update_original_purchase_audience_member_details, if: :cancelled_at_previously_changed?

  attr_writer :price

  # An active subscription is one that should be delivered content to and counted towards customer count. Subscriptions that are pending cancellation
  # are active subscriptions.
  scope :active, lambda {
    where("subscriptions.flags & ? = 0 and failed_at is null and ended_at is null and (cancelled_at is null or cancelled_at > ?)",
          flag_mapping["flags"][:is_test_subscription], Time.current)
  }
  scope :active_without_pending_cancel, -> {
    where("subscriptions.flags & ? = 0 and failed_at is null and ended_at is null and cancelled_at is null",
          flag_mapping["flags"][:is_test_subscription])
  }

  delegate :custom_fields, to: :original_purchase, allow_nil: true
  delegate :original_offer_code, to: :original_purchase, allow_nil: true

  def as_json(*)
    json = {
      id: external_id,
      email:,
      product_id: link.external_id,
      product_name: link.name,
      user_id: user.try(:external_id),
      user_email: user.try(:email),
      purchase_ids: purchases_for_sales_api_ids,
      created_at:,
      user_requested_cancellation_at:,
      charge_occurrence_count:,
      quantity: original_purchase&.quantity,
      recurrence:,
      cancelled_at:,
      ended_at:,
      failed_at:,
      free_trial_ends_at:,
      status:
    }

    json[:license_key] = license_key if license_key.present?

    json
  end

  # An alive subscription is always an active subscription. However, since there are 3 states to a subscription (active, pending cancellation, and
  # ended), there are few instances where we want pending cancellation subscriptions to not be considered alive and in those instances, the caller
  # sets include_pending_cancellation as false and those subscriptions will not be considered alive. This is named different from active to avoid confusion.
  def alive?(include_pending_cancellation: true)
    return false if failed_at.present? || ended_at.present?
    return true if cancelled_at.nil?

    include_pending_cancellation && cancelled_at.future?
  end

  def alive_at?(time)
    start_time = true_original_purchase.created_at
    end_time = next_event_at(:deactivated, start_time) || deactivated_at

    while start_time do
      return true if end_time.nil? && time > start_time
      return true if end_time.present? && time >= start_time && time <= end_time

      start_time = next_event_at(:restarted, end_time)
      end_time = next_event_at(:deactivated, start_time) || deactivated_at
    end

    false
  end

  def grant_access_to_product?
    if is_installment_plan?
      !cancelled_or_failed?
    else
      alive? || !link.block_access_after_membership_cancellation
    end
  end

  def license_key
    @_license_key ||= original_purchase.license_key
  end

  def credit_card_to_charge
    return if is_test_subscription?

    if credit_card.present?
      credit_card
    elsif user.present?
      user.credit_card
    end
  end

  def installments
    # do not include workflow installments as that is gathered separately for the library view since it depends on date of purchase and workflow timeline
    installments = link.installments.not_workflow_installment.alive.published.where("published_at >= ?", created_at)
    installments = installments.where("published_at <= ?", cancelled_at) if cancelled_at.present?
    installments = installments.where("published_at <= ?", failed_at) if failed_at.present?

    # The buyer's library should include the last installment that was published before they subscribed
    last_installment_before_subscription_began = nil
    if link.should_include_last_post
      last_installment_before_subscription_began =
        link.installments.alive.published.where("published_at < ?", created_at).order("published_at DESC").first
    end
    last_installment_before_subscription_began ? installments.to_a.unshift(last_installment_before_subscription_began) : installments
  end

  def email
    user&.form_email.presence || (gift? ? true_original_purchase.giftee_email : original_purchase.email)
  end

  def emails
    {
      subscription: email,
      purchase: gift? ? true_original_purchase.giftee_email : original_purchase.email,
      user: user&.email,
    }
  end

  def price
    payment_option = last_payment_option || fetch_last_payment_option
    payment_option.price
  end

  def current_subscription_price_cents(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    return original_purchase.minimum_paid_price_cents if is_installment_plan

    if reuse_original_discount_on_next_charge?
      return original_purchase.displayed_price_cents
    end

    pre_discount = renewal_pre_discount_total_cents
    auto = auto_renewal_offer_code(authenticated_offer_code_buyer:)
    return pre_discount unless auto

    auto_renewal_discounted_total_cents(auto, pre_discount)
  end

  # The price the next charge will bill. Differs from current_subscription_price_cents only for an
  # ownership-duration tiered code, whose tier is read as of the charge date instead of today.
  def next_charge_price_cents(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED, as_of: nil, restart_price: nil)
    if is_installment_plan || reuse_original_discount_on_next_charge?
      return original_purchase.minimum_paid_price_cents if restart_price
      return current_subscription_price_cents(authenticated_offer_code_buyer:)
    end

    as_of = [as_of || (renews_at if persisted?), Time.current].compact.max
    pre_discount = restart_price || renewal_pre_discount_total_cents
    buyer = authenticated_offer_code_buyer.equal?(AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED) ? user : authenticated_offer_code_buyer
    # A trial restart copies today's code to the new purchase before the renewal checks its minimum.
    retained = auto_renewal_offer_code(authenticated_offer_code_buyer:) if restart_price
    return auto_renewal_discounted_total_cents(retained, pre_discount) if retained && !retained.offer_code.tiered?

    auto = compute_auto_renewal_offer_code(buyer, as_of:, pre_discount:, retained_code: retained&.offer_code)
    return pre_discount unless auto

    auto_renewal_discounted_total_cents(auto, pre_discount)
  end

  # For a renewal after a limited code has run out. An existing-customer code can still apply to it.
  def price_cents_after_limited_discount(pre_discount, as_of:)
    auto = compute_auto_renewal_offer_code(user, as_of:, pre_discount:, limited_discount_ended: true)
    auto ? auto_renewal_discounted_total_cents(auto, pre_discount) : pre_discount
  end

  def renewal_pre_discount_total_cents
    return cached_tiered_pwyw_renewal_pre_discount_total_cents if cached_tiered_pwyw_renewal_pre_discount_total_cents.present?

    original_purchase.displayed_price_cents_before_offer_code(include_deleted: true) || original_purchase.displayed_price_cents
  end

  # What a payment costs once a limited code has ended, or a tiered code has reached its last tier.
  # A membership with a fixed length can make its last payment before that.
  def regular_price_cents(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    payments_after_next = remaining_charges_count - 1 if has_fixed_length?
    limited = !is_installment_plan && original_purchase.purchase_offer_code_discount&.duration_in_billing_cycles.present?
    code_ends = limited && !(payments_after_next && discount_applies_to_next_charge?(charges_before: payments_after_next))
    return renewal_pre_discount_total_cents if code_ends && reuse_original_discount_on_next_charge?

    price_cents = current_subscription_price_cents(authenticated_offer_code_buyer:)
    last_payment_at = payments_after_next ? [renews_at, Time.current].max + payments_after_next * period : 100.years.from_now
    [price_cents, next_charge_price_cents(authenticated_offer_code_buyer:, as_of: last_payment_at)].max
  end

  # True only when the subscription renews at $0 for good: the next charge is free and the
  # discount that makes it free has no end. A limited-duration code charges the pre-discount
  # price once its cycles run out, so its receipt keeps the payment section.
  def renews_free?
    return false if current_subscription_price_cents.positive?
    return true if renewal_pre_discount_total_cents.zero?

    reuse_original_discount_on_next_charge? && original_purchase.purchase_offer_code_discount&.duration_in_billing_cycles.blank?
  end

  def auto_renewal_offer_code(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    unless authenticated_offer_code_buyer.equal?(AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
      return compute_auto_renewal_offer_code(authenticated_offer_code_buyer)
    end

    return @_auto_renewal_offer_code if instance_variable_defined?(:@_auto_renewal_offer_code)

    @_auto_renewal_offer_code = compute_auto_renewal_offer_code(user)
  end

  def reload(*)
    remove_instance_variable(:@_auto_renewal_offer_code) if instance_variable_defined?(:@_auto_renewal_offer_code)
    super
  end

  def current_plan_displayed_price_cents(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    # For PWYW subscriptions, show tier minimum price if tier price is less than
    # current subscription price. Otherwise, show current subscription price.
    current_price_cents = current_subscription_price_cents(authenticated_offer_code_buyer:)
    if tier&.customizable_price? && tier_price.present? && tier_price.price_cents <= current_price_cents
      tier_price.price_cents
    else
      original_purchase.displayed_price_cents_before_offer_code || original_purchase.displayed_price_cents
    end
  end

  # What a plan change is compared with. Once a limited-duration code ends, a pay-what-you-want member renews above
  # their discounted first payment, so comparing with that payment would charge them today for keeping or lowering it.
  def price_cents_before_plan_change(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    price_cents = original_purchase.displayed_price_cents
    return price_cents unless tier&.customizable_price? && original_purchase.purchase_offer_code_discount&.duration_in_billing_cycles.present?

    [price_cents, current_subscription_price_cents(authenticated_offer_code_buyer:)].max
  end

  def update_last_payment_option
    self.last_payment_option = fetch_last_payment_option
    save! if persisted?
  end

  def build_purchase(override_params: {}, from_failed_charge_email: false, authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    perceived_price_cents = override_params.delete(:perceived_price_cents)
    perceived_price_cents ||= current_subscription_price_cents(authenticated_offer_code_buyer:)
    is_upgrade_purchase = override_params.delete(:is_upgrade_purchase)

    purchase_params = { price_range: perceived_price_cents / (link.single_unit_currency? ? 1 : 100.0),
                        perceived_price_cents:,
                        email:,
                        full_name: original_purchase.full_name,
                        street_address: original_purchase.street_address,
                        country: original_purchase.country,
                        state: original_purchase.state,
                        zip_code: original_purchase.zip_code,
                        city: original_purchase.city,
                        ip_address: original_purchase.ip_address,
                        ip_state: original_purchase.ip_state,
                        ip_country: original_purchase.ip_country,
                        browser_guid: original_purchase.browser_guid,
                        variant_attributes: original_purchase.variant_attributes,
                        subscription: self,
                        referrer: original_purchase.referrer,
                        quantity: original_purchase.quantity,
                        was_product_recommended: original_purchase.was_product_recommended,
                        is_installment_payment: original_purchase.is_installment_payment }
    purchase_params.merge!(override_params)
    # `ip_country`/`ip_state` are derived from `ip_address`, so a caller supplying a live IP must not
    # leave the original purchase's derivations standing beside it — sanctions screening would read
    # them as the subscriber's present location.
    if override_params[:ip_address].present?
      purchase_params[:ip_country] = override_params[:ip_country]
      purchase_params[:ip_state] = override_params[:ip_state]
    end
    purchase = Purchase.new(purchase_params)
    # Without a live IP the fields above describe where the buyer was when they subscribed, which is
    # not a location signal sanctions screening may act on.
    purchase.ip_location_inherited = override_params[:ip_address].blank?
    purchase.variant_attributes = original_purchase.variant_attributes
    purchase.is_printed_edition_purchase = original_purchase.is_printed_edition_purchase?
    unless authenticated_offer_code_buyer.equal?(AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
      purchase.authenticated_offer_code_buyer = authenticated_offer_code_buyer
    end

    reuse_original_discount = reuse_original_discount_on_next_charge?
    if reuse_original_discount && original_purchase.purchase_offer_code_discount.present?
      original_discount = original_purchase.purchase_offer_code_discount
      purchase.offer_code = original_purchase.offer_code
      purchase.build_purchase_offer_code_discount(
        offer_code: original_discount.offer_code,
        offer_code_amount: original_discount.offer_code_amount,
        offer_code_is_percent: original_discount.offer_code_is_percent,
        once_per_cart: original_discount.once_per_cart,
        once_per_cart_allocation_id: original_discount.once_per_cart_allocation_id,
        pre_discount_minimum_price_cents: original_discount.pre_discount_minimum_price_cents,
        pre_discount_displayed_price_cents: original_discount.pre_discount_displayed_price_cents,
        duration_in_months: original_discount.duration_in_months
      )
    elsif reuse_original_discount && original_purchase.offer_code.present?
      purchase.offer_code = original_purchase.offer_code
    elsif (auto = auto_renewal_offer_code(authenticated_offer_code_buyer:))
      pre_discount = original_purchase.minimum_paid_price_cents_per_unit_before_discount
      purchase.offer_code = auto.offer_code
      if auto.offer_code_amount.positive?
        once_per_cart = auto.offer_code.is_cents? && auto.offer_code.once_per_cart?
        purchase.build_purchase_offer_code_discount(
          offer_code: auto.offer_code,
          offer_code_amount: auto.offer_code_amount,
          offer_code_is_percent: auto.offer_code_is_percent,
          once_per_cart:,
          pre_discount_minimum_price_cents: pre_discount,
          pre_discount_displayed_price_cents: once_per_cart ? renewal_pre_discount_total_cents : nil,
          duration_in_months: nil
        )
      end
    end

    purchase.purchaser = user
    purchase.link = link
    purchase.seller = original_purchase.seller
    purchase.credit_card_zipcode = original_purchase.credit_card_zipcode
    if !from_failed_charge_email
      if credit_card_id.present?
        purchase.credit_card_id = credit_card_id
      elsif purchase.purchaser.present? && purchase.purchaser_card_supported?
        purchase.credit_card_id = purchase.purchaser.credit_card_id
      end
    end
    purchase.affiliate = original_purchase.affiliate if original_purchase.affiliate&.eligible_for_credit_on_renewal?(product: link)
    purchase.inherit_direct_affiliate_from(original_purchase, eligible: ->(direct_affiliate) { direct_affiliate.eligible_for_credit_on_renewal?(product: link) })
    purchase.is_upgrade_purchase = is_upgrade_purchase if is_upgrade_purchase
    set_vat_id_for_purchase(purchase)
    purchase
  end

  def process_purchase!(purchase, from_failed_charge_email = false, off_session: true)
    purchase.ensure_completion do
      purchase.process!(off_session:)
      error_messages = purchase.errors.messages.dup
      if purchase.errors.present? || purchase.error_code.present? || purchase.stripe_error_code.present?
        mandate_status = purchase.indian_card_mandate_error_status
        if mandate_status.present?
          update_renewal_for_indian_card_mandate!(
            mandate_status,
            expected_credit_card_id: purchase.credit_card_id,
            notify_buyer: mandate_status.in?(%w[inactive missing]) && !from_failed_charge_email
          )
        elsif !from_failed_charge_email
          if purchase.has_payment_network_error?
            # The money may have moved, so never follow a daily retry with this one. Booked inside a
            # scheduled renewal it has the running job's arguments, and the job's lock drops it.
            schedule_charge(1.hour.from_now) if earlier_renewal_failures(purchase).none?
          else
            if purchase.error_code == PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
              # Sanctions screening rejects the renewal in a `before_create` validation, so no charge
              # is ever attempted. The card emails would both be false and unactionable; the address
              # on the subscription is the only screened signal the subscriber can change.
              CustomerLowPriorityMailer.subscription_charge_blocked_location(id).deliver_later(queue: "low")
            elsif purchase.has_payment_error?
              # Once per missed renewal.
              if earlier_renewal_failures(purchase).none?(&:has_retryable_payment_error?)
                CustomerLowPriorityMailer.subscription_card_declined(id).deliver_later(queue: "low")
                ChargeDeclinedReminderWorker.perform_in(ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE - CHARGE_DECLINED_REMINDER_EMAIL, id)
              end
            else
              CustomerLowPriorityMailer.subscription_charge_failed(id).deliver_later(queue: "low")
            end
            schedule_soft_decline_retry(purchase) if purchase.has_retryable_payment_error?
          end
        end

        # Product policy keeps access active until the buyer replaces the card.
        unless mandate_status.present?
          # schedule for termination 5 days after subscription is overdue for a charge
          UnsubscribeAndFailWorker.perform_in(terminate_by > (Time.current + 1.minute) ? terminate_by : 1.minute, id)
        end
        purchase.mark_failed!
      elsif purchase.pending_buyer_presentment_settlement?
        # FinalizeBuyerPresentmentPurchaseJob completes the renewal once Stripe settles it.
        nil
      elsif purchase.in_progress? && purchase.pending_stripe_intent?
        # For recurring charges on Indian cards, the charge goes into processing state for 26 hours.
        # We'll receive a webhook once the charge succeeds/fails, and we'll transition the purchase
        # to terminal (successful/failed) state when we receive that webhook.
        # Check back later to see if the purchase has been completed. If not, transition to a failed state.
        FailAbandonedPurchaseWorker.perform_in(ChargeProcessor::TIME_TO_COMPLETE_SCA, purchase.id)
      else
        handle_purchase_success(purchase)
      end

      purchase.save!
      error_messages.each do |key, messages|
        messages.each do |message|
          purchase.errors.add(key, message)
        end
      end
      purchase
    end
  end

  # Keep the paid plan current for every reader until the bank confirms the change.
  def hold_plan_access!(charge, plan, paid_plan, paid_price:)
    charge.update!(pending_membership_purchase_id: plan.id)
    # Both versions need seats, but the product and any shared versions count the member only once.
    paid_ids = paid_plan.variant_attribute_ids
    requested_ids = plan.variant_attribute_ids
    reserve = deactivated? || plan.quantity > paid_plan.quantity || (requested_ids - paid_ids).any?
    if reserve && !deactivated?
      plan.pending_inventory_overlap = { "seats" => [plan.quantity, paid_plan.quantity].min, "variants" => requested_ids & paid_ids }
    end
    plan.update!(price:, is_archived_original_subscription_purchase: true, is_access_revoked: true, is_pending_replacement: reserve)
    plan.url_redirect&.destroy!
    paid_plan.price ||= paid_price
    paid_plan.is_archived_original_subscription_purchase = false
    paid_plan.save!(validate: false)
    last_payment_option.update!(price: paid_price)
    move_membership_records(plan, paid_plan)
    reload_original_purchase
  end

  def record_restart_state(charge)
    if deactivated?
      charge.reactivated_membership = true
    elsif cancelled_at.present?
      charge.replaced_membership_cancellation = slice(:cancelled_at, :user_requested_cancellation_at, :cancelled_by_buyer, :cancelled_by_admin)
    end
  end

  def complete_pending_restart!(charge)
    return unless is_resubscription_pending_confirmation?

    with_lock do
      next unless is_resubscription_pending_confirmation?

      record_restart_state(charge)
      resubscribe! unless alive?(include_pending_cancellation: false)
      update!(is_resubscription_pending_confirmation: false)
      require_indian_card_mandate_reauthorization!(notify_buyer: false) if charge.reauthorize_mandate_on_restart
      send_restart_notifications!
      log_indian_card_mandate_restart
    end
  end

  def restore_membership_cancellation!(cancellation)
    with_lock do
      next unless alive?(include_pending_cancellation: false)

      assign_attributes(cancellation.slice("cancelled_at", "user_requested_cancellation_at", "cancelled_by_buyer", "cancelled_by_admin"))
      cancelled_at.future? ? save! : deactivate!
      send_cancelled_notification_webhook
    end
  end

  def release_pending_plan!(charge)
    plan = purchases.is_pending_replacement.lock.find_by(id: charge.pending_membership_purchase_id)
    return unless plan

    plan.is_pending_replacement = false
    plan.pending_inventory_overlap = nil
    plan.save!(validate: false)
  end

  def complete_pending_plan_change!(charge)
    return unless charge.previous_original_purchase_id.present?
    return if charge.approved_membership_purchase_id || charge.membership_change_canceled_before_approval

    transaction do
      if charge.membership_card_action
        lock!
        # A cancellation can reach Stripe after the bank has already taken the payment.
        if (deactivated? || !alive?(include_pending_cancellation: false)) && !is_resubscription_pending_confirmation?
          release_pending_plan!(charge)
          subscription_plan_changes.not_applied.where(id: charge.replaced_plan_change_ids).update_all(deleted_at: nil) if charge.replaced_plan_change_ids.present?
          charge.update!(membership_change_canceled_before_approval: true, is_access_revoked: true, pending_membership_purchase_id: nil)
          next
        end
        replace_card_after_approval!(charge) if charge.membership_card_awaiting_approval
      end

      unless charge.pending_membership_purchase_id
        complete_pending_restart!(charge)
        charge.update!(approved_membership_purchase_id: original_purchase.id) if charge.membership_card_action
        next
      end

      plan = purchases.is_pending_replacement.or(purchases.is_archived_original_subscription_purchase).lock.find_by(id: charge.pending_membership_purchase_id)
      return unless plan

      paid_plan = purchases.find(charge.previous_original_purchase_id)
      if plan != paid_plan
        paid_plan.is_archived_original_subscription_purchase = true
        paid_plan.save!(validate: false)
        plan.is_archived_original_subscription_purchase = false
        plan.is_access_revoked = false
        plan.save!(validate: false)
        last_payment_option.update!(price: plan.price)
        reload_original_purchase
        plan.create_url_redirect!
        move_membership_records(paid_plan, plan)
      end

      # The restart must see the reservation so it does not count the same seat twice.
      complete_pending_restart!(charge)
      plan.is_pending_replacement = false
      plan.pending_inventory_overlap = nil
      plan.save!(validate: false)
      charge.approved_membership_purchase_id = plan.id
      charge.pending_membership_purchase_id = nil
      charge.save!(validate: false)
      if plan != paid_plan
        plan.schedule_workflows_for_variants(excluded_variants: paid_plan.variant_attributes)
        send_membership_plan_change_webhook(paid_plan, plan, upgrade: charge.is_upgrade_purchase?, effective_as_of: Time.current)
      end
      after_commit { UpdateIntegrationsOnTierChangeWorker.perform_async(id, paid_plan.id) }
    end
  end

  def handle_purchase_success(purchase, succeeded_at: nil)
    complete_pending_plan_change!(purchase)
    if purchase.membership_card_action && purchase.is_an_async_off_session_charge_in_india? && Time.current > purchase.created_at + 1.hour
      succeeded_at ||= purchase.created_at
    end
    purchase.succeeded_at = succeeded_at if succeeded_at.present?
    if purchase.membership_change_canceled_before_approval
      # Commit the payment only after Sidekiq accepts the refund. A retry sees the saved cancellation.
      purchase.transaction(requires_new: true) do
        next if purchase.update_balance_and_mark_successful! == false

        raise "Could not queue the membership refund" unless RefundCanceledMembershipChangeJob.perform_in(10.seconds, purchase.id)
      end
      return
    end

    finished_elsewhere = purchase.update_balance_and_mark_successful! == false
    original_purchase.update!(should_exclude_product_review: false) if original_purchase.should_exclude_product_review?
    self.stripe_mandate_id = nil if credit_card_id != purchase.credit_card_id
    self.credit_card_id = purchase.credit_card_id
    self.renewal_disabled_due_to_indian_card_mandate = false unless indian_card_mandate_requires_reauthorization?
    save!
    return if finished_elsewhere && Event.exists?(purchase_id: purchase.id, purchase_state: purchase.purchase_state)

    create_purchase_event(purchase)
    if purchase.was_product_recommended
      recommendation_type = original_purchase.recommended_purchase_info.try(:recommendation_type)
      original_link = original_purchase.recommended_purchase_info.try(:recommended_by_link)
      RecommendedPurchaseInfo.create!(purchase:,
                                      recommended_link: link,
                                      recommended_by_link: original_link,
                                      recommendation_type:,
                                      is_recurring_purchase: true,
                                      discover_fee_per_thousand: original_purchase.discover_fee_per_thousand)
    end
  end

  def handle_purchase_failure(purchase)
    mandate_status = purchase.indian_card_mandate_error_status
    if mandate_status.present?
      update_renewal_for_indian_card_mandate!(
        mandate_status,
        expected_credit_card_id: purchase.credit_card_id,
        notify_buyer: mandate_status.in?(%w[inactive missing])
      )
    else
      CustomerLowPriorityMailer.subscription_card_declined(id).deliver_later(queue: "low")
      ChargeDeclinedReminderWorker.perform_in(ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE - CHARGE_DECLINED_REMINDER_EMAIL, id)
      # schedule for termination 5 days after subscription is overdue for a charge
      UnsubscribeAndFailWorker.perform_in(terminate_by > (Time.current + 1.minute) ? terminate_by : 1.minute, id)
    end
    purchase.mark_failed!
  end

  def update_renewal_for_indian_card_mandate!(status, expected_credit_card_id: nil, expected_registration_purchase_id: nil, mandate_id: nil, clear_reauthorization: false, notify_buyer: false, notify_buyer_if_already_disabled: false)
    return unless india_card_mandate_reliability_enabled?

    completed_reauthorization = false
    with_lock do
      return if expected_credit_card_id.present? && credit_card_to_charge&.id != expected_credit_card_id
      return if expected_registration_purchase_id.present? && indian_card_mandate_source_purchase(expected_credit_card_id)&.id != expected_registration_purchase_id

      if status == "active"
        return if indian_card_mandate_requires_reauthorization? && !clear_reauthorization

        self.stripe_mandate_id = mandate_id if mandate_id.present?
        self.renewal_disabled_due_to_indian_card_mandate = false
        if clear_reauthorization && indian_card_mandate_requires_reauthorization?
          self.indian_card_mandate_requires_reauthorization = false
          completed_reauthorization = true
        end
        notify_buyer = false
      else
        return unless status.in?(%w[inactive missing pending])
        return unless alive?(include_pending_cancellation: false)

        if status != "pending" && indian_card_mandate_held?
          # The hold told the buyer renewals resume once the bank confirms, so they must hear that they won't.
          notify_buyer = true
          self.indian_card_mandate_hold_pending = false
        else
          notify_buyer &&= !renewal_disabled_due_to_indian_card_mandate? || notify_buyer_if_already_disabled
        end
        self.renewal_disabled_due_to_indian_card_mandate = true
      end
      save! if changed?
      # Inside the lock: committing cleared flags without the fixing would let a concurrent
      # scan observe a recovered subscription with no stored amount and pause it again.
      record_indian_card_mandate_presentment! if completed_reauthorization
    end

    if notify_buyer
      after_commit do
        CustomerLowPriorityMailer.subscription_indian_card_mandate_invalid(id).deliver_later(queue: "low")
      end
    end
  end

  def require_indian_card_mandate_reauthorization!(notify_buyer: true, clear_existing_mandate: false, notify_buyer_if_already_disabled: false)
    return unless india_card_mandate_reliability_enabled?

    should_notify_buyer = false
    with_lock do
      card = credit_card_to_charge
      return unless card&.stripe_charge_processor? && card.requires_mandate?
      return unless alive?(include_pending_cancellation: false)

      should_notify_buyer = notify_buyer &&
        (!renewal_disabled_due_to_indian_card_mandate? ||
          (notify_buyer_if_already_disabled && !indian_card_mandate_requires_reauthorization?))
      self.stripe_mandate_id = nil if clear_existing_mandate
      self.renewal_disabled_due_to_indian_card_mandate = true
      self.indian_card_mandate_requires_reauthorization = true
      save!
    end

    if should_notify_buyer
      after_commit do
        CustomerLowPriorityMailer.subscription_indian_card_mandate_invalid(id).deliver_later(queue: "low")
      end
    end
  end

  # Stripe can report a mandate active and still refuse every renewal on it (a mandate registered in another
  # currency than the renewal's, for one). Each refusal pauses renewals again and emails the buyer, so the
  # retries end here and the buyer is asked for a new mandate. The limit leaves room for a mandate that was
  # only pending when the first attempts ran.
  def end_refused_indian_card_mandate!
    return false unless renewal_disabled_due_to_indian_card_mandate? && stripe_mandate_id.present?
    return false if indian_card_mandate_requires_reauthorization? || indian_card_mandate_held?

    card_id = credit_card_to_charge&.id
    return false if card_id.nil?

    refusals = purchases.failed
                        .where(credit_card_id: card_id, stripe_error_code: "payment_intent_mandate_invalid")
                        .where("created_at >= ?", end_time_of_last_paid_period || created_at)
                        .count
    return false if refusals < INDIAN_CARD_MANDATE_REFUSAL_LIMIT

    ErrorNotifier.notify("Stripe keeps refusing an Indian card mandate it reports as usable", subscription: external_id, mandate_id: stripe_mandate_id, refusals:)
    # The buyer was emailed at each refusal, so this sends nothing more.
    require_indian_card_mandate_reauthorization!(clear_existing_mandate: true)
    indian_card_mandate_requires_reauthorization?
  end

  def restore_indian_card_mandate_after_failed_reauthorization!(expected_credit_card_id: nil)
    return unless india_card_mandate_reliability_enabled?

    save! if changed?
    notify_buyer = false
    with_lock do
      card = credit_card_to_charge
      if expected_credit_card_id.present? && card&.id != expected_credit_card_id
        self.stripe_mandate_id = nil
        if card&.stripe_charge_processor? && card.requires_mandate?
          notify_buyer = !renewal_disabled_due_to_indian_card_mandate?
          self.renewal_disabled_due_to_indian_card_mandate = true
          self.indian_card_mandate_requires_reauthorization = true
        else
          self.renewal_disabled_due_to_indian_card_mandate = false
          self.indian_card_mandate_requires_reauthorization = false
        end
      else
        return unless indian_card_mandate_requires_reauthorization?

        self.renewal_disabled_due_to_indian_card_mandate = false
        self.indian_card_mandate_requires_reauthorization = false
      end
      save!
    end

    if notify_buyer
      after_commit do
        CustomerLowPriorityMailer.subscription_indian_card_mandate_invalid(id).deliver_later(queue: "low")
      end
    end
  end

  def clear_indian_card_mandate_state!(expected_credit_card_id:)
    save! if changed?
    with_lock do
      return unless credit_card_to_charge&.id == expected_credit_card_id

      self.stripe_mandate_id = nil
      self.renewal_disabled_due_to_indian_card_mandate = false
      self.indian_card_mandate_requires_reauthorization = false
      save! if changed?
    end
  end

  def india_card_mandate_reliability_enabled?
    merchant_account = renewal_merchant_account
    Feature.active?(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller) &&
      !original_purchase&.is_multi_buy? &&
      !original_purchase&.order&.purchases&.many? &&
      merchant_account.present? && !StripeIntentChargeRouting.direct_charge_account?(merchant_account)
  end

  def india_card_mandate_pending_restart_enabled?
    india_card_mandate_reliability_enabled? && Feature.active?(INDIA_CARD_MANDATE_PENDING_RESTART_FEATURE, seller)
  end

  # Pairs with `indian_card_mandate.pending_restart.held` to measure whether held buyers come back.
  def log_indian_card_mandate_restart
    return unless stripe_mandate_id.present? && india_card_mandate_pending_restart_enabled?

    log_indian_card_mandate_hold_event("restarted")
  end

  # A live membership whose new card is saved while the bank confirms its mandate, with renewals still paused.
  def indian_card_mandate_held?
    indian_card_mandate_hold_pending? &&
      renewal_disabled_due_to_indian_card_mandate? &&
      !indian_card_mandate_requires_reauthorization? &&
      stripe_mandate_id.present?
  end

  # True only when renewals resumed. An outdated fixing, or a mandate outside the in-force fixing's currency (or,
  # unfixed, the listing currency), ends the hold for good; an INR listing records its fixing before resuming.
  def resume_held_indian_card_mandate!(mandate: nil, status: nil)
    return false unless indian_card_mandate_held?

    card = credit_card_to_charge
    return false if card.nil?

    mandate, status, = indian_card_mandate_for(card.id) if status.nil?
    unless status == "active"
      update_renewal_for_indian_card_mandate!(status, expected_credit_card_id: card.id, mandate_id: mandate&.id)
      return false
    end

    presentment_attributes = nil
    fixing = current_later_charge_presentment
    # An outdated fixing ends the hold under the lock below, whatever the SetupIntent or currency support.
    unless fixing.present? && !indian_card_presentment_in_force?(fixing)
      currency = fixing&.presentment_currency || indian_card_mandate_listing_currency
      unless held_indian_card_setup_intent_matches?(card, mandate, currency)
        ErrorNotifier.notify("Held Indian card mandate does not match its setup intent", subscription: external_id, mandate_id: mandate.id)
        # The SetupIntent never changes, so retrying cannot help: ask the buyer for a new mandate instead.
        transaction do
          lock!
          if held_indian_card_mandate_unchanged?(card, mandate)
            require_indian_card_mandate_reauthorization!(clear_existing_mandate: true, notify_buyer_if_already_disabled: true)
          end
        end
        return false
      end

      if fixing.present?
        unless indian_card_renewal_presentment_supported?(currency)
          ErrorNotifier.notify("Held Indian card mandate cannot bill its price fixing yet", subscription: external_id, mandate_id: mandate.id)
          return false
        end
      elsif currency == Currency::INR
        # The recovery currency can be briefly unavailable (e.g. a settlement mismatch marker), so wait it out.
        if indian_card_recovery_presentment_currency != currency
          ErrorNotifier.notify("Held Indian card mandate cannot record its INR fixing yet", subscription: external_id, mandate_id: mandate.id)
          return false
        end
        presentment_attributes = indian_card_recovery_presentment_attributes(currency)
        if presentment_attributes.nil?
          ErrorNotifier.notify("Held Indian card mandate has no price fixing to record", subscription: external_id, mandate_id: mandate.id)
          return false
        end
      end
    end

    resumed = false
    outdated = false
    transaction do
      lock!
      next unless held_indian_card_mandate_unchanged?(card, mandate)

      fixing = current_later_charge_presentment
      if fixing.nil?
        later_charge_presentments.create!(**presentment_attributes, effective_from: Time.current) if presentment_attributes.present?
      elsif !indian_card_presentment_in_force?(fixing)
        # The mandate was approved off recovery terms, not this row, and a fixing is never superseded.
        outdated = true
        require_indian_card_mandate_reauthorization!(clear_existing_mandate: true, notify_buyer_if_already_disabled: true)
        next
      elsif fixing.presentment_currency != currency
        # A fixing in another currency appeared after the SetupIntent check; the next run checks against it.
        next
      end
      update_renewal_for_indian_card_mandate!("active", expected_credit_card_id: card.id, mandate_id: mandate.id)
      resumed = !renewal_disabled_due_to_indian_card_mandate?
    end
    ErrorNotifier.notify("Held Indian card mandate has an outdated price fixing", subscription: external_id, mandate_id: mandate.id) if outdated
    resumed
  rescue ChargeProcessorError, ActiveRecord::RecordInvalid => e
    ErrorNotifier.notify(e, subscription: external_id)
    false
  end

  def log_indian_card_mandate_hold_event(event, mandate_id: stripe_mandate_id, **fields)
    details = fields.map { |key, value| " #{key}=#{value}" }.join
    Rails.logger.info("indian_card_mandate.pending_restart.#{event} subscription_id=#{id} mandate_id=#{mandate_id}#{details}")
  end

  # The card a restart stored while its e-mandate was still pending. Handing it back when the buyer enters the
  # same card again stops each retry from creating another SetupIntent and mandate, and lets the retry restart
  # once the bank confirms.
  def reusable_pending_indian_card(billing_info: nil, authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    return unless india_card_mandate_pending_restart_enabled?
    return unless renewal_disabled_due_to_indian_card_mandate? && stripe_mandate_id.present?
    # The stored mandate was sized before the seller's price change, so the restart needs a new one.
    return if restart_tier_price_cents.present?

    card = credit_card
    setup_intent_id = card&.stripe_setup_intent_id
    return if setup_intent_id.blank?

    _mandate, status, = indian_card_mandate_for(card.id)
    return unless status.in?(%w[pending active])

    setup_intent = ChargeProcessor.get_setup_intent(renewal_merchant_account, setup_intent_id)
    return unless setup_intent&.succeeded? &&
      setup_intent.mandate == stripe_mandate_id &&
      setup_intent.customer_id == card.stripe_customer_id &&
      setup_intent.payment_method_id == card.processor_payment_method_id &&
      indian_card_setup_intent_terms_match?(setup_intent, billing_info:, authenticated_offer_code_buyer:)

    card
  end

  def indian_card_setup_intent_terms_match?(setup_intent, billing_info: nil, authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    return false unless setup_intent&.usage == "off_session"
    return false unless setup_intent.metadata[:gumroad_subscription_id] == external_id

    mandate_options = setup_intent.card_mandate_options
    return false if mandate_options.blank?

    # Recompute the terms with the rate stamped when the setup intent was created, so a
    # cached-rate refresh between setup and this validation cannot reject the mandate the
    # buyer just approved. The stamp is server-authored metadata; a missing or unusable
    # value falls back to the live rate (intents created before the stamp existed).
    fixed_rate = BigDecimal(setup_intent.metadata[:gumroad_mandate_rate].to_s, exception: false)
    fixed_rate = nil unless fixed_rate&.positive?
    expected_terms = indian_card_mandate_terms(billing_info:, authenticated_offer_code_buyer:, fixed_rate:)
    return false if expected_terms.blank?

    mandate_options.amount_type == "maximum" &&
      mandate_options.amount.to_i == expected_terms[:amount] &&
      mandate_options.currency.to_s.downcase == expected_terms[:currency] &&
      StripeChargeProcessor.indian_card_mandate_reference_for_subscription?(mandate_options.reference, external_id) &&
      mandate_options.interval == expected_terms[:interval] &&
      mandate_options.interval_count == expected_terms[:interval_count] &&
      Array(mandate_options.supported_types).include?("india")
  end

  def indian_card_mandate_terms(
    billing_info: nil,
    authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED,
    fixed_rate: nil,
    renewal_price_cents: nil
  )
    purchase = original_purchase
    return if purchase.nil?

    price_override = renewal_price_cents.present?
    renewal_price_cents ||= indian_card_mandate_renewal_price_cents(authenticated_offer_code_buyer:)
    presentment = current_later_charge_presentment
    presentment_in_force = if presentment.nil?
      false
    elsif price_override
      # The restart replaces the original purchase before the updater re-checks the fixing, so hold it against the
      # restart price: a cross-currency row against its canonical value, a listed-currency row against its listed price too.
      displayed_currency = (purchase[:displayed_price_currency_type].presence || link.price_currency_type).to_s.downcase
      presentment.canonical_price_cents == indian_card_mandate_price_cents(purchase, renewal_price_cents, fixed_rate:, price_override:) &&
        (presentment.presentment_currency != displayed_currency || presentment.presentment_price_cents == renewal_price_cents)
    else
      indian_card_presentment_in_force?(presentment, purchase, renewal_price_cents:)
    end
    presentment_matches = presentment_in_force &&
      indian_card_renewal_presentment_supported?(presentment.presentment_currency)
    recovery_currency = indian_card_recovery_presentment_currency unless presentment_matches
    price_cap_rate = if presentment_matches
      purchase.rate_converted_to_usd.presence
    elsif recovery_currency.present?
      fixed_rate
    end
    price_cap_cents = indian_card_mandate_price_cents(
      purchase,
      renewal_price_cents,
      fixed_rate: price_cap_rate,
      price_override:
    )
    # update_current_plan! gives the re-priced purchase the original purchase's VAT ID when the
    # subscription has none, and that purchase then stores it on the subscription.
    buyer_vat_id = price_override ? business_vat_id.presence || purchase.purchase_sales_tax_info&.business_vat_id : business_vat_id
    canonical_cap_cents = if billing_info.present?
      indian_card_mandate_amount_for_billing_info(purchase, billing_info, price_cap_cents, buyer_vat_id:)
    elsif price_override
      # The purchase's stored total is the old price; re-derive tax on the restart price.
      # A free-trial re-check sizes from the reloaded purchase, which has no VAT ID in memory.
      indian_card_mandate_amount_for_billing_info(purchase, purchase.slice(:country, :state, :zip_code), price_cap_cents,
                                                  buyer_vat_id: (buyer_vat_id unless purchase.is_free_trial_purchase?))
    else
      purchase.mandate_maximum_amount_cents(fixed_rate: (fixed_rate if recovery_currency.present?))
    end
    canonical_cap_cents = price_cap_cents if canonical_cap_cents.zero?
    return unless canonical_cap_cents.positive?

    amount = canonical_cap_cents
    currency = Currency::USD
    price_rate = nil
    if presentment_matches
      currency = presentment.presentment_currency
      price_rate = presentment.signup_currency_units_per_usd
    elsif recovery_currency.present?
      # Stripe will not register an India recurring e-mandate in USD for many Indian issuers
      # (gp#1410), so a listed-INR membership with no stored fixing must still collect its
      # replacement mandate in rupees, sized at today's rate.
      currency = recovery_currency
      price_rate = fixed_rate || get_rate(currency)
    end
    if price_rate.present?
      variable_cap_cents = [canonical_cap_cents - price_cap_cents, 0].max
      if recovery_currency.present? && billing_info.blank? && !price_override
        # The canonical cap keeps signup-rate dollars while the recovery price cap uses the
        # current rate; FX drift between the two bases must not consume the tax/shipping
        # headroom. Floor the variable part at the cap's own non-price part — the same
        # pre-discount price basis mandate_maximum_amount_cents scaled, at the same rate.
        # A restart override's canonical cap is already on today's basis; this floor would add
        # phantom headroom that the post-restart exact-amount validation rejects.
        price_basis_cents = if purchase.is_free_trial_purchase?
          price_cap_cents
        else
          indian_card_mandate_price_cents(purchase, renewal_price_cents, fixed_rate: purchase.rate_converted_to_usd.presence)
        end
        extras_cents = [canonical_cap_cents - price_basis_cents, 0].max
        if extras_cents.positive? && price_basis_cents.positive? && price_cap_cents.positive?
          # Scale the signup-basis extras to the pinned price basis so today's tax converts
          # to today's rupees. Future FX drift stays uncovered, as on every fixed cap.
          extras_cents = Rational(extras_cents * price_cap_cents, price_basis_cents).ceil
        end
        variable_cap_cents = [variable_cap_cents, extras_cents].max
      end
      price_part_cents = indian_card_presentment_cents(price_cap_cents, price_rate, currency)
      if recovery_currency.present?
        # The listed price converts to rounded USD cents and back, which can land a few
        # paise below the exact amount the recovered fixing will bill; a cap below the
        # fixed renewal amount guarantees a decline. Floor at the exact listed price.
        listed_price_floor_cents = price_override ? 0 : purchase.mandate_maximum_displayed_price_cents.to_i
        listed_price_floor_cents = renewal_price_cents.to_i if listed_price_floor_cents.zero?
        price_part_cents = [price_part_cents, listed_price_floor_cents].max
      end
      amount = price_part_cents +
        indian_card_presentment_cents(variable_cap_cents, fixed_rate || get_rate(currency), currency)
    end

    interval, interval_count = StripeChargeProcessor.indian_card_mandate_interval(recurrence)
    { amount:, currency:, interval:, interval_count: }
  end

  # Terms plus the conversion rate they were sized with. The caller stores the rate beside
  # the mandate it creates (SetupIntent metadata) and validates with it later: the cached
  # rate refreshes hourly, and a refresh between setup and validation must not reject the
  # mandate the buyer just approved.
  def indian_card_mandate_terms_with_rate(
    billing_info: nil,
    authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED,
    renewal_price_cents: nil
  )
    2.times do
      terms = indian_card_mandate_terms(billing_info:, authenticated_offer_code_buyer:, renewal_price_cents:)
      return [terms, nil] if terms.blank? || terms[:currency] == Currency::USD

      rate = get_rate(terms[:currency])
      pinned = indian_card_mandate_terms(billing_info:, authenticated_offer_code_buyer:, fixed_rate: rate, renewal_price_cents:)
      # A concurrent re-fixing can flip the terms currency between the two reads; the rate
      # must belong to the currency it prices, so retry, then give up on pinning.
      return [pinned, rate] if pinned.present? && pinned[:currency] == terms[:currency]
    end

    [indian_card_mandate_terms(billing_info:, authenticated_offer_code_buyer:, renewal_price_cents:), nil]
  end

  def changed_tier_price_cents(authenticated_offer_code_buyer:)
    price = tier_price&.price_cents
    return if price.nil? || current_subscription_price_cents(authenticated_offer_code_buyer:) / original_purchase.quantity == price

    price * original_purchase.quantity
  end

  # What restarting this ended membership will re-price it to: the tier's current price, when the
  # seller changed it since purchase. Nil when the restart keeps the honored price.
  def restart_tier_price_cents
    return if alive?(include_pending_cancellation: false) || is_installment_plan
    return if tier&.customizable_price?
    # A discount changes the re-priced renewal total, so only the undiscounted restart has a known price.
    return if original_purchase&.purchase_offer_code_discount.present? || auto_renewal_offer_code.present?

    quantity = original_purchase&.quantity.to_i
    tier_price_cents = tier_price&.price_cents
    return if quantity < 1 || tier_price_cents.blank?

    new_price_cents = tier_price_cents * quantity
    new_price_cents if new_price_cents != current_subscription_price_cents
  end

  def future_subscription_charge?(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    return false if charges_completed?
    return true if current_subscription_price_cents(authenticated_offer_code_buyer:).positive?
    # An ownership-tiered code can make this period free while the next charge is paid.
    return true if next_charge_price_cents.positive?

    discount = original_purchase&.purchase_offer_code_discount
    discount&.duration_in_billing_cycles.present? && renewal_pre_discount_total_cents.positive?
  end

  # The renewal price a mandate must cover. An ownership-tiered code can make this period free while the next charge is
  # paid; sizing at today's $0 would register no mandate. A positive current price keeps today's sizing unchanged.
  def indian_card_mandate_renewal_price_cents(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    current_price_cents = current_subscription_price_cents(authenticated_offer_code_buyer:)
    current_price_cents.positive? ? current_price_cents : next_charge_price_cents
  end

  def indian_card_mandate_price_cents(purchase, renewal_price_cents, fixed_rate: nil, price_override: false)
    if purchase.installment_plan_relisted_in_another_currency?
      return get_usd_cents(link.price_currency_type, renewal_price_cents, rate: fixed_rate)
    end

    displayed_price_cents = price_override ? renewal_price_cents : purchase.mandate_maximum_displayed_price_cents
    displayed_price_cents = renewal_price_cents if displayed_price_cents.zero?
    displayed_currency = purchase[:displayed_price_currency_type].presence || link.price_currency_type
    get_usd_cents(displayed_currency, displayed_price_cents, rate: fixed_rate)
  end

  def indian_card_mandate_amount_for_billing_info(purchase, billing_info, price_cents, buyer_vat_id: business_vat_id)
    purchase.indian_card_mandate_amount_for_billing_info(
      billing_info,
      price_cents,
      buyer_vat_id:
    )
  end

  def indian_card_presentment_cents(canonical_cents, currency_units_per_usd, currency)
    amount = BigDecimal(canonical_cents.to_s) * BigDecimal(currency_units_per_usd.to_s)
    amount /= 100 if is_currency_type_single_unit?(currency)
    amount.ceil
  end

  # Whether mandate terms are sized off this fixing, leaving out the transient renewal-currency support check.
  def indian_card_presentment_in_force?(presentment, purchase = original_purchase, renewal_price_cents: nil)
    return false if purchase.nil?

    canonical_price_cents = LaterChargePresentment.canonical_price_cents_for(purchase)
    canonical_price_cents = renewal_price_cents || current_subscription_price_cents if canonical_price_cents.zero?
    presentment.canonical_price_cents == canonical_price_cents && indian_card_presentment_price_current?(presentment, purchase)
  end

  # A listed-currency fixing is only current while its fixed price equals the plan's listed
  # price: a plan change can move the price while the canonical USD value coincidentally
  # stays equal (price and rate moving together), and a mandate approved off that row would
  # authorize the old amount. Cross-currency (quote-lane) fixings have no listed price to
  # compare and keep the canonical-only match.
  def indian_card_presentment_price_current?(presentment, purchase)
    displayed_currency = (purchase[:displayed_price_currency_type].presence || link.price_currency_type).to_s.downcase
    if displayed_currency == presentment.presentment_currency
      # Every price the current plan can legitimately fix: the signup price, this cycle's
      # discounted price, and the post-discount full price (a renewal re-fixes to it when a
      # limited-duration discount ends). A plan change moves all of them away.
      plan_price_candidates = [
        purchase.displayed_price_cents.to_i,
        current_subscription_price_cents.to_i,
        renewal_pre_discount_total_cents.to_i,
      ].select(&:positive?)
      return true if plan_price_candidates.empty?

      plan_price_candidates.include?(presentment.presentment_price_cents)
    else
      # A cross-currency (quote-lane) row carries no listed price to compare; it is current
      # only while renewals still bill the signup price it was fixed from. After a
      # limited-duration discount ends, a mandate approved off the row would be sized and
      # denominated for terms the renewal no longer uses. Free signups fixed their row from
      # renewal terms, so they have no signup price to hold against it.
      signup_price_cents = purchase.displayed_price_cents.to_i
      return true unless signup_price_cents.positive?

      current_subscription_price_cents.to_i == signup_price_cents
    end
  end

  # The gp#1410 recovery shape: only a membership whose renewals can re-fix in rupees
  # (product and original purchase both listed in INR) may fall back to INR mandate terms —
  # a mandate the renewal lane cannot bill would strand the subscription after reauth.
  def indian_card_recovery_presentment_currency
    return unless india_card_mandate_reliability_enabled?

    return if original_purchase.nil?

    currency = Currency::INR
    return unless indian_card_mandate_listing_currency == currency
    return unless indian_card_renewal_presentment_supported?(currency)

    currency
  end

  # The currency a held mandate's SetupIntent was approved in. Unlike the recovery currency, it never changes.
  def indian_card_mandate_listing_currency
    displayed_currency = original_purchase&.[](:displayed_price_currency_type).presence || link.price_currency_type
    if link.price_currency_type.to_s.downcase == Currency::INR && displayed_currency.to_s.downcase == Currency::INR
      Currency::INR
    else
      Currency::USD
    end
  end

  # The renewal lane refuses to invent a buyer-currency amount without a stored row, so a
  # completed INR reauthorization must record the listed-INR fixing — otherwise the first
  # renewal after a successful reauthorization pauses the subscription again.
  def record_indian_card_mandate_presentment!
    currency = indian_card_recovery_presentment_currency
    return if currency.blank?

    attributes = indian_card_recovery_presentment_attributes(currency)
    return if attributes.nil?

    purchase = original_purchase
    presentment_price_cents = attributes[:presentment_price_cents]
    with_lock do
      current = current_later_charge_presentment
      if current.present?
        # A same-currency fixing at the plan's current price stays authoritative: FX
        # re-fixing keeps the price and only moves the canonical value, which the renewal
        # lane re-fixes itself. At any other price the mandate was approved off recovery
        # terms, so the row must be superseded even when its canonical value matches.
        return if current.presentment_currency == currency &&
                  current.presentment_price_cents == presentment_price_cents
        # Keep a cross-currency row exactly when indian_card_mandate_terms would bill it —
        # the mandate was then approved in that row's currency, not in the recovery
        # currency. Same predicate set as presentment_matches.
        return if current.presentment_currency != currency &&
                  current.canonical_price_cents == LaterChargePresentment.canonical_price_cents_for(purchase) &&
                  indian_card_renewal_presentment_supported?(current.presentment_currency) &&
                  indian_card_presentment_price_current?(current, purchase)
      end

      later_charge_presentments.create!(**attributes, effective_from: Time.current)
    end
  rescue ActiveRecord::RecordInvalid => e
    # The reauthorization already succeeded; a failed fixing only delays recovery until the
    # next renewal pauses again, so report it instead of failing the buyer's update.
    ErrorNotifier.notify(e, subscription: external_id)
    nil
  end

  # A restart at checkout can show the listed currency on a membership that was billed in dollars.
  def record_listed_currency_presentment!
    currency = link.price_currency_type.to_s.downcase
    return if current_later_charge_presentment&.presentment_currency == currency

    attributes = indian_card_recovery_presentment_attributes(currency)
    later_charge_presentments.create!(**attributes, effective_from: Time.current) if attributes.present?
  end

  # The listed-currency fixing a recovery would record, or nil when there is none to record. May fetch a rate.
  def indian_card_recovery_presentment_attributes(currency)
    # Record the price the renewal will actually bill — the currently authorized renewal
    # amount, not the signup price, which stays discounted after a limited-duration
    # discount ends. The signup canonical and rate apply only while the two agree.
    purchase = original_purchase
    presentment_price_cents = current_subscription_price_cents.to_i
    presentment_price_cents = renewal_pre_discount_total_cents.to_i if presentment_price_cents.zero?
    return unless presentment_price_cents.positive?

    canonical_price_cents = LaterChargePresentment.canonical_price_cents_for(purchase)
    rate = BigDecimal(purchase.rate_converted_to_usd.to_s, exception: false)
    unless presentment_price_cents == purchase.displayed_price_cents.to_i &&
           canonical_price_cents.positive? && rate&.positive?
      rate = BigDecimal(get_rate(currency).to_s, exception: false)
      return unless rate&.positive?

      canonical_price_cents = get_usd_cents(currency, presentment_price_cents, rate:)
    end
    return unless canonical_price_cents.positive?

    {
      processor: StripeChargeProcessor.charge_processor_id,
      presentment_currency: currency,
      presentment_price_cents:,
      canonical_price_cents:,
      signup_currency_units_per_usd: rate,
    }
  end

  def indian_card_renewal_presentment_supported?(currency)
    merchant_account = renewal_merchant_account
    return false unless StripeChargeProcessor.indian_card_mandate_currency_supported?(currency) &&
      StripeChargeProcessor.charge_minor_units_compatible?(currency)

    # The renewal charges a stored listed price without an FX quote, so only the quoted path needs dollar settlement.
    if renews_at_stored_listed_price?(currency)
      return Checkout::BuyerCurrencyEligibility.supported_forced_currency_charge_model?(merchant_account)
    end

    Checkout::BuyerCurrencyEligibility.supported_merchant_account?(merchant_account) &&
      Checkout::BuyerCurrencyEligibility.usd_settling_merchant_account?(
        merchant_account,
        presentment_currency: currency
      )
  end

  # Matches the listed-price test in Purchase::LaterChargePresentmentService. The stored row proves checkout charged this currency.
  def renews_at_stored_listed_price?(currency)
    StripeChargeProcessor.listed_amount_matches_charge_units?(currency) &&
      link.price_currency_type.to_s.downcase == currency &&
      original_purchase&.displayed_price_currency_type.to_s.downcase == currency &&
      current_later_charge_presentment&.presentment_currency == currency
  end

  def renewal_merchant_account
    seller&.merchant_account(StripeChargeProcessor.charge_processor_id) ||
      MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)
  end

  def indian_card_mandate_source_purchase(card_id)
    scope = purchases.left_joins(:processor_payment_intent, :charge)
                     .where(credit_card_id: card_id, purchase_state: Purchase::NON_GIFT_SUCCESS_STATES)
                     .where(
                       "purchases.stripe_transaction_id IS NOT NULL OR " \
                       "purchases.processor_setup_intent_id IS NOT NULL OR " \
                       "processor_payment_intents.id IS NOT NULL OR " \
                       "charges.stripe_payment_intent_id IS NOT NULL"
                     )
    scope.is_indian_card_mandate_registration.order(created_at: :desc, id: :desc).first || scope.order(created_at: :desc, id: :desc).first
  end

  def indian_card_mandate_for(card_id)
    card = credit_card_to_charge
    return [nil, "missing", nil] unless card&.id == card_id
    # An active mandate for the old plan cannot authorize the new renewal terms.
    return [nil, "missing", nil] if indian_card_mandate_requires_reauthorization?

    merchant_account = renewal_merchant_account
    return [nil, "missing", nil] if merchant_account.nil?

    if stripe_mandate_id.present? && card.processor_payment_method_id.present?
      mandate = ChargeProcessor.get_mandate(merchant_account, stripe_mandate_id)
      status = mandate&.status || "missing"
      raise "Unknown Stripe mandate status: #{status}" unless status.in?(%w[active inactive pending missing])

      unless StripeChargeProcessor.mandate_matches_payment_method?(mandate, card.processor_payment_method_id)
        ErrorNotifier.notify(
          "Stored Indian card mandate does not match the subscription payment method",
          subscription: external_id
        ) if mandate.present?
        return [nil, "missing", nil]
      end

      return [mandate, status, nil]
    end

    source = indian_card_mandate_source_purchase(card_id)
    return [nil, "missing", nil] if source.nil? || StripeIntentChargeRouting.direct_charge_account?(source.merchant_account)

    mandate, status = source&.retrieve_indian_card_mandate || [nil, "missing"]
    [mandate, status, source]
  end

  def active_indian_card_mandate_setup_intent
    card = credit_card_to_charge
    return if card.nil? || card.stripe_setup_intent_id.blank? || stripe_mandate_id.blank?

    _mandate, status, = indian_card_mandate_for(card.id)
    return unless status == "active"

    setup_intent = ChargeProcessor.get_setup_intent(renewal_merchant_account, card.stripe_setup_intent_id)
    setup_intent if setup_intent&.succeeded? &&
      setup_intent.mandate == stripe_mandate_id &&
      setup_intent.customer_id == card.stripe_customer_id &&
      setup_intent.payment_method_id == card.processor_payment_method_id
  rescue ChargeProcessorError => e
    ErrorNotifier.notify(e, subscription: external_id)
    nil
  end

  def refresh_indian_card_mandate!
    card = credit_card_to_charge
    return "missing" if card.nil?
    unless card.requires_mandate?
      clear_indian_card_mandate_state!(expected_credit_card_id: card.id)
      return "active"
    end

    mandate, status, source = indian_card_mandate_for(card.id)
    if source.present?
      source.record_indian_card_mandate_status!(status, mandate_id: mandate&.id)
    else
      update_renewal_for_indian_card_mandate!(
        status,
        expected_credit_card_id: card.id,
        mandate_id: mandate&.id
      )
    end
    status
  end

  # Public: Charge the user and create a new purchase
  # Returns the new `Purchase` object
  def charge!(override_params: {}, from_failed_charge_email: false, off_session: true, authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    purchase = build_purchase(override_params:, from_failed_charge_email:, authenticated_offer_code_buyer:)
    process_purchase!(purchase, from_failed_charge_email, off_session:)
  end

  # A soft decline is retried once a day while the subscription is inside its grace period, at most
  # MAX_SOFT_DECLINE_RETRIES times for one missed renewal. Hard declines never reach this.
  def schedule_soft_decline_retry(failed_purchase)
    earlier_failures = earlier_renewal_failures(failed_purchase)
    return if earlier_failures.size >= MAX_SOFT_DECLINE_RETRIES
    # After any other failure the money may have moved.
    return unless earlier_failures.all?(&:has_retryable_payment_error?)
    # Can stay in progress for 26 hours, and paying by hand meanwhile would charge twice.
    return if failed_purchase.is_an_async_off_session_charge_in_india?

    retry_at = 1.day.from_now
    return if retry_at >= terminate_by

    schedule_charge(retry_at, retry_of: failed_purchase)
  end

  # Failures of the current missed renewal. A failed plan change inside the paid period is not one, and
  # the grace period bounds the search when refunds move the end of the paid period far back.
  def earlier_renewal_failures(purchase)
    since = [end_time_of_last_paid_period, ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE.ago].compact.max
    purchases.failed.where("purchases.id < ? AND purchases.created_at >= ?", purchase.id, since)
  end

  def schedule_charge(scheduled_time, retry_of: nil)
    # A retry is booked inside the job, whose lock drops one with the same arguments.
    RecurringChargeWorker.perform_at(scheduled_time, *(retry_of ? [id, false, nil, retry_of.id] : [id]))
    Rails.logger.info("Scheduled RecurringChargeWorker(#{id}) to run at #{scheduled_time}")
  end

  def schedule_renewal_reminder
    return unless send_renewal_reminders?
    RecurringChargeReminderWorker.perform_at(send_renewal_reminder_at, id)
    schedule_advance_renewal_reminder
  end

  def schedule_advance_renewal_reminder
    remind_at = advance_renewal_reminder_at
    return if remind_at.nil? || remind_at <= Time.current

    RecurringChargeReminderWorker.perform_at(remind_at, id, RecurringChargeReminderWorker::ADVANCE)
  end

  def advance_renewal_reminder_at
    lead = BasePrice::Recurrence.renewal_advance_reminder_email_days(recurrence)
    renews_at - lead if lead
  end

  def send_renewal_reminders?
    Feature.active?(:membership_renewal_reminders, seller)
  end

  def unsubscribe_and_fail!(preserve_access_for_mandate_failure: true, only_if_overdue: false)
    if preserve_access_for_mandate_failure && india_card_mandate_reliability_enabled? && !renewal_disabled_due_to_indian_card_mandate?
      card_id = credit_card_to_charge&.id
      current_period_started_at = end_time_of_last_paid_period || created_at
      mandate_failure = if card_id.present?
        latest_failure = purchases.failed
                                  .where(credit_card_id: card_id)
                                  .where("created_at >= ?", current_period_started_at)
                                  .order(created_at: :desc, id: :desc)
                                  .first
        latest_failure if latest_failure&.indian_card_mandate_error_status.present?
      end
      if mandate_failure.present?
        begin
          current_status = refresh_indian_card_mandate!
          reload
          return :mandate_recovered if current_status == "active" && !renewal_disabled_due_to_indian_card_mandate?
        rescue ChargeProcessorError => e
          ErrorNotifier.notify(e, subscription: external_id)
          update_renewal_for_indian_card_mandate!(
            mandate_failure.indian_card_mandate_error_status,
            expected_credit_card_id: card_id,
            notify_buyer: true
          )
        end
        return :mandate_invalid
      end
    end

    with_lock do
      # An update can commit while the cancellation job waits for this lock.
      if only_if_overdue
        return unless alive?(include_pending_cancellation: false) && overdue_for_charge?
        return :payment_pending if purchases.in_progress.any?(&:membership_card_action)
      end
      return if failed_at.present?
      if preserve_access_for_mandate_failure && india_card_mandate_reliability_enabled?
        return if renewal_disabled_due_to_indian_card_mandate?
      end

      self.failed_at = Time.current
      self.deactivate!

      CustomerLowPriorityMailer.subscription_autocancelled(id).deliver_later(queue: "low")

      if seller.enable_payment_email?
        creator_notices = SentEmailInfo.where(key: SentEmailInfo.mailer_key_digest("ContactingCreatorMailer", "subscription_autocancelled", id))
        unless creator_notices.where("created_at > ?", ALLOWED_TIME_BEFORE_SENDING_REPEATED_CANCELLATION_EMAIL_TO_CREATOR.ago).exists?
          # Retain expired notice identities for delayed deliveries and SMTP retries.
          if (previous_notice = creator_notices.first)
            previous_notice.update!(key: SentEmailInfo.mailer_key_digest("ContactingCreatorMailer", "subscription_autocancelled", id, previous_notice.id))
          end
          notice = creator_notices.create!

          enqueued = SubscriptionCancellationEmailJob.set(queue: "critical").perform_later(
            "ContactingCreatorMailer", "subscription_autocancelled", "deliver_now", args: [id], sent_email_info_id: notice.id
          )
          raise UpdateFailed, "Could not enqueue creator cancellation email" unless enqueued
        end
      end

      send_cancelled_notification_webhook
    end
  end

  def cancel!(by_seller: true, by_admin: false)
    with_lock do
      return if cancelled_at.present?

      self.user_requested_cancellation_at = Time.current
      self.cancelled_at = end_time_of_subscription
      self.cancelled_by_buyer = !by_seller
      self.cancelled_by_admin = by_admin
      save!

      if cancelled_by_buyer?
        CustomerLowPriorityMailer.subscription_cancelled(id).deliver_later(queue: "low")
        ContactingCreatorMailer.subscription_cancelled_by_customer(id).deliver_later(queue: "critical") if seller.enable_payment_email?
      else
        CustomerLowPriorityMailer.subscription_cancelled_by_seller(id).deliver_later(queue: "low")
        ContactingCreatorMailer.subscription_cancelled(id).deliver_later(queue: "critical") if seller.enable_payment_email?
      end

      send_cancelled_notification_webhook
    end
  end

  def deactivate!
    # A later cancellation supersedes a restart that still needs bank approval.
    self.is_resubscription_pending_confirmation = false if is_resubscription_pending_confirmation?
    self.deactivated_at = Time.current
    save!
    original_purchase&.schedule_audience_member_refresh

    after_commit do
      DeactivateIntegrationsWorker.perform_async(original_purchase.id)
    end
    schedule_member_cancellation_workflow_jobs if cancelled?
  end

  # Cancels subscription immediately, cancelled_at is now instead of at end of billing period. There are 2 cases for this,
  # product deletion and chargeback(by_buyer). If chargeback, don't send the email and mark cancelled_by_buyer as true.
  def cancel_effective_immediately!(by_buyer: false)
    with_lock do
      self.user_requested_cancellation_at = Time.current
      self.cancelled_at = Time.current
      self.cancelled_by_buyer = by_buyer
      self.deactivate!

      send_cancelled_notification_webhook
      CustomerLowPriorityMailer.subscription_product_deleted(id).deliver_later(queue: "low") unless by_buyer
    end
  end

  def end_subscription!
    with_lock do
      return if ended_at.present?

      self.ended_at = Time.current
      self.deactivate!

      CustomerLowPriorityMailer.subscription_ended(id).deliver_later(queue: "low")
      ContactingCreatorMailer.subscription_ended(id).deliver_later(queue: "critical") if seller.enable_payment_email?
    end
  end

  def variants_for_plan_change(selected, scheduled: false)
    return selected unless link.is_legacy_subscription?

    current = original_purchase.variant_attributes
    return selected.compact if current.empty?

    replacements = selected.compact.index_by(&:variant_category_id)
    # Checkout can offer a new category. Older scheduled changes can name one the member never bought.
    if !scheduled && replacements.one? && current.none? { |version| replacements.key?(version.variant_category_id) }
      active_categories = link.variant_categories_alive.ids
      return replacements.values + current.select { |version| active_categories.include?(version.variant_category_id) }
    end

    current.map { |version| replacements.fetch(version.variant_category_id, version) }
  end

  # creates a new original subscription purchase & archives the existing one.
  # Any changes to the subscription made here must be reverted in `Subscription::UpdaterService#restore_original_purchase`
  def update_current_plan!(new_variants:, new_price:, new_quantity: nil, perceived_price_cents: nil, is_applying_plan_change: false, skip_preparing_for_charge: false, defer_tax_location_check: skip_preparing_for_charge, offer_code: nil, clear_discount: false, clear_deleted_discount: false, authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED, submitted_pre_discount_price_cents: nil, pre_discount_unit_price_cents: nil, once_per_cart_discount_allocation: nil, purchasing_power_parity_country: nil, tax_inclusive_pricing: nil)
    raise Subscription::UpdateFailed, "Installment plans cannot be updated." if is_installment_plan?
    raise Subscription::UpdateFailed, "Changing plans for fixed-length subscriptions is not currently supported." if has_fixed_length? && !is_applying_plan_change

    ActiveRecord::Base.transaction do
      payment_option = last_payment_option

      # build new original subscription purchase
      new_purchase = build_purchase(override_params: { is_original_subscription_purchase: true,
                                                       email: original_purchase.email,
                                                       is_free_trial_purchase: original_purchase.is_free_trial_purchase },
                                    authenticated_offer_code_buyer:)
      # avoid failing `Purchase#variants_available` validation if reverting back to the original set of variants & those variants are unavailable
      new_purchase.original_variant_attributes = original_purchase.variant_attributes
      # avoid failing `Purchase#price_not_too_low` validation if reverting back to the original subscription price & price has been deleted
      new_purchase.original_price = price
      # avoid `Purchase#not_double_charged` and sold out validations
      new_purchase.is_updated_original_subscription_purchase = true
      # avoid price validation failures when applying a pre-existing plan change (i.e. a downgrade)
      new_purchase.is_applying_plan_change = is_applying_plan_change
      # avoid preparing chargeable, in cases where we simply want to calculate the new price
      new_purchase.skip_preparing_for_charge = skip_preparing_for_charge
      new_purchase.assign_attributes(original_purchase.slice(CARD_ATTRIBUTES)) if skip_preparing_for_charge
      # no card is loaded in that case, so the buyer's country is checked when the card is charged
      new_purchase.tax_location_check_deferred = defer_tax_location_check
      new_purchase.variant_attributes = variants_for_plan_change(new_variants, scheduled: is_applying_plan_change)
      new_purchase.is_original_subscription_purchase = true
      new_purchase.perceived_price_cents = perceived_price_cents
      new_purchase.submitted_pre_discount_price_cents = submitted_pre_discount_price_cents
      new_purchase.pre_discount_unit_price_cents = pre_discount_unit_price_cents
      new_purchase.once_per_cart_discount_allocation = once_per_cart_discount_allocation
      if purchasing_power_parity_country.present?
        new_purchase.is_purchasing_power_parity_discounted = true
        new_purchase.purchasing_power_parity_country = purchasing_power_parity_country
      end
      new_purchase.tax_inclusive_pricing_at_restart = tax_inclusive_pricing
      new_purchase.price_range = perceived_price_cents.present? ? perceived_price_cents / (link.single_unit_currency? ? 1 : 100.0) : nil
      new_purchase.business_vat_id = business_vat_id.presence || original_purchase.purchase_sales_tax_info&.business_vat_id
      new_purchase.quantity = new_quantity if new_quantity.present?
      original_purchase.purchase_custom_fields.each { new_purchase.purchase_custom_fields << _1.dup }

      # update price
      self.price = new_price
      payment_option.price = new_price
      payment_option.save!

      # archive old original subscription purchase
      original_purchase.is_archived_original_subscription_purchase = true
      original_purchase.save!

      if once_per_cart_discount_allocation.present?
        new_purchase.offer_code = offer_code
        new_purchase.purchase_offer_code_discount = nil
        new_purchase.is_discount_duration_start = true
      elsif offer_code.present?
        new_purchase.offer_code = offer_code
        new_purchase.purchase_offer_code_discount = nil
        new_purchase.is_discount_duration_start = true
        if offer_code.is_cancellation_discount?
          # It lowers the price this member pays, which can differ from the tier's price today. That price comes back
          # once the discount ends.
          new_purchase.build_purchase_offer_code_discount(
            offer_code:,
            pre_discount_minimum_price_cents: renewal_pre_discount_total_cents / original_purchase.quantity,
            pre_discount_displayed_price_cents: renewal_pre_discount_total_cents,
            offer_code_amount: offer_code.amount,
            offer_code_is_percent: offer_code.is_percent?,
            once_per_cart: false,
            duration_in_months: offer_code.duration_in_billing_cycles
          )
        end
      elsif clear_discount && new_purchase.offer_code == original_purchase.offer_code && !new_purchase.offer_code&.tiered?
        new_purchase.offer_code = nil
        new_purchase.purchase_offer_code_discount = nil
      elsif clear_deleted_discount && new_purchase.offer_code&.deleted? && !new_purchase.offer_code.tiered?
        new_purchase.purchase_offer_code_discount = nil
        new_purchase.build_purchase_offer_code_discount(
          offer_code: new_purchase.offer_code,
          pre_discount_minimum_price_cents: new_purchase.minimum_paid_price_cents_per_unit_before_discount,
          offer_code_amount: 0,
          offer_code_is_percent: false,
          once_per_cart: false,
          duration_in_months: nil
        )
      elsif new_purchase.offer_code.present? && (copied_discount = new_purchase.purchase_offer_code_discount)
        pre_discount_displayed_price_cents = new_purchase.verified_pre_discount_displayed_price_cents
        new_purchase.build_purchase_offer_code_discount(
          offer_code: new_purchase.offer_code,
          pre_discount_minimum_price_cents: new_purchase.minimum_paid_price_cents_per_unit_before_discount,
          pre_discount_displayed_price_cents:,
          offer_code_amount: copied_discount.offer_code_amount,
          offer_code_is_percent: copied_discount.offer_code_is_percent,
          once_per_cart: copied_discount.once_per_cart,
          once_per_cart_allocation_id: copied_discount.once_per_cart_allocation_id,
          duration_in_months: copied_discount.duration_in_months
        )
      elsif new_purchase.offer_code.present? && new_purchase.offer_code == original_purchase.offer_code && (original_discount = original_purchase.purchase_offer_code_discount)
        pre_discount_displayed_price_cents = new_purchase.verified_pre_discount_displayed_price_cents
        new_purchase.build_purchase_offer_code_discount(
          offer_code: new_purchase.offer_code,
          pre_discount_minimum_price_cents: new_purchase.minimum_paid_price_cents_per_unit_before_discount,
          pre_discount_displayed_price_cents:,
          offer_code_amount: original_discount.offer_code_amount,
          offer_code_is_percent: original_discount.offer_code_is_percent,
          once_per_cart: original_discount.once_per_cart,
          once_per_cart_allocation_id: original_discount.once_per_cart_allocation_id,
          duration_in_months: original_discount.duration_in_months
        )
      end

      if original_purchase.recommended_purchase_info.present?
        original_recommended_purchase_info = original_purchase.recommended_purchase_info
        new_purchase.build_recommended_purchase_info({
                                                       recommended_link_id: original_recommended_purchase_info.recommended_link_id,
                                                       recommended_by_link_id: original_recommended_purchase_info.recommended_by_link_id,
                                                       recommendation_type: original_recommended_purchase_info.recommendation_type,
                                                       discover_fee_per_thousand: original_recommended_purchase_info.discover_fee_per_thousand,
                                                       is_recurring_purchase: original_recommended_purchase_info.is_recurring_purchase
                                                     })
      end

      # update price, fees, etc. on new purchase
      new_purchase.prepare_for_charge!
      raise Subscription::UpdateFailed, new_purchase.errors.full_messages.first if new_purchase.errors.present?

      move_membership_records(original_purchase, new_purchase)

      # new original subscription purchase will never be charged and should not
      # be treated as a 'successful' purchase in most instances
      if new_purchase.is_test_purchase?
        new_purchase.mark_test_successful!
      elsif !new_purchase.not_charged?
        new_purchase.mark_not_charged!
      end
      new_purchase.create_url_redirect!
      create_purchase_event(new_purchase, template_purchase: original_purchase)

      new_purchase
    end
  end

  def for_tier?(product_tier)
    tier == product_tier || latest_plan_change&.tier == product_tier
  end

  def cancelled_or_failed?
    cancelled_at.present? || failed_at.present?
  end

  def ended?
    ended_at.present?
  end

  def pending_cancellation?
    alive? && cancelled_at.present?
  end

  def cancelled?(treat_pending_cancellation_as_live: true)
    !alive?(include_pending_cancellation: treat_pending_cancellation_as_live) && cancelled_at.present?
  end

  def deactivated?
    deactivated_at.present?
  end

  def cancelled_by_seller?
    cancelled?(treat_pending_cancellation_as_live: false) && !cancelled_by_buyer?
  end

  def first_successful_charge
    successful_purchases.first
  end

  def last_successful_charge
    successful_purchases.last
  end

  # A purchase stays in `successful_purchases` after being fully refunded or charged back, so
  # anything showing the buyer "the charge you last paid for" has to filter those out. Ordered by
  # `succeeded_at` rather than relying on the association's insertion order.
  def last_successful_not_reversed_or_refunded_charge
    successful_purchases.not_fully_refunded.not_chargedback_or_chargedback_reversed.order(succeeded_at: :desc).first
  end

  def last_successful_charge_at
    last_successful_charge&.succeeded_at
  end

  def last_purchase
    last_successful_charge || purchases.is_free_trial_purchase.last
  end

  def last_purchase_at
    last_purchase&.succeeded_at || last_purchase&.created_at
  end

  def end_time_of_subscription
    return free_trial_ends_at if free_trial_ends_at.present? && last_purchase&.is_free_trial_purchase?
    return end_time_of_last_paid_period if end_time_of_last_paid_period.present? && end_time_of_last_paid_period > Time.current
    return Time.current if purchases.last.chargedback_not_reversed_or_refunded? || last_purchase_at.nil?

    last_purchase_at + period
  end

  def end_time_of_last_paid_period
    if last_successful_not_reversed_or_refunded_charge_at.present?
      last_successful_not_reversed_or_refunded_charge_at + period
    else
      free_trial_ends_at
    end
  end

  def expected_final_charge_time
    return nil unless has_fixed_length? && remaining_charges_count.positive?

    # Nil when no successful, non-refunded charge or free trial anchors the schedule.
    return nil if end_time_of_last_paid_period.nil?

    # end_time_of_last_paid_period is already the next charge date, so only the charges after it add a period.
    end_time_of_last_paid_period + period * (remaining_charges_count - 1)
  end

  def send_renewal_reminder_at
    [renews_at - BasePrice::Recurrence.renewal_reminder_email_days(recurrence), Time.current].max
  end

  # The charge date renewal reminders announce. end_time_of_subscription ends access now once the latest
  # charge is refunded or charged back, but RecurringChargeWorker still bills a period after that charge
  # unless every installment is disputed.
  def renews_at
    billed_after_reversal = purchases.last&.chargedback_not_reversed_or_refunded? && !all_charges_disputed? && last_purchase_at.present?
    billed_after_reversal ? last_purchase_at + period : end_time_of_subscription
  end

  def overdue_for_charge?
    end_time_of_subscription <= Time.current
  end

  def seconds_overdue_for_charge
    return 0 unless overdue_for_charge? && end_time_of_last_paid_period.present?
    (Time.current - end_time_of_last_paid_period).to_i
  end

  def has_a_charge_in_progress?
    purchases.in_progress.exists?
  end

  # How much of a discount the user will receive when upgrading to a more
  # expensive plan, based on the time remaining in the current billing period.
  # Defaults to calculating time remaining as of the end of today.
  def prorated_discount_price_cents(calculate_as_of: Time.current.end_of_day)
    return 0 if last_successful_charge_at.nil?

    seconds_since_last_billed = calculate_as_of - last_successful_charge_at
    percent_of_current_period_remaining = [(current_billing_period_seconds - seconds_since_last_billed), 0].max / current_billing_period_seconds
    (percent_of_current_period_remaining * current_period_paid_price_cents).round
  end

  # The full value the subscriber has paid for the current billing period,
  # used as the base for the prorated upgrade credit.
  #
  # For a regular recurring charge this is simply that charge's price: the
  # subscriber paid it and it covers the whole period. But when the most
  # recent charge is a mid-period upgrade, that charge was only the
  # INCREMENTAL amount — the new plan's price minus the credit for the unused
  # portion of the old plan. Basing a second upgrade's credit on the
  # incremental charge would silently drop the credit that was already folded
  # into the first upgrade, under-crediting the subscriber. After an upgrade
  # the subscription's (updated) original purchase reflects the current plan's
  # full price for the period, which is the value the subscriber actually
  # holds — so use that instead.
  #
  # One caveat: a purchase stays in `successful_purchases` even after it has
  # been fully refunded or charged back. If the most recent upgrade charge was
  # reversed like that, the subscriber no longer holds the upgraded plan's
  # full value, so crediting them the full price would over-credit them and
  # make the next charge too low. In that case fall back to the charge's own
  # holds — so use that instead.
  #
  # A fully refunded or charged-back upgrade still appears in
  # successful_purchases (refunds and chargebacks are tracked on the purchase,
  # they don't change its state), but the subscriber no longer holds the
  # upgraded value — so a reversed upgrade must NOT be credited at the new
  # plan's full price. In that case fall back to the charge's own price.
  def current_period_paid_price_cents
    charge = last_successful_charge
    if charge.is_upgrade_purchase? && !charge.stripe_refunded? && !charge.chargedback_not_reversed? && original_purchase.present?
      plan_paid_by(charge).displayed_price_cents
    else
      charge.displayed_price_cents
    end
  end

  def current_billing_period_seconds
    return 0 unless last_purchase_at.present?
    (end_time_of_subscription - last_purchase_at).to_i
  end

  def formatted_end_time_of_subscription
    formatted_time = end_time_of_subscription
    formatted_time = formatted_time.in_time_zone(user.timezone) if user
    formatted_time.to_fs(:formatted_date_full_month)
  end

  def recurrence
    return price.recurrence unless is_installment_plan
    return last_payment_option.installment_plan.recurrence unless last_payment_option&.installment_plan_snapshot

    last_payment_option.installment_plan_snapshot.recurrence
  end

  def period
    BasePrice::Recurrence.seconds_in_recurrence(recurrence)
  end

  # Converting a gift moves billing to the payer and clears the sender flag.
  # The gift still identifies the purchase that owns the content.
  def mobile_purchase
    gift = true_original_purchase&.gift_given
    gift ? gift.giftee_purchase : original_purchase
  end

  def subscription_mobile_json_data
    return nil unless alive?

    json_data = link.as_json(mobile: true)
    subscription_data = {
      subscribed_at: created_at,
      external_id:,
      recurring_amount: original_purchase.formatted_display_price
    }
    json_data[:subscription_data] = subscription_data
    purchase = mobile_purchase
    if purchase
      json_data[:purchase_id] = purchase.external_id
      json_data[:purchased_at] = purchase.created_at
      json_data[:user_id] = purchase.purchaser.external_id if purchase.purchaser
      json_data[:can_contact] = purchase.can_contact
    end
    json_data[:updates_data] = updates_mobile_json_data
    json_data
  end

  def updates_mobile_json_data
    purchase = mobile_purchase
    return [] unless purchase

    purchase.product_installments.map { |installment| installment.installment_mobile_json_data(purchase:, subscription: self) }
  end

  # Returns true if no new charge is needed else false
  def resubscribe!
    with_lock do
      now = Time.current
      pending_cancellation = cancelled_at.present? && cancelled_at > now
      is_deactivated = deactivated_at.present?

      self.user_requested_cancellation_at = nil
      self.cancelled_at = nil
      self.deactivated_at = nil
      self.cancelled_by_admin = false
      self.cancelled_by_buyer = false
      self.failed_at = nil unless pending_cancellation
      save!
      original_purchase&.schedule_audience_member_refresh

      if is_deactivated
        # Calculate by how much time do we need to delay the workflow installments
        send_delay = (now - last_deactivated_at).to_i

        original_purchase.reschedule_workflow_installments(send_delay:)

        after_commit do
          ActivateIntegrationsWorker.perform_async(original_purchase.id)
        end
      end

      pending_cancellation ? true : false
    end
  end

  def update_business_vat_id!(vat_id)
    update!(business_vat_id: vat_id) if vat_id.present? && business_vat_id.blank?
  end

  def mark_vat_exempt_territory!
    update!(vat_exempt_territory: true) unless vat_exempt_territory?
  end

  def last_resubscribed_at
    if defined?(@_last_resubscribed_at)
      @_last_resubscribed_at
    else
      @_last_resubscribed_at = subscription_events.restarted
                                                  .order(occurred_at: :desc)
                                                  .take
                                                  &.occurred_at
    end
  end

  def last_deactivated_at
    return deactivated_at if deactivated_at.present?

    if defined?(@_last_deactivated_at)
      @_last_deactivated_at
    else
      @_last_deactivated_at = subscription_events.deactivated
                                                 .order(occurred_at: :desc)
                                                 .take
                                                 &.occurred_at
    end
  end

  def send_restart_notifications!(reason = nil)
    CustomerMailer.subscription_restarted(id, reason).deliver_later(queue: "critical")
    ContactingCreatorMailer.subscription_restarted(id).deliver_later(queue: "critical") if seller.enable_payment_email?
    send_restarted_notification_webhook
  end

  def resubscribed?
    last_resubscribed_at.present? && last_deactivated_at.present?
  end

  def has_fixed_length?
    charge_occurrence_count.present?
  end

  def fixed_length_in_months
    return unless has_fixed_length?

    charge_occurrence_count * BasePrice::Recurrence.number_of_months_in_recurrence(recurrence)
  end

  # True for fixed-length subscriptions that only ever charge the buyer once,
  # e.g. a 12-month membership billed yearly. These are effectively one-time
  # payments, so buyer-facing copy avoids recurring wording for them.
  def single_charge?
    charge_occurrence_count == 1
  end

  def charges_completed?
    has_fixed_length? && successful_purchases.count == charge_occurrence_count
  end

  def remaining_charges_count
    has_fixed_length? ? charge_occurrence_count - successful_purchases.count : 0
  end

  # Installment plans have no cancellation exit after a chargeback: the
  # `installment_plans_cannot_be_cancelled_by_buyer` validation rejects
  # `cancel_effective_immediately!(by_buyer: true)`, and the resulting RecordInvalid would raise
  # after the seller-balance decrement and before dispute-evidence creation. So the plan stays
  # alive and keeps its place in the charge schedule.
  #
  # Stopping the charge rather than cancelling the plan is deliberate. The reason to stop is that
  # we should not charge a card whose holder disputed every prior charge on it — a charging
  # concern, not a cancellation one. Cancelling would also have to invent an actor, and
  # `cancel_effective_immediately!` with `by_buyer: false` emails the buyer about a product
  # deletion that never happened.
  #
  # Every installment must be disputed, not just one: a single disputed installment on an
  # otherwise-paid plan can be a reversible mistake, and blocking those would strand plans whose
  # buyer still intends to pay. Reversed chargebacks do not count, so a won dispute lets the plan
  # resume on its own.
  def all_charges_disputed?
    return false unless is_installment_plan?

    charges = successful_purchases.to_a
    return false if charges.empty?

    charges.all?(&:chargedback_not_reversed?)
  end

  # Certain events should transition the subscription from pending cancellation to cancelled thus not allowing the customer access to updates.
  def cancel_immediately_if_pending_cancellation!
    with_lock do
      return unless pending_cancellation?

      self.cancelled_at = Time.current
      self.deactivate!
    end
  end

  def termination_date
    (ended_at || cancelled_at || failed_at || deactivated_at).try(:to_date)
  end

  def termination_reason
    return unless deactivated_at.present?

    if failed_at.present?
      "failed_payment"
    elsif ended_at.present?
      "fixed_subscription_period_ended"
    elsif cancelled_at.present?
      "cancelled"
    end
  end

  def send_cancelled_notification_webhook
    send_notification_webhook(resource_name: ResourceSubscription::CANCELLED_RESOURCE_NAME)
  end

  def send_ended_notification_webhook
    send_notification_webhook(resource_name: ResourceSubscription::SUBSCRIPTION_ENDED_RESOURCE_NAME)
  end

  def send_restarted_notification_webhook
    params = {
      restarted_at: Time.current.as_json
    }

    send_notification_webhook(resource_name: ResourceSubscription::SUBSCRIPTION_RESTARTED_RESOURCE_NAME, params:)
  end

  def create_interruption_event
    event_type = deactivated_at.present? ? :deactivated : :restarted
    return if subscription_events.order(:occurred_at, :id).last&.event_type == event_type.to_s

    subscription_events.create!(event_type:, occurred_at: deactivated_at || Time.current)
  end

  def send_membership_plan_change_webhook(old_plan, new_plan, upgrade:, effective_as_of:)
    return unless link.is_tiered_membership?
    default_tier = link.default_tier
    old_tier = old_plan.tier || default_tier
    new_tier = new_plan.tier || default_tier
    new_recurrence = new_plan.price&.recurrence || recurrence
    old_recurrence = old_plan.price&.recurrence || new_recurrence
    price_chosen_by_buyer_changed = new_tier.customizable_price? && old_plan.displayed_price_cents != new_plan.displayed_price_cents
    return if old_tier == new_tier && old_recurrence == new_recurrence && old_plan.quantity == new_plan.quantity && !price_chosen_by_buyer_changed

    send_updated_notifification_webhook(
      plan_change_type: upgrade ? "upgrade" : "downgrade",
      effective_as_of:,
      old_recurrence:,
      new_recurrence:,
      old_tier:,
      new_tier:,
      old_price: old_plan.displayed_price_cents,
      new_price: new_plan.displayed_price_cents,
      old_quantity: old_plan.quantity,
      new_quantity: new_plan.quantity,
    )
  end

  def send_updated_notifification_webhook(plan_change_type:, old_recurrence:, new_recurrence:, old_tier:, new_tier:, old_price:, new_price:, effective_as_of:, old_quantity:, new_quantity:)
    return unless plan_change_type.in?(["upgrade", "downgrade"])

    params = {
      type: plan_change_type,
      effective_as_of: effective_as_of&.as_json,
      old_plan: {
        tier: { id: old_tier.external_id, name: old_tier.name },
        recurrence: old_recurrence,
        price_cents: old_price,
        quantity: old_quantity,
      },
      new_plan: {
        tier: { id: new_tier.external_id, name: new_tier.name },
        recurrence: new_recurrence,
        price_cents: new_price,
        quantity: new_quantity,
      }
    }
    send_notification_webhook(resource_name: ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, params:)
  end

  def tier
    original_purchase.tier
  end

  def has_free_trial?
    free_trial_ends_at.present?
  end

  def in_free_trial?
    has_free_trial? && free_trial_ends_at > Time.current
  end

  def free_trial_ended?
    return unless has_free_trial?
    free_trial_ends_at <= Time.current
  end

  def free_trial_end_date_formatted
    return unless has_free_trial?
    free_trial_ends_at.to_fs(:formatted_date_full_month)
  end

  # Memberships whose `status` is "pending_failure", as SQL mirroring `pending_failure?`. Only subscriptions with
  # the Indian-mandate flag go through Ruby: that exception depends on the card and a feature flag.
  # `purchases` has no (subscription_id, created_at) index, so finding a membership's newest purchase reads all of
  # its renewals; the seller's failed purchases narrow that to memberships that have ever failed.
  def self.pending_failure_ids_for(seller, product: nil)
    ever_failed = Purchase.where(seller_id: seller.id, purchase_state: "failed").where.not(subscription_id: nil).select(:subscription_id)
    newest_purchase_state = Purchase.where("purchases.subscription_id = subscriptions.id")
      .order(created_at: :desc, id: :desc).limit(1).select(:purchase_state)
    scope = active.not_is_installment_plan.where(seller_id: seller.id, deactivated_at: nil, id: ever_failed)
      .where("(#{newest_purchase_state.to_sql}) = ?", "failed")
    scope = scope.where(link_id: product.id) if product
    mandate_flag = flag_mapping["flags"][:renewal_disabled_due_to_indian_card_mandate]
    ids, mandate_ids = scope.pluck(:id, :flags).partition { |_, flags| flags & mandate_flag == 0 }.map { |rows| rows.map(&:first) }
    return ids if mandate_ids.empty?

    ids + where(id: mandate_ids).select { _1.status == "pending_failure" }.map(&:id)
  end

  def pending_failure?
    return false unless alive?
    # Use in-memory traversal when `purchases` is already preloaded
    # (the SubscribersController#index path), and fall back to a single
    # ORDER BY + LIMIT 1 SQL when it isn't. Calling `.load` unconditionally
    # would force a full-table load anywhere `status`/`pending_failure?`
    # is touched without the eager-load — a regression Greptile flagged.
    last_purchase =
      if association(:purchases).loaded?
        purchases.max_by(&:created_at)
      else
        purchases.order(:created_at).last
      end
    last_purchase&.failed? &&
      (!renewal_disabled_due_to_indian_card_mandate? || last_purchase.indian_card_mandate_error_status.blank?)
  end

  def status
    if deactivated_at.present?
      termination_reason
    elsif pending_failure?
      "pending_failure"
    elsif pending_cancellation?
      "pending_cancellation"
    elsif renewal_disabled_due_to_indian_card_mandate? && india_card_mandate_reliability_enabled? &&
          (original_purchase.nil? || future_subscription_charge?)
      "payment_method_update_required"
    else
      "alive"
    end
  end

  def should_exclude_product_review_on_charge_reversal?
    has_free_trial? && !original_purchase.should_exclude_product_review? && !first_successful_charge&.allows_review?
  end

  def alive_or_restartable?
    !ended? && !cancelled_by_seller?
  end

  def manageable? = !ended? && !(is_installment_plan? && charges_completed?)

  # What the buyer chose for the next renewal. A new price that the seller set is not theirs to take back.
  def scheduled_plan_change = subscription_plan_changes.alive.not_applied.not_for_product_price_change.last

  # The listed price of the next payment, and of a payment after the discount has ended, with the change that the buyer scheduled.
  def next_payment_terms(authenticated_offer_code_buyer: AUTHENTICATED_OFFER_CODE_BUYER_NOT_PROVIDED)
    terms = {
      price_cents: current_subscription_price_cents(authenticated_offer_code_buyer:),
      regular_price_cents: regular_price_cents(authenticated_offer_code_buyer:),
      recurrence:,
    }
    plan_change = scheduled_plan_change
    return terms unless plan_change

    has_discount_that_ends = terms[:regular_price_cents] != terms[:price_cents]
    {
      price_cents: plan_change.perceived_price_cents,
      regular_price_cents: has_discount_that_ends ? plan_change.undiscounted_price_cents : plan_change.perceived_price_cents,
      recurrence: plan_change.recurrence,
    }
  end

  def discount_applies_to_next_charge?(charges_before: 0)
    return true if is_installment_plan

    duration = original_purchase.purchase_offer_code_discount&.duration_in_billing_cycles
    duration.blank? || charges_under_current_discount_count + charges_before < duration
  end

  # Charges made since the current offer code was applied. A code applied when the membership
  # changed plan or restarted starts its count on that plan's original purchase; a code carried over
  # from the first purchase counts every charge.
  def charges_under_current_discount_count
    scope = purchases.successful
    discount_start = purchases.is_original_subscription_purchase
      .is_discount_duration_start
      .where(id: ..original_purchase.id)
      .order(:id)
      .last
    discount_start ? scope.where(id: discount_start.id..).count : scope.count
  end

  # A Library transfer changes the key, so the manage cookie in the previous owner's browser stops working.
  def cookie_key
    key = "subscription_#{external_id_numeric}"
    is_transferred? ? "#{key}_#{user&.external_id}" : key
  end

  # Lets one page manage this subscription. The seller's server asks for it, for a buyer who is
  # signed in on the seller's own site, so nobody waits for an emailed link.
  def manage_session(expires_at:) = secure_external_id(scope: manage_session_scope, expires_at:)

  def manage_session?(token)
    Feature.active?(MANAGE_SESSIONS_FEATURE, link.user) &&
      self.class.find_by_secure_external_id(token, scope: manage_session_scope) == self
  end

  def refresh_token
    update!(token: SecureRandom.hex(24), token_expires_at: TOKEN_VALIDITY.from_now)
    token
  end

  # Returns the current manage-link token, minting a new one only when the
  # existing token is missing or expired. Use this in emails that can be sent
  # several times in quick succession (e.g. repeated duplicate-checkout
  # attempts): `refresh_token` replaces the subscription's only accepted token,
  # so calling it from every delivery would invalidate the links in earlier
  # emails the customer may not have opened yet.
  def reusable_token
    return token if token.present? && token_expires_at&.future?
    refresh_token
  end

  def gift?
    true_original_purchase.is_gift_sender_purchase?
  end

  private
    def move_membership_records(from, to)
      from.license&.update!(purchase_id: to.id)
      from.email_infos.each { |email_info| email_info.update!(purchase_id: to.id) }
      Comment.where(purchase: from).update_all(purchase_id: to.id)
    end

    def replace_card_after_approval!(charge)
      giftee_added_card = credit_card_id.nil? && gift? && !is_resubscription_pending_confirmation?
      update!(credit_card: charge.credit_card,
              stripe_mandate_id: charge.membership_mandate_awaiting_approval,
              renewal_disabled_due_to_indian_card_mandate: false,
              indian_card_mandate_hold_pending: false,
              indian_card_mandate_requires_reauthorization: false)
      pending = charge.account_card_awaiting_approval
      if pending && user && pending["user_id"] == user.id
        user.with_lock do
          charge.credit_card.users << user if user.credit_card_id == pending["credit_card_id"]
        end
      end
      charge.membership_card_awaiting_approval = nil
      charge.membership_mandate_awaiting_approval = nil
      charge.account_card_awaiting_approval = nil
      after_commit { CustomerLowPriorityMailer.subscription_giftee_added_card(id).deliver_later } if giftee_added_card
    end

    # `cookie_key` changes with a Library transfer, so a session ends there as the cookie does.
    def manage_session_scope = "manage_#{cookie_key}"

    # The plan an upgrade charge bought. The current plan can be newer: taking the seller's cancellation discount
    # replaces it without a charge.
    def plan_paid_by(upgrade_charge)
      purchases.is_original_subscription_purchase.where(id: ...upgrade_charge.id).order(:id).last || original_purchase
    end

    def purchases_for_sales_api_ids
      # Cold-cache path: use the canonical `Purchase.for_sales_api` scope so
      # any future change to its definition propagates automatically.
      # Hot-cache path: replicate the same filter in memory to avoid losing
      # the preloaded collection. Greptile P2 flagged that the in-memory
      # copy can silently drift from `Purchase.for_sales_api`; keeping both
      # branches grep-able makes the drift detectable.
      relevant_purchases =
        if association(:purchases).loaded?
          purchases.select do |p|
            p.purchase_state.in?(Purchase::ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH_AND_GIFT) &&
              (p.purchase_state != "not_charged" || p.is_free_trial_purchase?)
          end
        else
          purchases.for_sales_api.to_a
        end
      relevant_purchases.map(&:external_id)
    end

    def send_notification_webhook(resource_name:, params: nil)
      args = [5.seconds, nil, nil, resource_name, id]
      args << params.deep_stringify_keys if params.present?
      PostToPingEndpointsWorker.perform_in(*args)
    end

    def compute_auto_renewal_offer_code(offer_code_buyer, as_of: nil, pre_discount: nil, retained_code: nil, limited_discount_ended: false)
      return nil if is_installment_plan
      return nil if link.nil? || original_purchase.nil?
      return nil if !limited_discount_ended && reuse_original_discount_on_next_charge?

      product_codes = link.offer_codes.alive.renewal_eligible.includes(:ownership_products, :ownership_variants)
      universal_codes = link.universal_offer_codes.renewal_eligible.includes(:ownership_products, :ownership_variants)
      retained_code ||= original_renewal_offer_code
      original_tiered_offer_code = retained_code if retained_code&.tiered?
      candidates = (product_codes.to_a + universal_codes.to_a + [original_tiered_offer_code].compact).uniq
      return nil if candidates.empty?

      pre_discount ||= renewal_pre_discount_total_cents
      candidates
        .filter_map do |offer_code|
          next unless eligible_auto_renewal_offer_code?(offer_code, pre_discount, retained_code)

          resolved = offer_code.evaluate_for_buyer(offer_code_buyer, product: link, fallback_purchase: original_purchase, as_of:)
          auto_discount = auto_renewal_discount_for(offer_code, resolved)
          next if auto_discount.nil?
          discounted_total = auto_renewal_discounted_total_cents(auto_discount, pre_discount)
          [auto_discount, pre_discount - discounted_total]
        end
        .max_by(&:last)
        &.first
    end

    def eligible_auto_renewal_offer_code?(offer_code, pre_discount, retained_code)
      is_original = offer_code == retained_code
      return false if offer_code.inactive? && !is_original
      return false if offer_code.duration_in_billing_cycles.present?
      return false unless is_original || offer_code.is_valid_for_purchase?(purchase_quantity: renewal_purchase_quantity)
      return false if !is_original && offer_code.minimum_quantity.present? && offer_code.minimum_quantity > renewal_purchase_quantity
      return false if !is_original && offer_code.minimum_amount_cents.present? && offer_code.minimum_amount_cents > pre_discount

      true
    end

    def auto_renewal_discount_for(offer_code, resolved)
      return nil unless resolved

      case resolved[:type]
      when "percent"
        amount = resolved[:percents].to_i
        return nil unless amount.positive? || (offer_code.tiered? && amount.zero?)
        AutoRenewalDiscount.new(offer_code:, offer_code_amount: amount, offer_code_is_percent: true)
      when "fixed"
        amount = resolved[:cents].to_i
        return nil unless amount.positive?
        AutoRenewalDiscount.new(offer_code:, offer_code_amount: amount, offer_code_is_percent: false)
      end
    end

    def auto_renewal_discount_amount_off_cents(auto_discount, pre_discount_total_cents)
      if auto_discount.offer_code_is_percent
        OfferCode.new(amount_percentage: auto_discount.offer_code_amount).amount_off(pre_discount_total_cents)
      elsif auto_discount.offer_code.once_per_cart?
        auto_discount.offer_code_amount
      else
        OfferCode.new(amount_cents: auto_discount.offer_code_amount).amount_off(renewal_pre_discount_price_cents) * renewal_purchase_quantity
      end
    end

    def auto_renewal_discounted_total_cents(auto_discount, pre_discount_total_cents)
      discounted_total = [pre_discount_total_cents - auto_renewal_discount_amount_off_cents(auto_discount, pre_discount_total_cents), 0].max
      if auto_discount.offer_code.is_cents? && auto_discount.offer_code.once_per_cart? && discounted_total.positive?
        discounted_total = [discounted_total, link.currency["min_price"]].max
      end
      discounted_total
    end

    def cached_tiered_pwyw_renewal_pre_discount_total_cents
      discount = original_purchase.purchase_offer_code_discount
      return nil unless discount&.offer_code&.tiered? && discount.offer_code_is_percent

      cached_percent = discount.offer_code_amount.to_i
      cached_pre_discount_total_cents = discount.pre_discount_minimum_price_cents * renewal_purchase_quantity
      discounted_base_total_cents = (cached_pre_discount_total_cents * (1 - cached_percent / 100.0)).round
      return nil unless original_purchase.displayed_price_cents > discounted_base_total_cents

      return original_purchase.displayed_price_cents if cached_percent.zero?
      return original_purchase.displayed_price_cents if cached_percent >= 100

      (original_purchase.displayed_price_cents / (1 - cached_percent / 100.0)).round
    end

    def renewal_pre_discount_price_cents
      original_purchase.minimum_paid_price_cents_per_unit_before_discount
    end

    def renewal_purchase_quantity
      original_purchase.quantity || 1
    end

    def reuse_original_discount_on_next_charge?
      return false unless discount_applies_to_next_charge? && original_purchase
      return false if original_renewal_offer_code&.tiered?
      return false if original_purchase.offer_code&.deleted? &&
        original_purchase.purchase_offer_code_discount.present? &&
        original_purchase.purchase_offer_code_discount&.offer_code_amount.to_i.zero?

      original_purchase.purchase_offer_code_discount.present? || original_purchase.offer_code.present?
    end

    def original_renewal_offer_code
      original_purchase.purchase_offer_code_discount&.offer_code || original_purchase.offer_code
    end

    def installment_plans_cannot_be_cancelled_by_buyer
      return unless is_installment_plan?
      return unless cancelled_at_changed?(from: nil)
      # An admin cancel runs on the buyer's behalf (support request), not from the buyer's
      # manage page, so it stays allowed; buyers still cannot cancel plans themselves.
      return if cancelled_by_admin?

      errors.add(:base, "Installment plans cannot be cancelled by the customer") if cancelled_by_buyer?
    end

    def must_have_payment_option
      errors.add(:base, "Subscription must have at least one PaymentOption") if payment_options.blank?
    end

    def successful_purchases
      is_test_subscription ? purchases.test_successful : purchases.successful
    end

    def last_successful_not_reversed_or_refunded_charge_at
      last_successful_not_reversed_or_refunded_charge&.succeeded_at
    end

    def tier_price
      return nil unless original_purchase.link.is_tiered_membership? && tier.present?
      tier.prices.alive.is_buy.find_by(recurrence:)
    end

    def create_purchase_event(purchase, template_purchase: nil)
      original_purchase_event = Event.find_by(purchase_id: (template_purchase || original_purchase).id)
      return nil if original_purchase_event.nil?

      purchase_event = original_purchase_event.dup
      purchase_event.assign_attributes(
        purchase_id: purchase.id,
        is_recurring_subscription_charge: !purchase.is_original_subscription_purchase && !purchase.is_upgrade_purchase,
        purchase_state: purchase.purchase_state,
        price_cents: purchase.price_cents,
        card_visual: purchase.card_visual,
        card_type: purchase.card_type,
        billing_zip: purchase.zip_code,
        email: nil
      )

      purchase_event.save!
      purchase_event
    end

    def fetch_last_payment_option
      payment_options.alive.last
    end

    def set_vat_id_for_purchase(purchase)
      purchase.business_vat_id = business_vat_id if business_vat_id.present?
    end

    def schedule_member_cancellation_workflow_jobs
      return if alive? || !cancelled?

      workflows = seller.workflows.alive.seller_or_product_or_variant_type
      workflows.each do |workflow|
        next unless workflow.member_cancellation_trigger?
        next unless workflow.applies_to_purchase?(original_purchase)

        workflow.installments.alive.each do |installment|
          installment_rule = installment.installment_rule
          next if installment_rule.nil?

          SendWorkflowInstallmentWorker.perform_at(deactivated_at + installment_rule.delayed_delivery_time,
                                                   installment.id, installment_rule.version, nil, nil, nil, id)
        end
      end
    end

    def terminate_by
      paid_through = end_time_of_last_paid_period || created_at
      paid_through + ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE
    end

    def next_event_at(event_type, time)
      return if time.nil?

      cached_subscription_events.detect { |event| event.event_type.to_s == event_type.to_s && event.occurred_at > time }&.occurred_at
    end

    def cached_subscription_events
      @_cached_subscription_events ||= subscription_events.order(occurred_at: :asc).to_a
    end

    def enable_mor_fee
      self.mor_fee_applicable = true
    end

    def end_indian_card_mandate_hold
      self.indian_card_mandate_hold_pending = false
    end

    def held_indian_card_mandate_unchanged?(card, mandate)
      indian_card_mandate_held? && credit_card_to_charge&.id == card.id && stripe_mandate_id == mandate.id
    end

    # Fetches the SetupIntent: it must be the one that created this mandate, for this subscription, in this currency.
    def held_indian_card_setup_intent_matches?(card, mandate, currency)
      return false if card.stripe_setup_intent_id.blank?

      setup_intent = ChargeProcessor.get_setup_intent(renewal_merchant_account, card.stripe_setup_intent_id)
      setup_intent.present? &&
        setup_intent.mandate == mandate.id &&
        mandate.id == stripe_mandate_id &&
        setup_intent.metadata[:gumroad_subscription_id] == external_id &&
        setup_intent.card_mandate_options&.currency.to_s.downcase == currency
    end

    def assign_seller
      self.seller_id = link.user_id
    end

    def update_original_purchase_audience_member_details
      original_purchase&.schedule_audience_member_refresh
    end

    def cancel_pending_membership_changes
      # Capture the IDs now so a later restart cannot lose its own payment.
      purchases.in_progress.select(&:membership_card_action).each do |payment|
        after_commit do
          payment.with_lock do
            next unless payment.in_progress? && !payment.pending_processor_settlement? && !payment.approved_membership_purchase_id

            unless payment.cancel_charge_intent
              after_commit { ReconcileMembershipPaymentJob.perform_async(payment.id) }
            end
          end
        end
      end
    end

    def sync_inventory_counter_caches_for_purchases
      previous_deactivated_at, new_deactivated_at = saved_change_to_deactivated_at
      sign = if previous_deactivated_at.nil? && new_deactivated_at.present?
        -1
      elsif previous_deactivated_at.present? && new_deactivated_at.nil?
        1
      else
        0
      end
      return if sign.zero?

      # Once the paid plan releases its seats, the pending plan must hold them in full.
      if sign.negative?
        purchases.is_pending_replacement.each do |plan|
          next unless plan.pending_inventory_overlap

          plan.pending_inventory_overlap = nil
          plan.save!(validate: false)
        end
      end

      flag = Purchase.flag_mapping["flags"]
      counting_states_sql = Purchase::COUNTS_TOWARDS_INVENTORY_STATES.map { |s| ActiveRecord::Base.connection.quote(s) }.join(",")
      pending_ids = Purchase.inventory_pending_create_commit_ids.to_a
      pending_clause = pending_ids.any? ? "AND p.id NOT IN (#{pending_ids.map(&:to_i).join(",")})" : ""
      qualifying_purchase_conditions = <<~SQL.squish
        p.subscription_id = #{id.to_i}
        AND p.purchase_state IN (#{counting_states_sql})
        AND (p.flags IS NULL OR p.flags & #{flag[:is_additional_contribution]} = 0)
        AND (p.flags & #{flag[:is_archived_original_subscription_purchase]} = 0 AND p.flags & #{flag[:is_pending_replacement]} = 0)
        AND (p.flags & #{flag[:is_original_subscription_purchase]} != 0 OR p.flags & #{flag[:is_gift_receiver_purchase]} != 0)
        #{pending_clause}
      SQL

      ActiveRecord::Base.connection.execute(<<~SQL.squish)
        UPDATE base_variants bv
        INNER JOIN (
          SELECT bvp.base_variant_id AS id, SUM(p.quantity) AS total
          FROM base_variants_purchases bvp
          INNER JOIN purchases p ON p.id = bvp.purchase_id
          WHERE #{qualifying_purchase_conditions}
          GROUP BY bvp.base_variant_id
        ) t ON t.id = bv.id
        SET bv.sales_count_for_inventory_cache = bv.sales_count_for_inventory_cache + (#{sign} * t.total)
      SQL

      ActiveRecord::Base.connection.execute(<<~SQL.squish)
        UPDATE links l
        INNER JOIN (
          SELECT p.link_id AS id, SUM(p.quantity) AS total
          FROM purchases p
          WHERE #{qualifying_purchase_conditions}
          GROUP BY p.link_id
        ) t ON t.id = l.id
        SET l.sales_count_for_inventory_cache = l.sales_count_for_inventory_cache + (#{sign} * t.total)
      SQL
    end
end
