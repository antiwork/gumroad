# frozen_string_literal: true

class Purchase < ApplicationRecord
  has_paper_trail

  include Rails.application.routes.url_helpers
  include ActionView::Helpers::DateHelper, CurrencyHelper, ProductsHelper, PurchaseErrorCode,
          ExternalId, JsonData, TimestampScopes, Accounting, Blockable, CardCountrySource, Targeting,
          Refundable, Reviews, PingNotification, Searchable, Risk, ChargebackRingSignal, YoungAccountBasketHold,
          CreatorAnalyticsCallbacks, FlagShihTzu, AfterCommitEverywhere, CompletionHandler, Integrations,
          ChargeEventsHandler, AudienceMember, Reportable, Recommended, CustomFields, Charge::Disputable,
          Charge::Chargeable, Charge::Refundable, DisputeWinCredits, Order::Orderable, Paypal, Receipt, UnusedColumns, SecureExternalId,
          ChargeProcessable, LuluPrinting

  extend PreorderHelper
  extend ProductsHelper

  unused_columns :custom_fields

  # If a sku-enabled product has no skus (i.e. the product has no variants), then the sku id of the purchase will be "pid_#{external_product_id}".
  SKU_ID_PREFIX_FOR_PRODUCT_WITH_NO_SKUS = "pid_"

  # Gumroad's fees per transaction
  GUMROAD_DISCOVER_EXTRA_FEE_PER_THOUSAND = 100

  GUMROAD_FLAT_FEE_PER_THOUSAND = 100
  GUMROAD_DISCOVER_FEE_PER_THOUSAND = 300
  GUMROAD_FIXED_FEE_CENTS = 50
  PROCESSOR_FEE_PER_THOUSAND = 29
  PROCESSOR_FIXED_FEE_CENTS = 30
  # What a seller keeps of a sale at the lowest price, $0.99.
  LOWEST_PRICE_PAYMENT_CENTS = 6
  # Brazilian IOF (3.5%) on Pix that leaves Brazil. This constant is the RECOVERY fee, billed
  # only when Gumroad absorbed the tax (Gumroad-held account, amount_includes_iof=always).
  # Direct charge to a connected account: no Gumroad cost, so no fee — whether or not IOF
  # applied. Different question from PreparePaymentIntentService#pix_iof_applies? (tax exists
  # vs who paid it). Seller absorbs it.
  PIX_IOF_FEE_PER_THOUSAND = 35

  MAX_PRICE_RANGE = (-2_147_483_647..2_147_483_647)
  BUYER_CURRENCY_QUOTE_ROUNDING_SLACK_CENTS = 5
  UNFINISHED_PURCHASE_RETRY_BLOCK = 15.minutes
  FAILED_PAYMENT_INTENT_RECHECK_LIMIT = 3

  CHARGED_SUCCESS_STATES = %w[preorder_authorization_successful successful]
  NON_GIFT_SUCCESS_STATES = CHARGED_SUCCESS_STATES.dup.push("not_charged")
  ALL_SUCCESS_STATES = NON_GIFT_SUCCESS_STATES.dup.push("gift_receiver_purchase_successful")
  ALL_SUCCESS_STATES_INCLUDING_TEST = ALL_SUCCESS_STATES.dup.push("test_successful")
  ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH = ALL_SUCCESS_STATES.dup - ["preorder_authorization_successful"]
  ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH_AND_GIFT = ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH.dup - ["gift_receiver_purchase_successful"]
  COUNTS_REVIEWS_STATES = %w[successful gift_receiver_purchase_successful not_charged]

  # Every terminal state a line item can reach at checkout time that means it bought nothing. The
  # mirror of ALL_SUCCESS_STATES: an ordinary decline lands in `failed`, a declined preorder card
  # authorization in `preorder_authorization_failed`, and an uncreatable giftee purchase in
  # `gift_receiver_purchase_failed`. `preorder_concluded_unsuccessfully` is deliberately absent —
  # it is reached when a preorder is released and charged, long after checkout.
  CHECKOUT_FAILURE_STATES = %w[failed preorder_authorization_failed gift_receiver_purchase_failed].freeze

  # States proving a line item was served at checkout. Both concluded-preorder states belong here
  # even though one is a later failure: they are reachable only from
  # `preorder_authorization_successful`, so their presence is evidence the authorization succeeded.
  # Without them a preorder that concludes before its sibling fails looks like it never succeeded.
  CHECKOUT_SUCCESS_STATES = (ALL_SUCCESS_STATES + %w[preorder_concluded_successfully preorder_concluded_unsuccessfully]).freeze

  # States that can change an order's partial-success answer. `in_progress` is deliberately absent:
  # it counts as neither side of the predicate, so entering it can only cost a no-op job.
  ORDER_OUTCOME_STATES = (ALL_SUCCESS_STATES_INCLUDING_TEST + CHECKOUT_FAILURE_STATES).freeze

  ACTIVE_SALES_SEARCH_OPTIONS = {
    state: NON_GIFT_SUCCESS_STATES,
    exclude_refunded_except_subscriptions: true,
    exclude_unreversed_chargedback: true,
    exclude_non_original_subscription_purchases: true,
    exclude_deactivated_subscriptions: true,
    exclude_bundle_product_purchases: true,
    exclude_commission_completion_purchases: true,
  }.freeze

  # State "preorder_concluded_successfully" and filter `exclude_non_successful_preorder_authorizations` need to be included
  # to be able to return preorders from the time they were created instead of when they were concluded.
  # https://github.com/gumroad/web/pull/17699
  CHARGED_SALES_SEARCH_OPTIONS = {
    state: CHARGED_SUCCESS_STATES + ["preorder_concluded_successfully"],
    exclude_giftees: true,
    exclude_refunded: true,
    exclude_unreversed_chargedback: true,
    exclude_non_successful_preorder_authorizations: true,
    exclude_bundle_product_purchases: true,
    exclude_commission_completion_purchases: true,
  }.freeze

  attr_json_data_accessor :locale, default: -> { "en" }
  # Where a GDPR erasure run leaves the browser GUIDs of a guest buyer whose GUID steps it could not
  # finish, because that same run nulls the `browser_guid` column they came from. A rerun reads them
  # to retry those steps and the run that finishes them drops the key; the key's presence is itself
  # the marker that work is still owed. Read and written in bulk by GdprBuyerErasureService, so there
  # is no accessor here: it would only ever see a single row at a time.
  GDPR_BROWSER_GUIDS_KEY = "gdpr_browser_guids"
  attr_json_data_accessor :card_country_source
  attr_json_data_accessor :chargeback_reason
  attr_json_data_accessor :perceived_price_cents
  # Pay-what-you-want only: one unit of the buyer's chosen price, before discounts and tip.
  attr_json_data_accessor :pre_discount_unit_price_cents
  attr_json_data_accessor :recommender_model_name
  attr_json_data_accessor :custom_fee_per_thousand
  attr_json_data_accessor :last_content_page_id
  attr_json_data_accessor :default_offer_code_id
  attr_json_data_accessor :printed_bundle_variant_ids
  # Buyer-presentment purchases only: the canonical USD gross the dispute-loss balance
  # debit actually booked. Snapshotted at debit time so the dispute-won re-credit books
  # exactly the same amount, even when refunds land between the debit and the win.
  attr_json_data_accessor :presentment_dispute_debited_gross_cents
  # Why `can_contact` is false. Only `BUYER_UNSUBSCRIBE`/`SPAM_REPORT` are first-party consent;
  # a restore must never reverse those, only `INHERITED`.
  attr_json_data_accessor :can_contact_reason
  # Collab products: the direct affiliate who referred the sale, credited ON TOP of the collaborator
  # (who stays in `affiliate`). `affiliate_credit_cents` then holds the sum of both credits, so every
  # seller-side net (price - fee - affiliate_credit_cents) stays right; the direct affiliate's own
  # part is `direct_affiliate_credit_cents`.
  attr_json_data_accessor :direct_affiliate_id
  attr_json_data_accessor :direct_affiliate_credit_cents
  attr_json_data_accessor :direct_affiliate_basis_points
  attr_json_data_accessor :collaborator_basis_points
  # When the buyer ticked the two Product::WithdrawalConsent statements, and which wording they saw.
  attr_json_data_accessor :withdrawal_consent_at
  attr_json_data_accessor :withdrawal_consent_version
  # What a non-USD PayPal capture charged, in that currency; see Purchase::PaypalChargeCurrencySnapshot.
  attr_json_data_accessor :paypal_charge_currency_amounts
  # When a buyer gave this purchase to another account from their Library; see `transferred_to_another_user?`.
  attr_json_data_accessor :library_transferred_at
  # Tax-inclusive prices only: the tax inside the listed price that a business with a valid tax ID did
  # not pay, in USD cents, and its rate.
  attr_json_data_accessor :business_tax_removed_cents, default: 0
  attr_json_data_accessor :business_tax_removed_rate
  # Membership change charges only: the original purchase from before the change, so a payment that
  # fails later can put the member back on it.
  attr_json_data_accessor :previous_original_purchase_id
  attr_json_data_accessor :membership_card_action
  # The new card of this payment replaces the card of the membership (and of the account) only when the bank approves.
  attr_json_data_accessor :membership_card_awaiting_approval
  attr_json_data_accessor :membership_mandate_awaiting_approval
  attr_json_data_accessor :account_card_awaiting_approval
  attr_json_data_accessor :reauthorize_mandate_on_restart
  attr_json_data_accessor :pending_membership_purchase_id
  attr_json_data_accessor :pending_inventory_overlap
  attr_json_data_accessor :approved_membership_purchase_id
  attr_json_data_accessor :reactivated_membership
  attr_json_data_accessor :membership_change_canceled_before_approval
  attr_json_data_accessor :replaced_membership_cancellation
  attr_json_data_accessor :replaced_plan_change_ids

  CAN_CONTACT_REASON_BUYER_UNSUBSCRIBE = "buyer_unsubscribe"
  CAN_CONTACT_REASON_SPAM_REPORT = "spam_report"
  CAN_CONTACT_REASON_INHERITED = "inherited"

  alias_attribute :total_transaction_cents_usd, :total_transaction_cents

  belongs_to :link, optional: true
  has_one :url_redirect
  has_one :gift_given, class_name: "Gift", foreign_key: :gifter_purchase_id
  has_one :gift_received, class_name: "Gift", foreign_key: :giftee_purchase_id
  has_one :license
  has_one :shipment
  belongs_to :purchaser, class_name: "User", optional: true
  belongs_to :seller, class_name: "User", optional: true
  belongs_to :credit_card, optional: true
  belongs_to :subscription, optional: true
  belongs_to :price, optional: true
  has_many :events
  has_many :refunds
  has_many :ping_deliveries
  # Only refunds whose money actually left our account (see Refund.effective). Every
  # financial, tax, and reporting query that sums "how much of this purchase was
  # refunded" must go through this association, so a refund that failed after
  # acceptance and was reversed is treated the same way everywhere.
  has_many :effective_refunds, -> { effective }, class_name: "Refund"
  has_many :disputes
  belongs_to :offer_code, optional: true
  belongs_to :preorder, optional: true
  belongs_to :zip_tax_rate, optional: true
  belongs_to :merchant_account, optional: true
  has_many :comments, as: :commentable
  has_many :media_locations
  has_one :processor_payment_intent
  has_one :commission_as_deposit, class_name: "Commission", foreign_key: :deposit_purchase_id
  # Commission persists this link after processing, so saving a failed completion must not attach it.
  has_one :commission_as_completion, class_name: "Commission", foreign_key: :completion_purchase_id,
                                     inverse_of: :completion_purchase, autosave: false
  has_one :utm_link_driven_sale
  has_one :utm_link, through: :utm_link_driven_sale

  has_many :balance_transactions
  belongs_to :purchase_success_balance, class_name: "Balance", optional: true
  belongs_to :purchase_chargeback_balance, class_name: "Balance", optional: true
  belongs_to :purchase_refund_balance, class_name: "Balance", optional: true

  has_and_belongs_to_many :variant_attributes, class_name: "BaseVariant"
  has_many :base_variants_purchases, class_name: "BaseVariantsPurchase" # used for preloading variant ids without having to also query their records
  # Keep this as the only `has_one :call`. A second declaration drops autosave, and
  # Rails 7.2 then reports nested call errors as "Call is invalid" instead of the
  # slot-availability message checkout shows the buyer.
  has_one :call, autosave: true

  # The credit of `affiliate` (the collaborator on a collab product). A direct affiliate credited on
  # the same purchase has its own row, `direct_affiliate_credit`.
  has_one :affiliate_credit, -> { where(is_direct_affiliate_credit: false) }
  has_one :direct_affiliate_credit, -> { where(is_direct_affiliate_credit: true) }, class_name: "AffiliateCredit"
  has_many :affiliate_partial_refunds
  belongs_to :affiliate, optional: true

  has_one :purchase_sales_tax_info
  has_one :purchase_taxjar_info
  has_one :recommended_purchase_info, dependent: :destroy
  has_one :purchase_wallet_type
  has_one :purchase_payment_flow, dependent: :destroy, validate: false
  has_one :purchase_url_parameter, autosave: true, dependent: :destroy
  has_one :purchase_offer_code_discount
  has_one :purchasing_power_parity_info, dependent: :destroy
  has_one :upsell_purchase, dependent: :destroy
  has_one :purchase_refund_policy, dependent: :destroy
  has_one :refund_request, class_name: "PurchaseRefundRequest", dependent: :destroy
  has_one :order_purchase, dependent: :destroy
  has_one :order, through: :order_purchase, dependent: :destroy
  has_one :charge_purchase, dependent: :destroy
  has_one :charge, through: :charge_purchase, dependent: :destroy
  has_one :purchase_presentment, dependent: :destroy
  has_one :charge_presentment, through: :purchase_presentment
  has_one :early_fraud_warning, dependent: :destroy
  has_one :tip, dependent: :destroy

  has_many :purchase_integrations
  has_many :live_purchase_integrations, -> { alive }, class_name: "PurchaseIntegration"
  has_many :active_integrations, through: :live_purchase_integrations, source: :integration
  has_many :consumption_events

  has_many :product_purchase_records, class_name: "BundleProductPurchase", foreign_key: :bundle_purchase_id
  has_many :product_purchases, through: :product_purchase_records
  has_one :bundle_purchase_record, class_name: "BundleProductPurchase", foreign_key: :product_purchase_id
  has_one :bundle_purchase, through: :bundle_purchase_record, source: :bundle_purchase

  # Normal purchase state transitions:
  #
  # in_progress  →  successful
  #     ↓
  #   failed
  #
  #
  # Test purchases:
  #
  # in_progress  →  test_successful
  #
  #              →  test_preorder_successful
  #
  #
  # Preorders:
  #
  # in_progress  →  preorder_authorization_successful  →  preorder_concluded_successfully
  #      ↓                                            ↓
  # preorder_authorization_failed          preorder_concluded_unsuccessfully
  #
  # There are two purchases associated with each preorder: one at the time of the preorder
  # authorization that goes through the above state machine. The second for when the
  # preorder is released and the card is actually charged  once the product is released.
  # The second purchase goes through the normal purchase state machine and transition
  # to successful it moves the preorder purchase to 'preorder_concluded_successfully'.
  #
  # Giftee purchases:
  #
  # in_progress  →  gift_receiver_purchase_successful
  #      ↓
  #   gift_receiver_purchase_failed
  #
  # Gift purchases use a normal purchase and a giftee purchase: the gifter's
  # purchase triggers the creation of the giftee purchase, which always has
  # price=0.
  # The gifter will receive a receipt, but the seller's emails and the webhooks
  # will all use the giftee's email.
  #
  # Subscription purchases:
  #
  # (a) Initial purchase of a product without a free trial: Follows the normal purchase
  # state transitions.
  #
  # (b) Initial purchase of a product with free trials enabled:
  #
  # in_progress  →  not_charged
  #     ↓
  #   failed
  #
  # (c) Upgrading or downgrading a subscription: Generates a new "original" subscription
  # purchase with a "not_charged" state
  #
  # in_progress  →  not_charged
  #     ↓
  #   failed

  state_machine :purchase_state, initial: :in_progress do
    before_transition in_progress: any, do: :zip_code_from_geoip

    after_transition any => %i[successful not_charged gift_receiver_purchase_successful test_successful], :do => :create_artifacts_and_send_receipt!, unless: lambda { |purchase|
      purchase.skip_fulfillment?
    }
    after_transition any => %i[successful not_charged], :do => :schedule_subscription_jobs, if: lambda { |purchase|
      purchase.link.is_recurring_billing && !purchase.skip_fulfillment?
    }
    after_transition any => %i[successful not_charged gift_receiver_purchase_successful], :do => :schedule_rental_expiration_reminder_emails, if: lambda { |purchase|
      purchase.is_rental
    }
    after_transition any => %i[successful not_charged gift_receiver_purchase_successful], :do => :schedule_workflow_jobs, if: lambda { |purchase|
      purchase.seller.has_workflows? && !purchase.skip_fulfillment?
    }
    after_transition any => %i[successful not_charged test_successful], :do => :notify_seller!, unless: lambda { |purchase|
      purchase.skip_fulfillment?
    }
    after_transition any => %i[successful not_charged], do: :notify_affiliate!, if: lambda { |purchase|
      purchase.affiliate.present? && !purchase.skip_fulfillment?
    }
    after_transition any => %i[successful not_charged], do: :create_product_affiliate, if: lambda { |purchase|
      purchase.affiliate.present? && purchase.affiliate.global? && !purchase.skip_fulfillment?
    }
    after_transition any => :failed, :do => :ban_fraudulent_buyer_browser_guid!
    after_transition any => :failed, :do => :ban_card_testers!
    after_transition any => :failed, :do => :block_purchases_on_product!, if: lambda { |purchase| purchase.price_cents.nonzero? && !purchase.is_recurring_subscription_charge }
    after_transition any => :failed, :do => :flag_seller_based_on_recent_failures!, if: lambda { |purchase| purchase.price_cents.nonzero? }
    after_transition any => :failed, :do => :ban_buyer_on_fraud_related_error_code!
    after_transition any => :failed, :do => :suspend_buyer_on_fraudulent_card_decline!
    after_transition any => :failed, :do => :send_failure_email
    # Several failure paths (client-confirm webhooks, the stuck-purchase sync) call mark_failed!
    # directly instead of going through Purchase::MarkFailedService.
    after_transition any => :failed, :do => :fail_gift_legs!, if: :is_gift_sender_purchase?

    after_transition any => %i[preorder_authorization_successful successful not_charged preorder_concluded_unsuccessfully], :do => :queue_product_cache_invalidation
    after_transition any => %i[successful preorder_authorization_successful], :do => :touch_variants_if_limited_quantity, unless: lambda { |purchase|
      purchase.skip_fulfillment?
    }
    after_transition any => %i[successful not_charged preorder_authorization_successful], :do => :update_product_search_index!, unless: lambda { |purchase|
      purchase.skip_fulfillment?
    }
    after_transition any => %i[successful not_charged], do: :delete_failed_purchases_count
    after_transition any => %i[successful gift_receiver_purchase_successful not_charged], do: :transcode_product_videos, if: lambda { |purchase|
      purchase.link.transcode_videos_on_purchase? && !purchase.skip_fulfillment? }
    after_transition any => %i[successful gift_receiver_purchase_successful preorder_authorization_successful
                               test_successful test_preorder_successful not_charged], :do => :send_notification_webhook, unless: lambda { |purchase|
                                                                                                                                   purchase.skip_fulfillment?
                                                                                                                                 }
    after_transition any => :successful, :do => :block_fraudulent_free_purchases!
    after_transition any => :successful, :do => :hold_for_young_account_basket!
    after_transition any => :successful, :do => :create_lulu_print_jobs
    after_transition any => %i[successful not_charged gift_receiver_purchase_successful], :do => :schedule_order_review_reminder
    after_transition any => NON_GIFT_SUCCESS_STATES.map(&:to_sym), :do => :schedule_indian_card_mandate_registration_check
    after_transition any => any, :do => :log_transition

    # normal purchase transitions:

    event :mark_successful do
      transition %i[in_progress] => :successful,
                 if: ->(purchase) { !purchase.is_preorder_authorization && !purchase.is_gift_receiver_purchase }
    end

    event :mark_failed do
      transition in_progress: :failed, if: ->(purchase) { !purchase.is_preorder_authorization }
    end

    # giftee purchase transitions:

    event :mark_gift_receiver_purchase_successful do
      transition in_progress: :gift_receiver_purchase_successful, if: ->(purchase) { purchase.is_gift_receiver_purchase }
    end

    event :mark_gift_receiver_purchase_failed do
      transition in_progress: :gift_receiver_purchase_failed, if: ->(purchase) { purchase.is_gift_receiver_purchase }
    end

    # preorder authorization transitions:

    event :mark_preorder_authorization_successful do
      transition in_progress: :preorder_authorization_successful, if: ->(purchase) { purchase.is_preorder_authorization }
    end

    event :mark_preorder_authorization_failed do
      transition in_progress: :preorder_authorization_failed, if: ->(purchase) { purchase.is_preorder_authorization }
    end

    event :mark_preorder_concluded_successfully do
      transition preorder_authorization_successful: :preorder_concluded_successfully
    end

    event :mark_preorder_concluded_unsuccessfully do
      transition preorder_authorization_successful: :preorder_concluded_unsuccessfully
    end

    event :mark_test_successful do
      transition in_progress: :test_successful
    end

    event :mark_test_preorder_successful do
      transition in_progress: :test_preorder_successful
    end

    state :successful do
      validate { |purchase| purchase.send(:financial_transaction_validation) }
      # Read http://rdoc.info/github/pluginaweek/state_machine/master/StateMachine/Integrations/ActiveRecord
      # section "Validations" for why this validator is called in this way.
    end

    # updating subscription transitions. `not_charged` state is used when upgrading
    # subscriptions. Newly-created "original subscription purchases" are never charged,
    # but are simply used as a template for charges going forward.

    event :mark_not_charged do
      transition any => :not_charged
    end
  end

  stripped_fields :email, remove_duplicate_spaces: false, nilify_blanks: false, transform: -> { _1.downcase }, if: -> { email.present? && email_changed? }

  validate :must_have_valid_email
  validate :not_double_charged, on: :create
  validate :seller_is_link_user
  validate :free_trial_purchase_set_correctly, on: :create
  validate :gift_purchases_cannot_be_on_installment_plans
  %w[seller price_cents total_transaction_cents fee_cents].each do |f|
    validates f.to_sym, presence: true
  end
  # address exists for products that require shipping and not recurring purchase and preorders that are not physical
  # this ensures preorders that require shipping at a later date will pass this validation
  %w[full_name street_address country state zip_code city].each do |f|
    validates f.to_sym, presence: true, on: :create,
                        if: -> { !is_applying_plan_change && (link.is_physical || (require_shipping? && !is_recurring_subscription_charge && !is_preorder_charge?)) }
    validates f.to_sym, presence: true, on: :update,
                        if: -> { !is_applying_plan_change && is_updated_original_subscription_purchase && (link.is_physical || require_shipping?) && !is_recurring_subscription_charge && !is_preorder_charge? }
  end
  validates :call, presence: true, if: -> { link.native_type == Link::NATIVE_TYPE_CALL && !is_recurring_subscription_charge }
  validates_inclusion_of :recommender_model_name, in: RecommendedProductsService::MODELS, allow_nil: true
  validates :purchaser, presence: true, if: -> { is_gift_receiver_purchase && gift&.is_recipient_hidden? }
  validates :custom_fee_per_thousand, allow_nil: true, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 1000 }

  # before_create instead of validate since we want to persist the purchases that fail these.
  before_create :product_is_sellable
  before_create :free_product_ip_address_is_not_blocked
  before_create :product_is_not_blocked
  before_create :validate_purchase_type
  before_create :variants_available
  before_create :variants_satisfied
  before_create :sold_out
  before_create :validate_offer_code
  before_create :price_not_too_low
  before_create :price_not_too_high
  before_create :perceived_price_cents_matches_price_cents
  before_create :validate_subscription
  before_create :validate_shipping
  before_create :validate_sanctioned_location
  before_create :validate_quantity
  before_create :assign_is_multiseat_license
  before_create :check_for_fraud
  before_create :record_printed_edition
  before_create :record_lulu_copies
  before_create :evaluate_chargeback_ring_signal
  before_create :toggle_off_can_contact_if_buyer_has_unsubscribed

  before_save :assign_default_rental_expired
  before_save :truncate_referrer
  # A single-row claim writes purchaser on this row only. Member rows are what the library
  # and the app list, and they still have the nil purchaser copied at creation.
  after_save :attach_unclaimed_bundle_product_purchases, if: :saved_change_to_purchaser_id?
  # Inside the save, so lifting a buyer opt-out is ordered against retiring that seller's newsletter.
  after_save :fence_lifted_buyer_opt_out, if: :lifted_buyer_opt_out?
  after_save :mirror_buyer_opt_out, if: :new_buyer_opt_out?

  # A bundle creates its artifacts with another save before commit.
  after_save if: -> { saved_change_to_purchase_state?(to: "successful") && price_cents.to_i.positive? } do
    AfterCommitEverywhere.after_commit { submit_products_after_first_sale }
  end

  after_commit :enqueue_update_sales_related_products_infos_job, if: -> (purchase) {
    purchase.purchase_state_previously_changed? && purchase.purchase_state == "successful"
  }

  after_commit :enqueue_high_volume_fee_eligibility_refresh, if: -> (purchase) {
    purchase.purchase_state_previously_changed? && purchase.purchase_state == "successful"
  }

  after_commit :enqueue_annual_high_volume_fee_eligibility_refresh, if: -> (purchase) {
    purchase.stripe_refunded_previously_changed? ||
      (purchase.purchase_state_previously_changed? && purchase.purchase_state == "successful")
  }

  # Refunds and failed-refund reversals flip stripe_refunded without touching
  # purchase_state. Refresh synchronously: async would let a sale land on the stale
  # cached rate until the low queue drains. Cheap because refunds are rare.
  after_commit :refresh_high_volume_fee_eligibility, if: -> (purchase) {
    purchase.stripe_refunded_previously_changed?
  }

  before_save :schedule_product_search_refresh_after_refund

  after_commit :enqueue_record_order_charge_outcome, if: -> (purchase) {
    purchase.purchase_state_previously_changed? &&
      ORDER_OUTCOME_STATES.include?(purchase.purchase_state)
  }

  after_commit :enqueue_meta_conversion_event, if: -> (purchase) {
    purchase.purchase_state_previously_changed? && purchase.purchase_state == "successful"
  }

  after_create :mark_inventory_new_in_txn
  before_save :snapshot_inventory_pre_save_state
  after_commit :sync_inventory_counter_caches_on_create, on: :create
  # Telemetry + containment for the chargeback-ring signal (see Purchase::ChargebackRingSignal).
  # after_commit because the evaluation runs in a before_create and the row (refused or not)
  # must exist before the telemetry row can reference it.
  after_commit :record_chargeback_ring_signal, on: :create
  after_commit :sync_inventory_counter_cache_for_state_change, on: :update
  after_commit :sync_inventory_counter_cache_for_destroy, on: :destroy
  after_commit :auto_delete_single_use_offer_code, on: :create, if: -> { successful? && offer_code.present? }
  after_rollback :reset_inventory_pre_save_snapshot
  after_rollback :clear_inventory_pending_create_commit_id
  before_destroy :capture_inventory_state_before_destroy

  COUNTS_TOWARDS_INVENTORY_STATES = %w[preorder_authorization_successful in_progress successful not_charged].freeze

  def counts_towards_inventory?
    Purchase.counts_towards_inventory_for?(
      purchase_state:,
      flags:,
      subscription_id:,
      subscription_deactivated_at: subscription_id.present? ? subscription&.deactivated_at : nil,
    )
  end

  def self.counts_towards_inventory_for?(purchase_state:, flags:, subscription_id:, subscription_deactivated_at:)
    return false unless COUNTS_TOWARDS_INVENTORY_STATES.include?(purchase_state)

    raw_flags = flags.to_i
    additional_contribution_bit = flag_mapping["flags"][:is_additional_contribution]
    original_sub_bit = flag_mapping["flags"][:is_original_subscription_purchase]
    gift_receiver_bit = flag_mapping["flags"][:is_gift_receiver_purchase]
    archived_original_bit = flag_mapping["flags"][:is_archived_original_subscription_purchase]

    return false if raw_flags & additional_contribution_bit != 0
    reserved = raw_flags & flag_mapping["flags"][:is_pending_replacement] != 0
    return false if raw_flags & archived_original_bit != 0 && !reserved

    if subscription_id.present?
      is_original = raw_flags & original_sub_bit != 0
      is_gift_receiver = raw_flags & gift_receiver_bit != 0
      return false unless is_original || is_gift_receiver
      return false if subscription_deactivated_at.present? && !reserved
    end

    true
  end

  def self.skip_inventory_counter_callbacks
    Thread.current[:skip_purchase_inventory_callbacks] = true
    yield
  ensure
    Thread.current[:skip_purchase_inventory_callbacks] = false
  end

  def self.skip_inventory_counter_callbacks?
    Thread.current[:skip_purchase_inventory_callbacks] == true
  end

  def self.inventory_pending_create_commit_ids
    Thread.current[:inventory_pending_create_commit_ids] ||= Set.new
  end

  def mark_inventory_new_in_txn
    @inventory_new_in_txn = true
    Purchase.inventory_pending_create_commit_ids << id
  end

  def sync_inventory_counter_caches_on_create
    Purchase.inventory_pending_create_commit_ids.delete(id)
    @inventory_new_in_txn = false
    # The create counts the final state, so a snapshot from a later save in the same
    # transaction must not become the baseline of the next one.
    reset_inventory_pre_save_snapshot
    return if Purchase.skip_inventory_counter_callbacks?
    return unless counts_towards_inventory?
    delta = quantity.to_i
    return if delta.zero?

    variant_ids = variant_attribute_ids
    if variant_ids.any?
      BaseVariant.where(id: variant_ids).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
    end
    if link_id.present?
      Link.where(id: link_id).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
    end
    adjust_inventory_overlap(pending_inventory_overlap, -1) if is_pending_replacement?
  end

  def adjust_inventory_overlap(overlap, direction)
    return unless overlap

    delta = direction * overlap.fetch("seats").to_i
    BaseVariant.where(id: overlap.fetch("variants")).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
    Link.where(id: link_id).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
  end

  def snapshot_inventory_pre_save_state
    return if new_record?
    return if @inventory_pre_save_snapshot

    prev_subscription_id = subscription_id_in_database
    was_pending = flags_in_database.to_i & Purchase.flag_mapping["flags"][:is_pending_replacement] != 0
    @inventory_pre_save_snapshot = {
      purchase_state: purchase_state_in_database,
      flags: flags_in_database,
      overlap: (json_data_in_database&.dig("pending_inventory_overlap") if was_pending),
      subscription_id: prev_subscription_id,
      quantity: quantity_in_database,
      subscription_deactivated_at: prev_subscription_id.present? ? Subscription.where(id: prev_subscription_id).pick(:deactivated_at) : nil,
    }
  end

  def reset_inventory_pre_save_snapshot
    @inventory_pre_save_snapshot = nil
  end

  def clear_inventory_pending_create_commit_id
    Purchase.inventory_pending_create_commit_ids.delete(id) if id.present?
    @inventory_new_in_txn = false
  end

  def sync_inventory_counter_cache_for_state_change
    snapshot = @inventory_pre_save_snapshot
    reset_inventory_pre_save_snapshot
    return if Purchase.skip_inventory_counter_callbacks?
    return unless snapshot
    # Compare with the snapshot, not previous_changes: a second save or a reload in the
    # same transaction replaces previous_changes, and the state change would go uncounted.
    current = { purchase_state:, flags:, subscription_id:, quantity:, overlap: (pending_inventory_overlap if is_pending_replacement?) }
    return if snapshot.slice(*current.keys) == current

    before_counted = Purchase.counts_towards_inventory_for?(
      purchase_state: snapshot[:purchase_state],
      flags: snapshot[:flags],
      subscription_id: snapshot[:subscription_id],
      subscription_deactivated_at: snapshot[:subscription_deactivated_at],
    )
    before_qty = before_counted ? snapshot[:quantity].to_i : 0

    current_subscription_deactivated_at = subscription_id.present? ? Subscription.where(id: subscription_id).pick(:deactivated_at) : nil
    after_counted = Purchase.counts_towards_inventory_for?(
      purchase_state:,
      flags:,
      subscription_id:,
      subscription_deactivated_at: current_subscription_deactivated_at,
    )
    after_qty = after_counted ? quantity.to_i : 0

    # Approval changes the overlap even when the reservation and the final purchase have the same quantity.
    adjust_inventory_overlap(snapshot[:overlap], 1) if before_counted && snapshot[:overlap]
    adjust_inventory_overlap(pending_inventory_overlap, -1) if after_counted && is_pending_replacement?
    delta = after_qty - before_qty
    return if delta.zero?

    variant_ids = variant_attribute_ids
    if variant_ids.any?
      BaseVariant.where(id: variant_ids).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
    end
    if link_id.present?
      Link.where(id: link_id).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
    end
  end

  def capture_inventory_state_before_destroy
    @inventory_was_counting_before_destroy = counts_towards_inventory?
    @inventory_quantity_before_destroy = quantity.to_i
    @inventory_link_id_before_destroy = link_id
    @inventory_variant_ids_before_destroy = variant_attribute_ids.dup
  end

  def sync_inventory_counter_cache_for_destroy
    Purchase.inventory_pending_create_commit_ids.delete(id) if id.present?
    return if Purchase.skip_inventory_counter_callbacks?
    return if @inventory_new_in_txn
    return unless @inventory_was_counting_before_destroy
    adjust_inventory_overlap(pending_inventory_overlap, 1) if is_pending_replacement?
    delta = -@inventory_quantity_before_destroy.to_i
    return if delta.zero?
    variant_ids = @inventory_variant_ids_before_destroy || []
    if variant_ids.any?
      BaseVariant.where(id: variant_ids).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
    end
    if @inventory_link_id_before_destroy.present?
      Link.where(id: @inventory_link_id_before_destroy).update_all("sales_count_for_inventory_cache = sales_count_for_inventory_cache + #{delta}")
    end
  end

  # Entities that store the product price, tax information and transaction price

  # price_cents - Price cents is the cost of the product as seen by the seller, including Gumroad fees.

  # tax_cents - Tax that the seller is responsible for. This amount is remitted to the seller.
  # The tax amount(tax_cents) is either intrinsic or added on to price_cents.
  # This is controlled by the flag was_tax_excluded_from_price and done at the time of processing (see #process!)

  # gumroad_tax_cents - Tax that Gumroad is responsible for. This amount is NOT remitted to the seller.
  # Eg. VAT an EU buyer is charged.

  # shipping_cents - Shipping that is calculated.

  # total_transaction_cents - Total transaction cents is the amount the buyer is charged
  # This amount includes charges that are not within the scope of the seller - like VAT
  # Is equivalent to price_cents + gumroad_tax_cents

  has_flags 1 => :is_additional_contribution,
            2 => :is_refund_chargeback_fee_waived, # Only used for refunds, as chargeback fees are always waived as of now
            3 => :is_original_subscription_purchase,
            4 => :is_preorder_authorization,
            5 => :is_multi_buy,
            6 => :is_gift_receiver_purchase,
            7 => :is_gift_sender_purchase,
            8 => :DEPRECATED_credit_card_zipcode_required,
            9 => :was_product_recommended,
            10 => :chargeback_reversed,
            11 => :was_zipcode_check_performed,
            12 => :is_upgrade_purchase,
            13 => :was_purchase_taxable,
            14 => :was_tax_excluded_from_price,
            15 => :is_rental,
            # Before we introduced the flat 10% fee `was_discover_fee_charged` was set if the discover fee was charged.
            # Now it is set if the improved product placement fee is charged.
            16 => :was_discover_fee_charged,
            17 => :is_archived,
            18 => :is_archived_original_subscription_purchase,
            19 => :is_free_trial_purchase,
            20 => :is_deleted_by_buyer,
            21 => :is_buyer_blocked_by_admin,
            22 => :is_multiseat_license,
            23 => :should_exclude_product_review,
            24 => :is_purchasing_power_parity_discounted,
            25 => :is_access_revoked,
            26 => :is_bundle_purchase,
            27 => :is_bundle_product_purchase,
            28 => :is_part_of_combined_charge,
            29 => :is_commission_deposit_purchase,
            30 => :is_commission_completion_purchase,
            31 => :is_installment_payment,
            # Temporary, per-purchase lock set by Trust & Safety during fraud review;
            # blocks every flow that moves the purchase between accounts:
            # Purchase::ReassignByEmailService, the download-page claim flows
            # (UrlRedirectsController#change_purchaser,
            # UsersController#add_purchase_to_library), and #attach_to_user_and_card.
            # Not a buyer-level block (see is_buyer_blocked_by_admin).
            32 => :is_reassignment_locked,
            33 => :is_indian_card_mandate_registration,
            34 => :indian_card_mandate_missing,
            35 => :indian_card_mandate_inactive,
            36 => :indian_card_mandate_pending,
            # Set on an original subscription purchase whose offer code was applied by a plan change or
            # restart, not carried over from the previous plan. A limited-duration code counts its billing
            # cycles from this purchase (see Subscription#discount_applies_to_next_charge?).
            37 => :is_discount_duration_start,
            # What checkout decided. The seller can change the version's switch after the sale.
            38 => :is_printed_edition_purchase,
            # The buyer was promised that the listed price is the price they pay (see TaxInclusivePricing).
            # Set even when no tax was due, because later charges for the same sale keep this promise.
            39 => :was_priced_tax_inclusive,
            # The buyer of a fixed-length membership chose to keep renewing past its length, so
            # its subscription is created without a charge limit.
            40 => :renews_after_duration,
            # Reserve inventory for the requested tier without granting its content.
            41 => :is_pending_replacement,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  attr_reader :attached_bundle_members

  attr_accessor :wallet_payment, :tax_location_check_deferred, :chargeable, :card_data_handling_error, :save_card, :price_range, :friend_actions,
                :discount_code, :purchaser_plugins, :is_automatic_charge, :sales_tax_country_code_election, :business_vat_id,
                :save_shipping_address, :flow_of_funds, :prorated_discount_price_cents,
                :original_variant_attributes, :original_price, :is_updated_original_subscription_purchase,
                :is_applying_plan_change, :charge_shown_in, :setup_intent, :charge_intent, :setup_future_charges, :skip_preparing_for_charge,
                :installment_plan, :authenticated_offer_code_buyer, :ip_location_inherited,
                :submitted_pre_discount_price_cents, :once_per_cart_discount_allocation, :offer_code_cart_quantity,
                :buyer_currency_quote_canonical_components, :confirmed_duplicate_purchase,
                :eur_native_usd_transfer_merchant_account, :purchasing_power_parity_country,
                :tax_inclusive_pricing_at_restart, :ask_buyer_when_bank_requires, :is_membership_restart

  delegate :email, :name, to: :seller, prefix: "seller"
  delegate :name, to: :link, prefix: "link", allow_nil: true
  delegate :display_product_reviews?, to: :link

  scope :by_email, ->(email) { where(email:) }
  scope :with_stripe_fingerprint, -> { where.not(stripe_fingerprint: nil) }
  scope :successful, -> { where(purchase_state: "successful") }
  # Quote-less EUR presentment that still stored a conversion rate (native EUR charging).
  # Distinct from iDEAL/Bancontact on EUR-priced products, which persist no fx_rate.
  scope :with_eur_native_charging_rate, -> {
    joins(purchase_presentment: :charge_presentment)
      .where(charge_presentments: { presentment_currency: Currency::EUR, stripe_fx_quote_id: nil })
      .where.not(charge_presentments: { fx_rate: nil })
  }
  scope :test_successful, -> { where(purchase_state: "test_successful") }
  scope :in_progress, -> { where(purchase_state: "in_progress") }
  # In-flight payment: ACH clearing, or a Pix QR still payable. stripe_status is set only
  # once Stripe has a live payment, so a dropped attempt (nil) is not settling; a terminal
  # purchase keeps stripe_status but is no longer in flight. Pix is included so double-charge
  # guards catch a second payment while the QR is still live.
  scope :payment_settling, -> { in_progress.where.not(stripe_status: nil) }
  # Unconfirmed attempts hold a short lease; a processor status means the payment can still settle
  # after that lease expires.
  scope :active_once_per_cart_offer_code_reservations, lambda {
    in_progress
      .not_subscription_or_original_purchase
      .not_is_additional_contribution
      .not_is_gift_receiver_purchase
      .not_is_archived_original_subscription_purchase
      .not_is_commission_completion_purchase
      .joins(:purchase_offer_code_discount)
      .left_joins(:processor_payment_intent)
      .where(purchase_offer_code_discounts: { once_per_cart: true })
      .where("purchases.purchaser_id IS NULL OR purchases.purchaser_id != purchases.seller_id")
      .where("purchases.preorder_id IS NULL OR purchases.flags & ? != 0", flag_mapping["flags"][:is_preorder_authorization])
      .where(
        "purchases.created_at >= :cutoff OR purchases.stripe_status IS NOT NULL OR " \
        "purchases.processor_setup_intent_id IS NOT NULL OR processor_payment_intents.id IS NOT NULL",
        cutoff: ChargeProcessor::TIME_TO_COMPLETE_SCA.ago
      )
  }
  scope :completed_once_per_cart_allocation_uses, lambda {
    where(purchase_state: NON_GIFT_SUCCESS_STATES)
      .not_is_archived_original_subscription_purchase
      .joins(:purchase_offer_code_discount)
      .where(purchase_offer_code_discounts: { once_per_cart: true })
      .where.not(purchase_offer_code_discounts: { once_per_cart_allocation_id: nil })
      .where("purchases.purchaser_id IS NULL OR purchases.purchaser_id != purchases.seller_id")
  }
  scope :active_once_per_cart_allocation_uses, lambda {
    in_progress
      .joins(:purchase_offer_code_discount)
      .left_joins(:processor_payment_intent)
      .where(purchase_offer_code_discounts: { once_per_cart: true })
      .where.not(purchase_offer_code_discounts: { once_per_cart_allocation_id: nil })
      .where("purchases.purchaser_id IS NULL OR purchases.purchaser_id != purchases.seller_id")
      .where(
        "purchases.created_at >= :cutoff OR purchases.stripe_status IS NOT NULL OR " \
        "purchases.processor_setup_intent_id IS NOT NULL OR processor_payment_intents.id IS NOT NULL",
        cutoff: ChargeProcessor::TIME_TO_COMPLETE_SCA.ago
      )
  }
  scope :in_progress_or_successful_including_test, -> { where(purchase_state: %w(in_progress successful test_successful)) }
  scope :not_in_progress, -> { where.not(purchase_state: "in_progress") }
  scope :not_successful, -> { without_purchase_state(:successful) }
  scope :successful_gift_or_nongift, -> { where(purchase_state: ["successful", "gift_receiver_purchase_successful"]) }
  scope :failed, -> { where(purchase_state: "failed") }
  scope :preorder_authorization_successful, -> { where(purchase_state: "preorder_authorization_successful") }
  scope :preorder_authorization_successful_or_gift, -> { where(purchase_state: ["preorder_authorization_successful", "gift_receiver_purchase_successful"]) }
  scope :successful_or_preorder_authorization_successful, -> { where(purchase_state: Purchase::CHARGED_SUCCESS_STATES) }
  scope :preorder_authorization_failed, -> { where(purchase_state: "preorder_authorization_failed") }
  scope :not_charged, -> { where(purchase_state: "not_charged") }
  scope :all_success_states, -> { where(purchase_state: Purchase::ALL_SUCCESS_STATES) }
  scope :checkout_failed, -> { where(purchase_state: Purchase::CHECKOUT_FAILURE_STATES) }
  scope :checkout_succeeded, -> { where(purchase_state: Purchase::CHECKOUT_SUCCESS_STATES) }
  scope :all_success_states_including_test, -> { where(purchase_state: Purchase::ALL_SUCCESS_STATES_INCLUDING_TEST) }
  scope :all_success_states_except_preorder_auth_and_gift, -> { where(purchase_state: Purchase::ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH_AND_GIFT) }
  scope :exclude_not_charged_except_free_trial, -> { where("purchases.purchase_state != 'not_charged' OR purchases.flags & ? != 0", Purchase.flag_mapping["flags"][:is_free_trial_purchase]) }
  scope :stripe_failed, -> { failed.where("purchases.stripe_fingerprint IS NOT NULL AND purchases.stripe_fingerprint != ''") }
  scope :non_free, -> { where("purchases.price_cents != 0") }
  scope :successful_or_preorder_authorization_successful_and_not_refunded_or_chargedback, lambda {
    where(purchase_state: %w[successful preorder_authorization_successful gift_receiver_purchase_successful]).
      not_fully_refunded.
      not_chargedback_or_chargedback_reversed.
      not_is_gift_receiver_purchase
  }
  scope :paid, -> { successful.where("purchases.price_cents > 0").where("stripe_refunded is null OR stripe_refunded = 0") }
  scope :not_fully_refunded, -> { where("purchases.stripe_refunded IS NULL OR purchases.stripe_refunded = 0") }
  # Tax-report sales leg. Keep a sale whenever any of its refunds is reported as its own
  # refund-period row (post-cutover always; pre-cutover only if fully refunded on/after
  # cutover — net of pre-cutover refunds is still positive). Dropping the sale understates
  # the period pair. Pre-cutover fully-refunded-before-cutover stays excluded (netted to 0).
  # Uses Refund.effective so a reversed-failure refund cannot keep the sale in.
  # See Purchase::Reportable::REFUND_REPORTING_CUTOVER.
  scope :not_fully_refunded_for_tax_reporting, lambda {
    cutover = Purchase::Reportable::REFUND_REPORTING_CUTOVER.beginning_of_day
    effective_post_cutover_refund = Refund.effective
      .where("refunds.purchase_id = purchases.id")
      .where("refunds.created_at >= ?", cutover)
      .select("1")
    where(
      "purchases.created_at >= :cutover " \
      "OR (purchases.stripe_refunded IS NULL OR purchases.stripe_refunded = 0) " \
      "OR EXISTS (#{effective_post_cutover_refund.to_sql})",
      cutover:
    )
  }
  scope :not_partially_refunded_bundle_product_purchase, -> {
    where("purchases.stripe_partially_refunded IS NULL OR purchases.stripe_partially_refunded = false").or(not_is_bundle_product_purchase)
  }
  # always include subscription purchase regardless if refunded or not to show up in library and customers tab:
  scope :not_refunded_except_subscriptions, lambda {
    where("(purchases.subscription_id IS NULL AND (purchases.stripe_refunded IS NULL OR purchases.stripe_refunded = 0)) OR " \
          "purchases.subscription_id IS NOT NULL")
  }
  scope :chargedback, -> { successful.where("purchases.chargeback_date IS NOT NULL") }
  scope :not_chargedback, -> { where("purchases.chargeback_date IS NULL") }
  # PayPal checkout is seller-liability (not Gumroad MoR). Risk signals use this so a
  # PayPal dispute cannot move a chargeback rate, payout pause, or buyer-block metric.
  scope :excluding_paypal_processor, -> { where(*User::Risk.not_paypal_processor_sql) }
  scope :not_chargedback_or_chargedback_reversed, lambda {
    where("purchases.chargeback_date IS NULL OR " \
 "(purchases.chargeback_date IS NOT NULL AND purchases.flags & ? != 0)", Purchase.flag_mapping["flags"][:chargeback_reversed])
  }
  # SQL condition for "this chargeback is reported by event date" — the query-side twin of
  # Purchase::Reportable#chargeback_event_dated_for_tax_reporting? (keep the two in sync).
  # True for chargebacks whose dispute event happened on/after the chargeback reporting
  # cutover, except reversed ones with no Dispute row recording a won_at (directly on the
  # purchase, or on the purchase's Charge for multi-purchase carts): without a real reversal
  # date the re-add leg can never be emitted, so those keep the legacy treatment.
  CHARGEBACK_EVENT_DATED_SQL = <<~SQL.squish
    purchases.chargeback_date >= :chargeback_cutover
    AND (
      purchases.flags & :reversed_bit = 0
      OR EXISTS (SELECT 1 FROM disputes WHERE disputes.purchase_id = purchases.id AND disputes.won_at IS NOT NULL)
      OR EXISTS (SELECT 1 FROM disputes INNER JOIN charge_purchases ON charge_purchases.charge_id = disputes.charge_id
                 WHERE charge_purchases.purchase_id = purchases.id AND disputes.won_at IS NOT NULL)
    )
  SQL
  private_constant :CHARGEBACK_EVENT_DATED_SQL

  def self.chargeback_event_dated_bind_params
    {
      chargeback_cutover: Purchase::Reportable::CHARGEBACK_REPORTING_CUTOVER.beginning_of_day,
      reversed_bit: Purchase.flag_mapping["flags"][:chargeback_reversed]
    }
  end

  # Purchase ids whose Dispute recorded `date_column` (event_created_at for the chargeback
  # debit leg, won_at for the reversal leg) inside [starts_at, ends_at], resolved through both
  # the direct purchase link and the Charge link (multi-purchase carts). Driving the tax-period
  # chargeback scopes off the small, date-indexed disputes table this way keeps them from
  # full-scanning the very large purchases table by the unindexed chargeback_date — see
  # chargebacks_for_tax_period_reporting. The daily/monthly windows hold at most a handful of
  # disputes, so the resulting id list stays small.
  def self.purchase_ids_for_disputes_in_window(date_column, starts_at, ends_at)
    disputes = Dispute.where(date_column => starts_at..ends_at)
    direct_ids = disputes.where.not(purchase_id: nil).pluck(:purchase_id)
    charge_ids = disputes.where.not(charge_id: nil).pluck(:charge_id)
    via_charge_ids = charge_ids.present? ? ChargePurchase.where(charge_id: charge_ids).pluck(:purchase_id) : []
    (direct_ids + via_charge_ids).uniq
  end

  # The sales-leg chargeback gate for the tax report jobs. Keeps, in addition to everything
  # not_chargedback_or_chargedback_reversed keeps, purchases whose chargeback is reported by
  # event date: those sales stay reported in the purchase's own period, and the chargeback is
  # reported as its own negative leg in the period of chargeback_date (see
  # Purchase::Reportable::CHARGEBACK_REPORTING_CUTOVER). Dropping such a sale would count the
  # chargeback twice — once by omitting the sale, once by the chargeback leg.
  # Pre-cutover chargebacks keep the legacy drop so historical reports stay as filed.
  scope :not_chargedback_for_tax_reporting, lambda {
    where(
      "purchases.chargeback_date IS NULL " \
      "OR purchases.flags & :reversed_bit != 0 " \
      "OR (#{CHARGEBACK_EVENT_DATED_SQL})",
      **chargeback_event_dated_bind_params
    )
  }
  # Chargeback debit leg in [starts_at, ends_at]: event-dated disputes whose event date is
  # in the window. Drive off disputes (indexed event_created_at), not purchases.chargeback_date
  # (no standalone index — all-sellers range would scan purchases). Still filter
  # chargeback_date so a purchase with several disputes is selected only when its own
  # recorded date is in the window. $0 gift/bundle children with chargeback_date but no
  # Dispute row have no stripe_transaction_id and are excluded by every caller.
  scope :chargebacks_for_tax_period_reporting, lambda { |starts_at, ends_at|
    where(id: purchase_ids_for_disputes_in_window(:event_created_at, starts_at, ends_at))
      .where(chargeback_date: starts_at..ends_at)
      .where(CHARGEBACK_EVENT_DATED_SQL, **chargeback_event_dated_bind_params)
  }
  # Chargeback-reversal (dispute won) leg in [starts_at, ends_at]: same disputes-table
  # lookup on won_at. Callers still date the row with chargeback_reversal_reporting_date
  # when a purchase has several disputes.
  scope :chargeback_reversals_for_tax_period_reporting, lambda { |starts_at, ends_at|
    where(id: purchase_ids_for_disputes_in_window(:won_at, starts_at, ends_at))
      .where("purchases.chargeback_date >= ?", Purchase::Reportable::CHARGEBACK_REPORTING_CUTOVER.beginning_of_day)
      .where("purchases.flags & ? != 0", Purchase.flag_mapping["flags"][:chargeback_reversed])
  }
  scope :not_additional_contribution, -> { where("purchases.flags IS NULL OR purchases.flags & ? = 0", Purchase.flag_mapping["flags"][:is_additional_contribution]) }
  scope :for_products, ->(products) { where(link_id: products) if products.present? }
  scope :not_subscription_or_original_purchase, -> {
    where("purchases.subscription_id IS NULL OR purchases.flags & ? = ? OR purchases.flags & ? = ?",
          Purchase.flag_mapping["flags"][:is_original_subscription_purchase], Purchase.flag_mapping["flags"][:is_original_subscription_purchase],
          Purchase.flag_mapping["flags"][:is_gift_receiver_purchase], Purchase.flag_mapping["flags"][:is_gift_receiver_purchase])
  }
  # Renewals, but also upgrade charges and the gift receiver's own purchase.
  scope :non_original_subscription_purchase, -> { where("purchases.subscription_id IS NOT NULL AND purchases.flags & ? = 0", Purchase.flag_mapping["flags"][:is_original_subscription_purchase]) }
  scope :has_active_subscription, lambda {
    without_purchase_state(:test_successful).joins("INNER JOIN subscriptions ON subscriptions.id = purchases.subscription_id")
      .where("subscriptions.failed_at IS NULL AND subscriptions.ended_at IS NULL AND (subscriptions.cancelled_at IS NULL OR subscriptions.cancelled_at > ?)", Time.current)
  }
  scope :no_or_active_subscription, lambda {
    joins("LEFT OUTER JOIN subscriptions ON subscriptions.id = purchases.subscription_id")
      .where("subscriptions.deactivated_at IS NULL")
  }
  scope :inactive_subscription, lambda {
    joins("LEFT OUTER JOIN subscriptions ON subscriptions.id = purchases.subscription_id")
      .where("subscriptions.deactivated_at IS NOT NULL")
  }
  scope :can_access_content, lambda {
    joins(:link)
      .joins("LEFT OUTER JOIN subscriptions ON subscriptions.id = purchases.subscription_id")
      .where("subscriptions.deactivated_at IS NULL OR links.flags & ? = 0", Link.flag_mapping["flags"][:block_access_after_membership_cancellation])
  }
  scope :counts_towards_inventory, lambda {
    where(purchase_state: ["preorder_authorization_successful", "in_progress", "successful", "not_charged"])
      .left_joins(:subscription)
      .not_subscription_or_original_purchase
      .not_additional_contribution
      .merge(not_is_archived_original_subscription_purchase.where(subscription: { deactivated_at: nil }).or(is_pending_replacement))
  }
  scope :offer_code_statistics, lambda {
    where(purchase_state: NON_GIFT_SUCCESS_STATES)
      .not_subscription_or_original_purchase
      .not_is_archived_original_subscription_purchase
  }
  scope :counts_towards_offer_code_uses, lambda {
    offer_code_statistics
      .not_is_commission_completion_purchase
  }
  scope :counts_towards_volume, lambda {
    successful
      .not_fully_refunded
      .not_chargedback_or_chargedback_reversed
  }
  scope :created_after, ->(start_at) { where("purchases.created_at > ?", start_at) if start_at.present? }
  scope :created_before, ->(end_at) { where("purchases.created_at < ?", end_at) if end_at.present? }

  scope :with_credit_card_id, -> { where.not(credit_card_id: nil) }
  scope :not_rental_expired, -> { where(rental_expired: [nil, false]) }
  scope :rentals_to_expire, -> {
    time_now = Time.current
    where(rental_expired: false)
      .joins(:url_redirect)
      .where(
        "url_redirects.created_at < ? OR url_redirects.rental_first_viewed_at < ?",
        time_now - UrlRedirect::TIME_TO_WATCH_RENTED_PRODUCT_AFTER_PURCHASE,
        time_now - UrlRedirect::TIME_TO_WATCH_RENTED_PRODUCT_AFTER_FIRST_PLAY
      )
  }
  scope :for_mobile_listing, -> {
    all_success_states
    .not_is_deleted_by_buyer
    .not_is_additional_contribution
    .not_subscription_or_original_purchase
    .not_is_gift_sender_purchase
    .not_refunded_except_subscriptions
    .not_chargedback_or_chargedback_reversed
    .not_is_archived_original_subscription_purchase
    .not_is_access_revoked
    .not_rental_expired
    .order(id: :desc)
    .includes(:preorder, :purchaser, :seller, :subscription, :url_redirect, link: [:user, :thumbnail_alive, { display_asset_previews: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } } }])
  }
  # Purchases that still give their buyer access to the product. The gift sender's own leg is
  # included: the library hides it only because the giftee's leg stands in for it.
  scope :granting_access, lambda {
    all_success_states
      .not_is_additional_contribution
      .not_subscription_or_original_purchase
      .not_refunded_except_subscriptions
      .not_chargedback_or_chargedback_reversed
      .not_is_archived_original_subscription_purchase
      .not_is_access_revoked
  }
  # A bundle purchase whose buyer paid for the product's original content, before it held other products.
  # Purchases store whole seconds and bundle products store fractions, so a purchase from the same
  # second as the first bundle product counts as a bundle sale.
  scope :made_before_bundle, -> {
    is_bundle_purchase.where("purchases.created_at + INTERVAL 1 SECOND <= (SELECT MIN(bundle_products.created_at) FROM bundle_products WHERE bundle_products.bundle_id = purchases.link_id)")
  }
  scope :for_library, -> { granting_access.not_is_gift_sender_purchase }
  # The rows the buyer's library can actually render. LibraryPresenter loads exactly this set, so
  # anything excluded here has no card there and cannot stand in for a bundle it belongs to.
  scope :visible_in_library, -> { for_library.not_rental_expired.not_is_deleted_by_buyer }
  scope :for_sales_api, -> {
    all_success_states_except_preorder_auth_and_gift.exclude_not_charged_except_free_trial
  }
  scope :for_sales_api_ordered_by_date, ->(subquery_details) {
    subqueries = [successful, not_charged.is_free_trial_purchase]
    subqueries_sqls = subqueries.map do |subquery|
      "(" + subquery_details.call(subquery).to_sql + ")"
    end
    from("(" + subqueries_sqls.join(" UNION ") + ") AS #{table_name}")
  }
  scope :for_displaying_installments, ->(email:) {
    all_success_states_including_test
      .can_access_content
      .not_fully_refunded
      .not_chargedback_or_chargedback_reversed
      .not_is_gift_sender_purchase
      .where(email:)
  }

  scope :for_visible_posts, ->(purchaser_id:) {
    all_success_states
      .not_fully_refunded
      .not_chargedback_or_chargedback_reversed
      .where(purchaser_id:)
  }

  scope :for_admin_listing, -> {
    where(purchase_state: %w[preorder_authorization_successful preorder_concluded_unsuccessfully successful failed not_charged])
      .exclude_not_charged_except_free_trial
      .order(created_at: :desc, id: :desc)
  }

  scope :for_affiliate_user, ->(user) { where(affiliate: user.direct_affiliate_accounts) }

  scope :stripe, -> { where(charge_processor_id: StripeChargeProcessor.charge_processor_id) }

  scope :not_access_revoked_or_is_paid, -> { not_is_access_revoked.or(paid) }

  # Public: Get a JSON response representing a Purchase object
  #
  # version - Supported versions
  #           1       - initial version
  #           2       - `price` is no longer `formatted_display_price`, and is now `price_cents`.
  #                   - `link_id` has been renamed to `product_id`, and now shows the `external_id`.
  #                   - `link_name` has been renamed to `product_name`
  #                   - `custom_fields` is no longer an array containing strings `"field: value"` and instead is now a proper hash.
  #                   - `variants` is no longer an string containing the list of variants `variant: selection, variant2: selection2` and instead is now a proper hash.
  #                   - `url_params` carries the buyer's custom URL parameters when the caller opts in (Sales API).
  #                   - `checkout_id` is shared by every sale of one checkout when the caller opts in (Sales API).
  #           default - version 1
  #                   - changes made for later versions that do not change fields in previous versions may be included
  #
  # Returns a JSON representation of the Purchase
  def as_json(options = {})
    version = options[:version] || 1
    return as_json_for_admin_review if options[:admin_review]

    pundit_user = options[:pundit_user]
    json = {
      id: ObfuscateIds.encrypt(id),
      email: purchaser_email_or_email,
      seller_id: ObfuscateIds.encrypt(seller.id),
      timestamp: "#{time_ago_in_words(created_at)} ago",
      daystamp: created_at.in_time_zone(seller.timezone).to_fs(:long_formatted_datetime),
      created_at:,
      link_name: (link.name if version == 1),
      product_name: link.name,
      product_has_variants: (link.association_cached?(:variant_categories_alive) ? !link.variant_categories_alive.empty? : link.variant_categories_alive.exists?),
      price: version == 1 ? formatted_display_price : price_cents,
      gumroad_fee: fee_cents,
      is_bundle_purchase:,
      is_bundle_product_purchase:,
    }

    return json.merge!(additional_fields_for_creator_app_api) if options[:creator_app_api]

    if options[:include_variant_details]
      variants_for_json = variant_details_hash
    elsif version == 1
      variants_for_json = variants_list
    else
      variants_for_json = variant_names_hash
    end

    json.merge!(
      subscription_duration:,
      formatted_display_price:,
      transaction_url_for_seller:,
      formatted_total_price:,
      currency_symbol: symbol_for(displayed_price_currency_type),
      # ISO code of the currency this sale is denominated in — the same currency
      # the refund endpoint reads amount_cents in. Callers need it to know how
      # many minor units an amount has: JPY has none, so 25 means ¥25, not ¥0.25.
      currency: (displayed_price_currency_type.to_s if version == 2),
      amount_refundable_in_currency:,
      link_id: (link.unique_permalink if version == 1),
      product_id: link.external_id,
      product_permalink: link.unique_permalink,
      refunded: stripe_refunded,
      partially_refunded: stripe_partially_refunded,
      chargedback: chargedback_not_reversed?,
      purchase_email: email,
      giftee_email:,
      gifter_email:,
      full_name: full_name.try(:strip).presence || purchaser&.name,
      street_address:,
      city:,
      state: state_or_from_ip_address,
      zip_code:,
      country: country_or_from_ip_address,
      country_iso2: Compliance::Countries.find_by_name(country)&.alpha2,
      paid: price_cents != 0,
      has_variants: !variant_names_hash.nil?,
      variants: variants_for_json,
      variants_and_quantity:,
      has_custom_fields: custom_fields.present?,
      custom_fields: version == 1 ?
        custom_fields.map { |field| "#{field[:name]}: #{field[:value]}" } :
        custom_fields.pluck(:name, :value).to_h,
      order_id: external_id_numeric,
      is_product_physical: link.is_physical,
      purchaser_id: purchaser.try(:external_id),
      is_recurring_billing: link.is_recurring_billing,
      can_contact: can_contact?,
      is_following: options.key?(:is_following) ? options[:is_following] : is_following?,
      disputed: chargedback?,
      dispute_won: chargeback_reversed?,
      is_additional_contribution:,
      discover_fee_charged: was_discover_fee_charged?,
      is_upgrade_purchase: is_upgrade_purchase?,
      ppp: ppp_info,
      is_more_like_this_recommended: recommended_by == RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION,
      is_gift_sender_purchase:,
      is_gift_receiver_purchase:,
      referrer:,
      can_revoke_access: pundit_user ? Pundit.policy!(pundit_user, [:audience, self]).revoke_access? : nil,
      can_undo_revoke_access: pundit_user ? Pundit.policy!(pundit_user, [:audience, self]).undo_revoke_access? : nil,
      can_update: pundit_user ? Pundit.policy!(pundit_user, [:audience, self]).update? : nil,
      invoice_url: (invoice_url if version == 2 && has_invoice?),
      upsell: seller_upsell_purchase&.as_json,
      paypal_refund_expired: paypal_refund_expired?,
      **(version == 2 ? web_csv_parity_fields : {}),
      # Opt-in (Sales API only) so other version-2 serializations — like the audience
      # customers search, which renders up to 100 purchases without the Sales API
      # preloads — don't pick up per-purchase presentment/refund queries.
      **(version == 2 && options[:include_buyer_presentment] ? { buyer_presentment: buyer_presentment_api_fields } : {}),
      # Opt-in for the same reason: url_parameters is a per-purchase association read, and the
      # Ping already ships the same dictionary under this key.
      **(version == 2 && options[:include_url_params] ? { url_params: url_parameters.presence } : {}),
      # Opt-in for the same reason: it reads the purchase's order.
      **(version == 2 && options[:include_checkout_id] ? { checkout_id: checkout_id_for_seller } : {})
    ).delete_if { |_, v| v.nil? }

    json[:card] = {
      visual: card_visual,
      type: card_type,

      # legacy params
      bin: nil,
      expiry_month: nil,
      expiry_year: nil
    }

    if options[:query] && options[:query].to_s == card_visual && EmailFormatValidator.valid?(card_visual)
      json[:paypal_email] = card_visual
    end

    json[:product_rating] = alive_original_product_review.try(:rating)
    if display_product_reviews?
      json[:reviews_count] = link.reviews_count
      json[:average_rating] = link.average_rating
    end

    if subscription.present?
      json.merge!(subscription_id: subscription.external_id,
                  cancelled: subscription.cancelled_or_failed?,
                  dead: !subscription.alive?,
                  ended: subscription.ended?,
                  free_trial_ended: subscription.free_trial_ended?,
                  free_trial_ends_on: subscription.free_trial_ends_at&.to_fs(:formatted_date_abbrev_month),
                  recurring_charge: !is_original_subscription_purchase?)
    end

    if preorder.present?
      json.merge!(preorder_cancelled: preorder.is_cancelled?,
                  is_preorder_authorization:,
                  is_in_preorder_state: link.is_in_preorder_state)
    end

    if shipment.present?
      json[:shipped] = shipment.shipped?
      json[:tracking_url] = shipment.calculated_tracking_url
    end

    if offer_code.present?
      offer_code_for_display = original_offer_code(include_deleted: true)
      json[:offer_code] = {
        code: offer_code.code,
        displayed_amount_off: offer_code_for_display&.displayed_amount_off(link.price_currency_type, with_symbol: true)
      }
      # For backwards compatibility: offer code's `name` has been renamed to `code`
      json[:offer_code][:name] = offer_code.code if version <= 2
    end

    if affiliate.present?
      json[:affiliate] = {
        email: affiliate.affiliate_user.form_email,
        amount: Money.new(own_affiliate_credit_cents).format(no_cents_if_whole: true, symbol: true)
      }
    end

    if was_discover_fee_charged?
      json[:discover_fee_percentage] = discover_fee_per_thousand / 10
    end

    json[:receipt_url] = receipt_url if options[:include_receipt_url]

    if options[:include_ping]
      cached_value = options[:include_ping][:value] if options[:include_ping].is_a? Hash
      json[:can_ping] = cached_value != nil ? cached_value : seller.urls_for_ping_notification(ResourceSubscription::SALE_RESOURCE_NAME).size > 0
    end

    json.merge!(license_json)

    json[:sku_id] = sku.custom_name_or_external_id if sku.present?
    json[:sku_external_id] = sku.external_id if sku.present?
    json[:formatted_shipping_amount] = formatted_shipping_amount if shipping_cents > 0
    json[:quantity] = quantity
    json[:message] = messages.unread.last if options[:unread_message]
    json
  end

  def tax_included_in_price
    return unless was_purchase_taxable?

    !was_tax_excluded_from_price
  end

  def sent_abandoned_cart_email?
    return false if order&.cart.blank?

    order.cart.sent_abandoned_cart_emails.any? { _1.installment.seller_id == link.user_id }
  end

  def receipt_url
    Rails.application.routes.url_helpers.receipt_purchase_url(external_id, email: email, host: "#{PROTOCOL}://#{DOMAIN}")
  end

  def as_json_for_license
    json = as_json
    json[:product_name] = json.delete :link_name
    json[:email] = json.delete :purchase_email
    if link.is_recurring_billing
      json[:subscription_ended_at] = subscription.ended_at
      json[:subscription_cancelled_at] = subscription.cancelled_at
      json[:subscription_failed_at] = subscription.failed_at
    else
      json[:chargebacked] = chargedback_not_reversed?
      json[:refunded] = stripe_refunded == true
    end
    json
  end

  def as_json_for_ifttt
    json = {
      meta: {
        id: external_id,
        timestamp: created_at.to_i
      },
      Price: formatted_total_price,
      ProductName: link.name,
      PurchaseEmail: purchaser.try(:email) || email,
      ProductDescription: link.plaintext_description,
      ProductURL: link.long_url
    }

    json[:ProductImageURL] = link.preview_url if link.preview_image_path?

    json
  end

  def as_json_for_admin_review
    refunding_users = refunds.map(&:user).compact
    {
      "email" => email,
      "created" => "#{time_ago_in_words(created_at)} ago",
      "external_id" => external_id,
      "amount" => price_cents,
      "displayed_price" => formatted_total_price,
      "formatted_gumroad_tax_amount" => formatted_gumroad_tax_amount,
      "is_preorder_authorization" => is_preorder_authorization,
      "stripe_refunded" => stripe_refunded,
      "is_chargedback" => chargedback?,
      "is_chargeback_reversed" => chargeback_reversed,
      "refunded_by" => refunding_users.map { |u| { external_id: u.external_id, email: u.email } },
      "error_code" => error_code,
      "purchase_state" => purchase_state,
      "gumroad_responsible_for_tax" => gumroad_responsible_for_tax?
    }
  end

  def email_digest
    if email.present?
      key = GlobalConfig.get("OBFUSCATE_IDS_CIPHER_KEY")
      token_data = "#{id}:#{email}"
      Base64.urlsafe_encode64(OpenSSL::HMAC.digest("SHA256", key, token_data))
    end
  end

  def transaction_url_for_seller
    ChargeProcessor.transaction_url_for_seller(charge_processor_id, stripe_transaction_id, charged_using_gumroad_merchant_account?)
  end

  def base_product_price_cents
    return price_for_recurrence.price_cents if price_for_recurrence.present?

    is_rental ? link.rental_price_cents : link.price_cents
  end

  def charged_using_gumroad_merchant_account?
    (merchant_account&.is_managed_by_gumroad?) ||
        (stripe_charge_processor? && !charged_using_stripe_connect_account?)
  end

  def charged_using_stripe_connect_account?
    merchant_account&.is_a_stripe_connect_account?
  end

  # The seller can read everything sent to the processor about such a sale, dispute evidence included.
  def charged_using_sellers_own_account?
    charged_using_stripe_connect_account? || charged_using_paypal_connect_account?
  end

  def update_user_balance_in_transaction_for_affiliate
    if charged_using_gumroad_merchant_account? && using_gumroad_merchant_account_for_affiliate_user?
      true
    elsif seller_merchant_migration_enabled? && !affiliate_merchant_account&.is_managed_by_gumroad?
      false
    else
      true
    end
  end

  def seller_merchant_account_exists?
    seller&.merchant_account(charge_processor_id || StripeChargeProcessor.charge_processor_id).present?
  end

  def affiliate_merchant_account_exists?
    affiliate_user_merchant_account = merchant_account_for_affiliate_user
    affiliate_user_merchant_account && !affiliate_user_merchant_account.is_managed_by_gumroad?
  end

  def seller_merchant_migration_enabled?
    seller&.merchant_migration_enabled?
  end

  def using_gumroad_merchant_account_for_affiliate_user?
    # Always true for now. Revisit when Stripe merchant migration is enabled.
    true
  end

  def merchant_account_for_affiliate_user(affiliate_record = affiliate)
    affiliate_user = affiliate_record&.affiliate_user
    charge_processor_id = self.charge_processor_id || StripeChargeProcessor.charge_processor_id
    merchant_account = affiliate_user&.merchant_account(charge_processor_id)
    merchant_account || MerchantAccount.gumroad(charge_processor_id)
  end

  def refunded? = stripe_refunded?
  def chargedback? = chargeback_date.present?
  def chargedback_not_reversed? = chargedback? && !chargeback_reversed?
  def chargedback_not_reversed_or_refunded? = chargedback_not_reversed? || refunded?

  def is_following?
    Follower.active.where(email:, followed_id: seller.id).exists?
  end

  def purchase_response
    purchase_info.merge!(self.class.purchase_response(url_redirect, link, self))
  end

  def purchase_info
    self.class.purchase_info(url_redirect, link, self).merge!(variants_displayable: variants_list)
  end

  # Fails line items in a cart that individually pass `validate_offer_code` but
  # collectively exceed the same offer code's `max_purchase_count`. Single-line carts
  # are skipped because `before_create :validate_offer_code` already handles them.
  # Returns the array of purchases it marked failed so the caller can route error
  # responses for them through `Order::ChargeService#ensure_all_purchases_processed`.
  def self.validate_offer_code_usage_across_line_items(purchases)
    rejected = []
    purchases
      .select { |p| p.offer_code_id && p.in_progress? && p.errors.empty? }
      .group_by(&:offer_code_id)
      .each do |_, code_purchases|
        next if code_purchases.size < 2
        offer_code = code_purchases.first.offer_code
        next if offer_code&.max_purchase_count.nil?
        once_per_cart_allocation_ids = Set.new
        units_spent = code_purchases.sum do |purchase|
          discount = purchase.purchase_offer_code_discount
          if discount&.once_per_cart? && !discount.offer_code_is_percent
            if discount.once_per_cart_allocation_id.present?
              once_per_cart_allocation_ids << discount.once_per_cart_allocation_id
              0
            else
              1
            end
          else
            purchase.quantity
          end
        end
        units_spent += once_per_cart_allocation_ids.size
        quantity_left = offer_code.quantity_left(
          excluding_order: code_purchases.first.order,
          excluding_once_per_cart_allocation_ids: once_per_cart_allocation_ids.to_a
        )
        next if units_spent <= quantity_left

        code_purchases.each do |purchase|
          purchase.error_code = PurchaseErrorCode::EXCEEDING_OFFER_CODE_QUANTITY
          Purchase::MarkFailedService.new(purchase).perform
          purchase.errors.add(:base, "Sorry, the discount code you are using is invalid for the quantity you have selected.")
          rejected << purchase
        end
      end
    rejected
  end

  def self.purchase_response(url_redirect, link, purchase = nil)
    extra_purchase_notice = nil
    if link.is_in_preorder_state
      extra_purchase_notice = if link.is_physical || purchase&.printed_edition?
        "You'll be charged on #{displayable_release_at_date_and_time(link.preorder_link.release_at, link.user.timezone)}, and shipment will occur soon after."
      else
        "You'll get it on #{displayable_release_at_date_and_time(link.preorder_link.release_at, link.user.timezone)}."
      end
    elsif link.is_recurring_billing
      extra_purchase_notice = if link.is_physical
        "You will also receive updates over email."
      else
        "You will receive an email when there's new content."
      end
    end

    response = purchase_info(url_redirect, link, purchase).merge!(success: true,
                                                                  permalink: link.unique_permalink,
                                                                  remaining: link.remaining_for_sale_count,
                                                                  name: link.name,
                                                                  variants: link.variant_list,
                                                                  extra_purchase_notice:,
                                                                  twitter_share_url: link.twitter_share_url,
                                                                  twitter_share_text: link.social_share_text)

    ping_notification_payload = purchase.payload_for_ping_notification(url_parameters: purchase.url_parameters,
                                                                       resource_name: ResourceSubscription::SALE_RESOURCE_NAME)
    ping_notification_payload.merge(response)
  end

  def license_key
    return nil unless uses_license_key?

    license.try(:serial)
  end

  # Whether this purchase should have a license key generated and shown in
  # receipts. Licensing is enabled at the product level (link.is_licensed),
  # but when a product uses per-variant content, only purchases of variants
  # whose content embeds a license-key block should emit keys. This lets a
  # seller offer e.g. a free variant without a license key alongside paid
  # licensed variants: deleting the license-key block from the free variant's
  # content stops that variant's buyers from receiving unusable keys.
  def uses_license_key?
    link.is_licensed? && variant_content_permits_license_key?
  end

  # The variant-level half of the license-key check: true unless the product
  # uses per-variant content AND this purchase's variant(s) have rich content
  # that lacks an embedded license-key block. Product-level content, physical
  # products, purchases without a recorded variant, and variants with no rich
  # content at all keep today's behavior (key allowed whenever the product is
  # licensed) — suppression only kicks in when the seller has authored content
  # for the purchased variant and deliberately left the license-key block out.
  def variant_content_permits_license_key?
    return true if link.has_product_level_rich_content?

    variant_contents = variant_attributes.flat_map(&:alive_rich_contents)
    return true if variant_contents.empty?

    variant_contents.any?(&:has_license_key?)
  end

  def self.purchase_info(url_redirect, link, purchase = nil)
    json = {
      created_at: purchase.created_at,
      should_show_receipt: !purchase.is_test_purchase? && purchase.successful_and_not_reversed?(include_gift: true),
      was_paid: purchase.present? && (purchase.paid? || purchase.offer_code_id.present?),
      show_view_content_button_on_product_page: purchase.show_view_content_button_on_product_page?,
      is_recurring_billing: link.is_recurring_billing,
      is_physical: link.is_physical,
      has_files: link.has_files?,
      product_id: link.external_id,
      is_gift_receiver_purchase: purchase.present? && purchase.is_gift_receiver_purchase,
      gift_receiver_text: purchase.try(:gifter_hidden_from_recipient?) ? "Someone bought this for you." : "#{purchase.try(:gifter_email)} bought this for you.",
      is_gift_sender_purchase: purchase.present? && purchase.is_gift_sender_purchase,
      gift_sender_text: "You bought this for #{purchase&.giftee_name_or_email}.",
      content_url: purchase.has_download_page? ? url_redirect.try(:download_page_url) : nil,
      redirect_token: url_redirect.try(:token),
      url_redirect_external_id: url_redirect.try(:external_id),
      price: purchase.buyer_presentment? ? purchase.formatted_buyer_presentment_price : purchase.formatted_display_price,
      id: ObfuscateIds.encrypt(purchase.id),
      email: purchase.try(:email),
      email_digest: purchase.try(:email_digest),
      full_name: purchase.try(:full_name),
      view_content_button_text: view_content_button_text(link),
      is_following: purchase.try(:is_following?),
      currency_type: link.price_currency_type,
      has_third_party_analytics: link.has_third_party_analytics?("receipt"),
      is_free_purchase: purchase.free_purchase?,
      seller_name: purchase.seller.name_or_username,
      non_formatted_price: purchase.buyer_presentment? ? purchase.buyer_presentment_price_cents : Money.new(purchase.displayed_price_cents, purchase.displayed_price_currency_type).cents,
      subscription_has_lapsed: link.is_recurring_billing? && !purchase.subscription&.alive?,
      domain: DOMAIN,
      protocol: PROTOCOL,
      native_type: link.native_type,
    }

    if purchase.present?
      json[:test_purchase_notice] = "This was a test purchase — you have not been charged (you are seeing this message because you are logged in as the creator)." if purchase.is_test_purchase?
      json[:account_by_this_email_exists] = purchase.purchaser_id?
      json[:display_product_reviews] = purchase.link.display_product_reviews?
      review = purchase.original_product_review
      json[:product_rating] = review.rating if review.present?
      json[:review] = ProductReviewPresenter.new(review).review_form_props if review.present?
      # nil hides the identity choice in the review form: a guest purchase has nothing to offer
      # besides Anonymous.
      json[:review_account_name] = purchase.rater_account_name
      json[:has_shipping_to_show] = purchase.shipping_cents > 0
      json[:shipping_amount] = purchase.buyer_presentment? ? purchase.formatted_buyer_presentment_shipping : purchase.formatted_shipping_amount
      json[:has_sales_tax_to_show] = purchase.was_purchase_taxable && purchase.price_cents > 0
      json[:sales_tax_amount] = if purchase.buyer_presentment?
        purchase.formatted_buyer_presentment_tax
      else
        Money.new(purchase.tax_in_purchase_currency,
                  purchase.displayed_price_currency_type).format(no_cents_if_whole: true, symbol: true)
      end
      json[:non_formatted_seller_tax_amount] = if purchase.buyer_presentment?
        purchase.formatted_buyer_presentment_seller_tax(symbol: false)
      else
        Money.new(purchase.seller_taxes_in_purchase_currency,
                  purchase.displayed_price_currency_type).format(no_cents_if_whole: true, symbol: false)
      end
      json[:was_tax_excluded_from_price] = purchase.was_tax_excluded_from_price
      json[:sales_tax_label] = purchase.tax_label
      json[:has_sales_tax_or_shipping_to_show] = (purchase.was_purchase_taxable && purchase.price_cents > 0) || purchase.shipping_cents > 0
      json[:total_price_including_tax_and_shipping] = purchase.buyer_presentment? ? purchase.formatted_buyer_presentment_total : purchase.formatted_total_transaction_amount
      if purchase.buyer_presentment?
        # Upcased deliberately. presentment_currency is stored lowercase ("cad"), but the
        # analytics event this feeds is also produced by PurchaseSellerAnalyticsPresenter,
        # which upcases — and Google Analytics event parameters are case-sensitive strings.
        # Emitting "cad" here and "CAD" there would split one dimension into two values
        # depending on which page the buyer landed on, and GA data can't be repaired after
        # collection. The adjacent canonical `currency` param is upcased on every path too.
        json[:buyer_presentment_currency] = purchase.buyer_presentment_currency.to_s.upcase
        json[:buyer_presentment_total_cents] = purchase.buyer_presentment_total_cents
        # Major-unit form of the charged total, for the analytics `purchased` event. Done
        # server-side because the scale is Stripe's charge scale, not the storage scale,
        # and the buyer's presentment currency is not guaranteed to be one of the
        # sellable currencies the frontend currency helpers know about.
        json[:buyer_presentment_value] = purchase.buyer_presentment_major_units(purchase.buyer_presentment_total_cents)
      end
      json[:quantity] = purchase.quantity
      json[:show_quantity] = purchase.quantity > 1
      json[:license_key] = purchase.license_key if purchase.license_key.present?
      if purchase.shipment.present?
        json[:shipped] = purchase.shipment.shipped?
        json[:tracking_url] = purchase.shipment.calculated_tracking_url
      end
      if link.is_tiered_membership?
        first_tier_name = purchase.variant_attributes.first&.name
        subscription_external_id = purchase.subscription&.external_id
        json[:membership] = {
          tier_name: first_tier_name == "Untitled" ? purchase.link.name : first_tier_name,
          tier_description: purchase.variant_attributes.first&.description,
          manage_url: subscription_external_id.present? ? Rails.application.routes.url_helpers.manage_subscription_url(subscription_external_id, host: "#{PROTOCOL}://#{DOMAIN}") : nil,
        }
      end
      json[:enabled_integrations] = Integration.enabled_integrations_for(purchase)
    end
    if purchase.is_bundle_purchase?
      json[:has_bundle_page] = link.has_bundle_page?
      json[:bundle_products] = purchase.product_purchases_in_bundle_order.map do |product_purchase|
        {
          id: product_purchase.link.external_id,
          content_url: product_purchase.has_download_page? ? product_purchase.url_redirect.try(:download_page_url) : nil,
        }
      end
    end

    json
  end

  # Follows the seller's current order, so a receipt sent again matches the bundle as it is today.
  # Products the seller has since removed come last.
  def product_purchases_in_bundle_order(purchases = product_purchases)
    product_ids = link.bundle_products.alive.in_order.order(:id).pluck(:product_id)
    purchases.sort_by { [product_ids.index(_1.link_id) || product_ids.size, _1.id] }
  end

  def successful_and_not_reversed?(include_gift: false)
    success_states = include_gift ? Purchase::ALL_SUCCESS_STATES : Purchase::NON_GIFT_SUCCESS_STATES
    !stripe_refunded? && chargeback_date.nil? && purchase_state.in?(success_states)
  end

  def successful_and_valid?
    if link.is_recurring_billing
      successful_and_not_reversed? && subscription.alive?
    else
      successful_and_not_reversed?
    end
  end

  # The download page shows its own "preparing the file" state while a PDF stamp is pending, so
  # the confirmation screen must not wait on stamping the way has_content? does.
  def has_download_page?
    url_redirect.present? && !webhook_failed
  end

  def has_content?
    return false unless has_download_page?
    return false if link.has_stampable_pdfs? && !url_redirect.is_done_pdf_stamping

    true
  end

  def show_view_content_button_on_product_page?
    return true if link.is_tiered_membership? && url_redirect.present?

    has_content?
  end

  def is_preorder_charge?
    preorder.present? && !is_preorder_authorization
  end

  def purchaser_email_or_email
    if purchaser.try(:email).present?
      purchaser.email
    else
      email
    end
  end

  # Public: Get the shipping amount in the purchase's currency.
  def shipping_in_purchase_currency
    usd_cents_to_currency(link.price_currency_type, shipping_cents, rate_converted_to_usd)
  end

  # Public: Get the tax amount in the purchase's currency.
  def tax_in_purchase_currency
    # The buyer's receipt takes the tax out of the listed price by its rate. Converted from USD, it can be a cent off.
    return TaxInclusivePricing.tax_cents_in(displayed_price_cents, included_tax_rate) if included_tax_rate && gumroad_tax_cents.to_i.positive?

    usd_cents_to_currency(link.price_currency_type, tax_amount, rate_converted_to_usd)
  end

  def tax_amount
    (gumroad_tax_cents || 0) > 0 ? gumroad_tax_cents : tax_cents
  end

  def non_refunded_tax_amount
    (gumroad_tax_cents || 0) > 0 ? (gumroad_tax_cents - gumroad_tax_refunded_cents) : tax_cents
  end

  def seller_tax_amount
    tax_cents || 0
  end

  # Public: Get the tax the seller collects in the purchase's currency.
  def seller_taxes_in_purchase_currency
    tax_amount = seller_tax_amount
    usd_cents_to_currency(link.price_currency_type, tax_amount, rate_converted_to_usd)
  end

  def tax_label(include_tax_rate: true)
    return unless has_tax_label?

    country = zip_tax_rate&.country

    if Compliance::Countries::EU_VAT_APPLICABLE_COUNTRY_CODES.include?(country) ||
       Compliance::Countries::NORWAY_VAT_APPLICABLE_COUNTRY_CODES.include?(country) ||
       Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_ALL_PRODUCTS.include?(country) ||
       Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS.include?(country) ||
       Compliance::Countries::GST_APPLICABLE_COUNTRY_CODES.include?(country)
      # Name the tax the way a buyer in that country knows it (GST in India, CT in Japan, and so
      # on) instead of calling everything "VAT". Matches what the checkout UI shows them.
      label = Compliance::Countries.tax_name_for(country)
      if include_tax_rate
        rate = "#{(zip_tax_rate.combined_rate * 100).to_i}%"
        label += was_priced_tax_inclusive? && tax_only_refunds.none? ? " (#{rate}, included)" : " (#{rate})"
      end
      label
    else
      label = "Sales tax"
      if include_tax_rate && !was_tax_excluded_from_price
        label += " (included)"
      end
      label
    end
  end

  def tax_label_with_creator_tax_info
    return tax_label if zip_tax_rate.nil? || zip_tax_rate.user_id.nil? || zip_tax_rate.invoice_sales_tax_id.nil?

    tax_label + " (Creator tax ID: #{zip_tax_rate.invoice_sales_tax_id})"
  end

  def seller_tax_label
    return unless has_tax_label?

    country = zip_tax_rate&.country

    label = if Compliance::Countries::EU_VAT_APPLICABLE_COUNTRY_CODES.include?(country)
      "EU VAT"
    elsif Compliance::Countries::NORWAY_VAT_APPLICABLE_COUNTRY_CODES.include?(country)
      "Norway VAT"
    elsif Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_ALL_PRODUCTS.include?(country) ||
          Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS.include?(country) ||
          Compliance::Countries::GST_APPLICABLE_COUNTRY_CODES.include?(country)
      # Same per-country naming as the buyer-facing label, so the seller's sale notification and
      # the buyer's receipt call the tax the same thing.
      Compliance::Countries.tax_name_for(country)
    else
      "Sales tax"
    end

    was_tax_excluded_from_price ? label : "#{label} (included)"
  end

  def has_tax_label?
    # We *should* be able to just check for was_purchase_taxable here.
    # But it's not set in a callback, so we're also checking the tax fields to be sure.
    was_purchase_taxable || gumroad_tax_cents > 0 || tax_cents > 0
  end

  def total_transaction_amount_for_gumroad_cents
    fee_cents + affiliate_credit_cents + gumroad_tax_cents
  end

  def formatted_total_price
    total_cents = was_priced_tax_inclusive? ? price_cents + gumroad_tax_cents.to_i : price_cents
    amount_in_purchase_currency = usd_cents_to_currency(displayed_price_currency_type, total_cents, rate_converted_to_usd)
    format_price_in_cents(amount_in_purchase_currency)
  end

  def buyer_presentment?
    purchase_presentment.present?
  end

  # True while a processor-backed purchase has been charged but settlement data has not
  # arrived yet; a finalization job completes the purchase once it does.
  # Client-confirm deferral can persist the PaymentIntent without a Charge id yet.
  def pending_processor_settlement?
    # The intent exists before approval. After reload, the saved marker replaces the in-memory intent.
    if previous_original_purchase_id.present? && stripe_transaction_id.blank?
      return false if membership_card_action || waiting_for_card_confirmation?
    end

    in_progress? && processor_settlement_deferrable? && flow_of_funds.blank? && charged_at_processor?
  end

  def charged_at_processor?
    stripe_transaction_id.present? || processor_payment_intent_id.present? || charge&.stripe_payment_intent_id.present?
  end

  def pending_buyer_presentment_settlement?
    pending_processor_settlement?
  end

  def processor_settlement_deferrable?
    return false unless stripe_charge_processor?

    # Charge merchant_account is the money's home when the Charge exists; a nil
    # purchase account (or a leftover Gumroad account on a seller-held charge)
    # must not disagree with checkout/finalizer gates.
    buyer_presentment? ||
      charge&.charge_presentment.present? ||
      !funds_held_by_gumroad? ||
      settlement_merchant_account.nil?
  end

  def buyer_presentment_currency
    purchase_presentment&.presentment_currency
  end

  def buyer_presentment_price_cents
    return unless buyer_presentment?

    document_price_cents
  end

  def buyer_presentment_price_per_unit_cents
    return unless buyer_presentment?

    document_price_per_unit_cents
  end

  def buyer_presentment_tax_cents
    return unless buyer_presentment?

    document_tax_cents
  end

  def buyer_presentment_total_cents
    purchase_presentment&.presentment_total_cents
  end

  # Sum of the buyer-currency amounts actually returned to the buyer across this
  # purchase's effective refunds, in buyer-currency minor units.
  #
  # Only refunds carrying a buyer-currency snapshot contribute; see
  # refunds_that_moved_money for why the amounts are walked in Ruby rather than SUM()ed,
  # and buyer_presentment_refunded_cents_incomplete? for what a missing snapshot means.
  def buyer_presentment_refunded_cents
    refunds_that_moved_money.sum { |refund| refund.presentment_snapshot? ? refund.presentment_amount_cents.to_i : 0 }
  end

  # True when an effective refund has no buyer-currency snapshot, so
  # buyer_presentment_refunded_cents is incomplete (pre-#6167 refunds contribute 0).
  # Sales API reports the partial sum; CSV callers blank the cell so a low number next
  # to a populated USD refund column is not mistaken for a real total.
  def buyer_presentment_refunded_cents_incomplete?
    refunds_that_moved_money.any? { |refund| !refund.presentment_snapshot? }
  end

  # Buyer-currency minor units expressed as a plain major-unit number (12.34, not "$12.34"),
  # for consumers that need to do arithmetic on the amount rather than display it:
  # spreadsheet columns in the sales CSV and the `value` field on analytics events.
  # Presentment cents are Stripe charge units, so scale by Stripe's subunit rather than
  # Gumroad's storage scale: KRW is charged in whole won but stored as 1/100 won.
  # Returns nil for canonical-USD sales, which have no buyer-currency amount at all.
  def buyer_presentment_major_units(amount_cents)
    return if buyer_presentment_currency.blank? || amount_cents.nil?

    scaling_factor = StripeChargeProcessor.charge_subunit_to_unit(buyer_presentment_currency)
    return amount_cents if scaling_factor == 1

    (amount_cents.to_f / scaling_factor).round(2)
  end

  # Whether the document amounts (see document_presentment) are safe to print on a receipt
  # or invoice.
  #
  # Every refund that actually moved money reduces what the buyer paid. Refunds on
  # buyer-currency purchases normally carry a buyer-currency snapshot (see
  # Purchase::PresentmentRefund), but a refund created without one consumed canonical
  # USD cents while recording zero buyer-currency cents — which is exactly what
  # buyer_presentment_refunded_cents_incomplete? reports. Any "remaining" buyer-currency
  # figure derived from that state would overstate what the buyer is still out of pocket.
  # An invoice is the document a tax authority reads, so in that case receipts and
  # invoices fall back to canonical USD amounts for every line rather than print a
  # confident buyer-currency number that is wrong. A PayPal refund issued through Gumroad
  # records a charge-currency snapshot (Purchase::PresentmentRefund.from_paypal_charge_currency_refund);
  # one issued at PayPal does not, so that purchase falls back the same way.
  def document_presentment_display?
    document_presentment.present? && !buyer_presentment_refunded_cents_incomplete?
  end

  # The amounts a receipt or an invoice states this purchase in when it is not stated in
  # canonical USD: the buyer-currency presentment row of a Stripe charge or, for a PayPal
  # capture in a non-USD merchant account currency, what PayPal charged (an unsaved,
  # read-only PurchasePresentment built from paypal_charge_currency_amounts). For documents
  # only: refunds, balances and every other money path read purchase_presentment.
  def document_presentment
    purchase_presentment || paypal_charge_currency_presentment
  end

  def document_currency
    document_presentment&.presentment_currency
  end

  # The currency a native PayPal capture was taken in, when it is not USD — known from the
  # merchant account even for purchases made before the charge-currency snapshot existed.
  def paypal_charge_currency
    return unless charge_processor_id == PaypalChargeProcessor.charge_processor_id

    currency = paypal_charge_currency_amounts&.dig("currency").presence || merchant_account&.currency
    currency = currency.to_s.downcase
    currency if currency.present? && currency != Currency::USD
  end

  # The canonical displayed price is tip-inclusive (tips make the price "customizable"),
  # and receipts render no separate tip line — so the document price line must include
  # the tip too, or line items no longer sum to the charged total.
  def document_price_cents
    presentment = document_presentment
    return if presentment.nil?

    price_cents = presentment.presentment_price_cents + presentment.presentment_tip_cents
    price_cents += presentment.presentment_seller_tax_cents unless was_tax_excluded_from_price
    if was_priced_tax_inclusive?
      price_cents += presentment.presentment_gumroad_tax_cents
      price_cents -= tax_only_refunds.sum { _1.presentment_gumroad_tax_cents.to_i }
    end
    price_cents
  end

  # The tax inside the price the buyer saw, paid or taken off for a business with a valid tax ID.
  def tax_in_listed_price_cents
    return 0 unless was_priced_tax_inclusive?

    gumroad_tax_cents.to_i + business_tax_removed_cents.to_i
  end

  # What `price_cents` would be without taking the listed tax out of it. Sellers compare this with the listed price.
  def price_including_listed_tax_cents
    price_cents + tax_in_listed_price_cents
  end

  # Nil when the tax is not in the price the buyer saw.
  def included_tax_rate
    zip_tax_rate&.combined_rate if was_priced_tax_inclusive?
  end

  # The tax inside a listed amount that a business with a valid tax ID did not pay. Taken by the rate,
  # in every currency, so it is the same amount as the tax that other buyers pay.
  def business_tax_removed_from(listed_cents)
    return 0 if business_tax_removed_rate.blank?

    TaxInclusivePricing.tax_cents_in(listed_cents, business_tax_removed_rate.to_d)
  end

  # A listed amount of this sale without the tax that the buyer did not pay in the end: a business with
  # a valid tax ID never paid it, or it was refunded.
  def without_unowed_tax(listed_cents)
    return listed_cents unless was_priced_tax_inclusive?
    return listed_cents - business_tax_removed_from(listed_cents) if business_tax_removed_rate.present?

    refunded_tax_cents = tax_only_refunds.sum { _1.gumroad_tax_cents.to_i }
    return listed_cents if refunded_tax_cents.zero?

    listed_usd_cents = get_usd_cents(displayed_price_currency_type, displayed_price_cents, rate: rate_converted_to_usd)
    (listed_cents * (1 - refunded_tax_cents.to_r / listed_usd_cents)).round
  end

  # What this buyer pays for a listed amount at a later charge: the next payment of a membership or the
  # rest of a commission. A business does not pay the tax inside it.
  def later_charge_cents_for(listed_cents)
    unowed_tax_rate = business_tax_removed_rate.presence&.to_d
    # A tax ID that was added to an invoice after this sale counts from the next payment on.
    unowed_tax_rate ||= included_tax_rate if subscription&.business_vat_id.present?
    return listed_cents if unowed_tax_rate.nil?

    listed_cents - TaxInclusivePricing.tax_cents_in(listed_cents, unowed_tax_rate)
  end

  # Per-unit prices exclude the tip, mirroring formatted_total_display_price_per_unit.
  def document_price_per_unit_cents
    return if document_presentment.nil?

    (document_price_cents - document_tip_cents) / quantity
  end

  # The tip as the buyer saw it. The stored tip is smaller when the price could not hold all the tax,
  # so part of the tax came out of the tip.
  def document_tip_cents
    presentment = document_presentment
    return if presentment.nil?

    tip_cents = presentment.presentment_tip_cents
    tax_cents = was_priced_tax_inclusive? ? presentment.presentment_gumroad_tax_cents : 0
    if tax_cents.positive? && tip.present?
      tip_share = tip.value_cents.to_r / displayed_price_cents
      usd_cents_without_tax = price_cents - shipping_cents.to_i
      if tip_share * (usd_cents_without_tax + gumroad_tax_cents) > usd_cents_without_tax
        tip_cents = (tip_share * (presentment.presentment_price_cents + tip_cents + tax_cents)).round
      end
    end
    [tip_cents, document_price_cents].min
  end

  def document_tax_cents
    presentment = document_presentment
    return if presentment.nil?

    presentment.presentment_seller_tax_cents + presentment.presentment_gumroad_tax_cents
  end

  def document_shipping_cents
    document_presentment&.presentment_shipping_cents
  end

  def document_total_cents
    document_presentment&.presentment_total_cents
  end

  # Document-currency tax still retained after refunds. A tax amount printed in the buyer's
  # currency is the figure a tax authority reads off the invoice, so it has to be net of
  # anything already returned: Gumroad-remitted tax (VAT/GST) can be refunded on its own
  # — for example when a buyer supplies a valid VAT ID while generating an invoice — and
  # a full or partial refund of the purchase returns a share of both tax components.
  # (Canonical non_refunded_tax_amount nets only the Gumroad-remitted side; here both
  # sides are netted because both are printed as one tax line.)
  def document_non_refunded_tax_cents
    return if document_presentment.nil?

    refunded_tax_cents = refunds_that_moved_money.sum do |refund|
      refund.presentment_seller_tax_cents.to_i + refund.presentment_gumroad_tax_cents.to_i
    end
    [document_tax_cents - refunded_tax_cents, 0].max
  end

  # Document-currency amount the buyer has actually paid after refunds — the counterpart of
  # non_refunded_total_transaction_amount, used for an invoice's payment total so it is
  # denominated in the same currency as the line items above it.
  def document_non_refunded_total_cents
    return if document_presentment.nil?

    [document_total_cents - buyer_presentment_refunded_cents, 0].max
  end

  def formatted_document_price_per_unit
    format_document_amount(document_price_per_unit_cents)
  end

  def formatted_document_tip
    format_document_amount(document_tip_cents)
  end

  def formatted_buyer_presentment_price
    format_buyer_presentment_amount(buyer_presentment_price_cents)
  end

  def formatted_buyer_presentment_price_per_unit
    format_buyer_presentment_amount(buyer_presentment_price_per_unit_cents)
  end

  def formatted_buyer_presentment_tax
    format_buyer_presentment_amount(buyer_presentment_tax_cents)
  end

  def formatted_buyer_presentment_seller_tax(symbol: true)
    format_buyer_presentment_amount(purchase_presentment.presentment_seller_tax_cents, symbol:)
  end

  def formatted_buyer_presentment_shipping
    format_buyer_presentment_amount(purchase_presentment.presentment_shipping_cents)
  end

  def formatted_buyer_presentment_total
    format_buyer_presentment_amount(purchase_presentment.presentment_total_cents)
  end

  def formatted_tax_amount
    format_price_in_cents(tax_in_purchase_currency)
  end

  def formatted_seller_tax_amount
    format_price_in_cents(seller_taxes_in_purchase_currency)
  end

  def formatted_business_tax_removed_amount
    format_price_in_cents(business_tax_removed_from(displayed_price_cents))
  end

  def formatted_display_price
    format_price_in_cents(displayed_price_cents)
  end

  def formatted_display_price_per_unit
    format_price_in_cents(displayed_price_per_unit_cents)
  end

  # The tip is for the whole purchase, so it comes off before dividing by the quantity.
  def formatted_total_display_price_per_unit
    format_price_in_cents((without_unowed_tax(total_displayed_price_cents) - total_tip_cents) / quantity)
  end

  # Each payment of a commission has its own part of the price and of the tip. These are for both.
  def total_displayed_price_cents
    commission&.total_display_price_cents || displayed_price_cents
  end

  # Tax that a business does not owe comes out of the price first, and out of the tip only when the
  # price cannot hold it.
  def total_tip_cents
    tip_cents = commission&.total_tip_value_cents || tip&.value_cents.to_i
    return tip_cents unless was_priced_tax_inclusive?

    [tip_cents, without_unowed_tax(total_displayed_price_cents)].min
  end

  def total_in_purchase_currency
    usd_cents_to_currency(displayed_price_currency_type, total_transaction_cents, rate_converted_to_usd)
  end

  def formatted_total_transaction_amount(format: :long)
    format_price_in_cents(total_in_purchase_currency, format:)
  end

  def formatted_non_refunded_total_transaction_amount
    total_in_product_currency = usd_cents_to_currency(displayed_price_currency_type, non_refunded_total_transaction_amount, rate_converted_to_usd)
    format_price_in_cents(total_in_product_currency)
  end

  # The amount the buyer has actually paid after refunds, in USD cents.
  # total_transaction_cents is the original charge (price + Gumroad-collected tax),
  # so we subtract everything refunded so far: the refunded principal plus the
  # refunded tax. A fully refunded purchase returns 0, which keeps regenerated
  # invoices honest — they show a $0 payment total instead of the original amount.
  def non_refunded_total_transaction_amount
    total_transaction_cents - gross_amount_refunded_cents
  end

  def formatted_gumroad_tax_amount
    tax_in_product_currency = usd_cents_to_currency(displayed_price_currency_type, gumroad_tax_cents, rate_converted_to_usd)
    format_price_in_cents(tax_in_product_currency)
  end

  def formatted_shipping_amount
    format_price_in_cents(shipping_in_purchase_currency)
  end

  def formatted_affiliate_credit_amount
    Money.new(affiliate_credit_cents).format(symbol: true)
  end

  def format_displayed_price_cents(displayed_price_cents)
    format_price_in_cents(displayed_price_cents)
  end

  def format_document_amount(amount_cents, symbol: true)
    StripeChargeProcessor.format_charge_presentment_amount(amount_cents, document_currency, symbol:)
  end

  def format_buyer_presentment_amount(amount_cents, symbol: true)
    StripeChargeProcessor.format_charge_presentment_amount(amount_cents, buyer_presentment_currency, symbol:)
  end

  def find_enabled_integration(integration_name)
    if variant_attributes.present? && !link.is_physical?
      variant_attributes.first.find_integration_by_name(integration_name)
    else
      link.find_integration_by_name(integration_name)
    end
  end

  # Public: Returns the lowest amount the buyer must be paying for this purchase to be valid.
  # There are special cases for recurring subs charges and pre-order charges, since for these two types of purchases
  # the minimum amount is already calculated and stored in the original subs purchase and pre-order authorization
  # purchase respectively. This way the seller can change the product's price and/or varaints' prices and old
  # subscribers/pre-orderers will be charged the amount that they were shown originally.
  #
  # For other purchases the minimum amount is the price of the product plus the price of the chosen variants
  # minus the amount the buyer saves by using an offer code. Note that the buyer can pay more than this minimum
  # amount if the product is variable pricing.
  #
  # If this is an "upgrade" purchase, i.e. a one-off subscription purchase to bump up to a more expensive tier, this
  # includes a discount for the amount already paid towards the current subscription (`prorated_discount_price_cents`).
  #
  # If this is a "downgrade" purchase (i.e. we are applying a `subscription_plan_change`),
  # we will have recorded the agreed-upon price at the time, which will be set to
  # `perceived_price_cents`, and we will return that.
  #
  # Returns the minimum amount in the product's currency.
  def minimum_paid_price_cents
    return 0 if is_gift_receiver_purchase
    return perceived_price_cents if perceived_price_cents.present? && is_applying_plan_change
    # The balance is fixed by the deposit the buyer already paid, so a later change to the
    # live version price must not raise the floor and strand the completion.
    if perceived_price_cents.present? && is_commission_completion_purchase?
      return [perceived_price_cents.to_i - tip&.value_cents.to_i, 0].max
    end

    if is_recurring_subscription_charge
      minimum_price = subscription.current_subscription_price_cents
    elsif is_preorder_charge?
      minimum_price = preorder.authorization_purchase.displayed_price_cents
    else
      price_before_discount = minimum_paid_price_cents_per_unit_before_discount
      minimum_price_cents = if once_per_cart_fixed_offer_code?
        price_before_discount * quantity - offer_amount_off(price_before_discount * quantity)
      else
        (price_before_discount - offer_amount_off(price_before_discount)) * quantity
      end
      # We allow offer codes larger than the product price, which would make this negative. Floor it
      # at 0 here, before splitting into installments, so a snapshot-backed installment price stays
      # authoritative rather than being overwritten when the live product price later drops.
      minimum_price_cents = 0 if offer_code_for_pricing.present? && minimum_price_cents < 0
      minimum_price_cents = currency_minimum_or_zero(minimum_price_cents) if once_per_cart_fixed_offer_code?

      minimum_price_cents *= purchasing_power_parity_factor if is_purchasing_power_parity_discounted? && link.purchasing_power_parity_enabled? && offer_code_for_pricing.blank?
      # The client rounds the discounted total before splitting it; float residue would otherwise double in the split.
      minimum_price_cents = minimum_price_cents.round if is_installment_payment

      minimum_price = minimum_price_cents

      if is_commission_completion_purchase
        minimum_price *= (1 - Commission::COMMISSION_DEPOSIT_PROPORTION)
      elsif link.native_type == Link::NATIVE_TYPE_COMMISSION
        minimum_price *= Commission::COMMISSION_DEPOSIT_PROPORTION
      elsif is_installment_payment
        minimum_price = calculate_installment_payment_price_cents(minimum_price_cents)
      end

      # If a PPP discount decreases the price to a value lower than the minimum, round the price up to the minimum.
      if is_purchasing_power_parity_discounted && minimum_price_cents != 0 && minimum_price_cents < link.currency["min_price"]
        minimum_price = link.currency["min_price"]
      end
    end

    if is_upgrade_purchase && prorated_discount_price_cents
      minimum_price -= prorated_discount_price_cents
    end

    minimum_price.round
  end

  def minimum_paid_price_cents_per_unit_before_discount
    base_product_price_cents + variant_extra_cost
  end

  def payment_cents
    price_cents - fee_cents
  end

  def increment_affiliates_balance!
    if credits_direct_affiliate?
      post_affiliate_credit!(direct_affiliate, direct_affiliate_credit_cents.to_i, determine_direct_affiliate_fee_cents, direct: true)
    end

    post_affiliate_credit!(affiliate, own_affiliate_credit_cents, determine_affiliate_fee_cents) if own_affiliate_credit_cents > 0
  end

  # Posts one affiliate's credit on this purchase — its credit row and balance, then the
  # transfer-or-balance branch — so the collaborator and a direct affiliate credited beside it
  # follow the same payout path. `using_gumroad_merchant_account_for_affiliate_user?` short-circuits
  # the transfer for every affiliate today, so this only moves the balance.
  def post_affiliate_credit!(affiliate_record, amount_cents, fee_cents, direct: false)
    return unless amount_cents.to_i > 0
    return if (direct ? direct_affiliate_credit : affiliate_credit).present?

    affiliate_user = affiliate_record.affiliate_user
    affiliate_balance = create_affiliate_balance_transaction!(affiliate_user, amount_cents).balance

    posted_here = false
    credit = with_purchase_row_locked do
      AffiliateCredit.find_by(purchase_id: id, is_direct_affiliate_credit: direct) || begin
        posted_here = true
        AffiliateCredit.create!(
          purchase: self,
          affiliate: affiliate_record,
          affiliate_balance:,
          affiliate_amount_cents: amount_cents,
          affiliate_fee_cents: fee_cents.ceil,
          is_direct_affiliate_credit: direct,
          basis_points: direct ? direct_affiliate_basis_points : collaborator_basis_points,
        )
      end
    end
    direct ? (self.direct_affiliate_credit = credit) : (self.affiliate_credit = credit)

    return unless posted_here
    return if using_gumroad_merchant_account_for_affiliate_user?

    if (transfer_account = merchant_account_for_affiliate_user(affiliate_record))&.charge_processor_merchant_id
      logger.info("Transferring affiliate Credits for: #{id}")

      StripeTransferAffiliateCredits.transfer_funds_to_account(
        description: "Affiliate Credits:#{statement_description}",
        transfer_group: id,
        stripe_account_id: transfer_account.charge_processor_merchant_id,
        amount_cents:,
        related_charge_id: stripe_transaction_id
      )
    else
      MerchantRegistrationMailer.account_needs_registration_to_user(
        affiliate_record.id,
        StripeChargeProcessor.charge_processor_id
      ).deliver_later(queue: "critical")
    end
  end

  def create_affiliate_balance_transaction!(affiliate_user, amount_cents)
    affiliate_issued_amount = BalanceTransaction::Amount.create_issued_amount_for_affiliate(issued_affiliate_cents: amount_cents)
    affiliate_holding_amount = BalanceTransaction::Amount.create_holding_amount_for_affiliate(issued_affiliate_cents: amount_cents)

    find_or_create_balance_transaction!(
      user: affiliate_user,
      merchant_account: affiliate_merchant_account,
      issued_amount: affiliate_issued_amount,
      holding_amount: affiliate_holding_amount,
      update_user_balance: update_user_balance_in_transaction_for_affiliate
    )
  end

  # True when this purchase credits a direct affiliate on top of the collaborator in `affiliate`.
  # Decided once, at checkout (Purchase::CreateService), so later refunds and disputes follow the
  # sale's split even if the product's collaborator or affiliates change.
  def credits_direct_affiliate?
    direct_affiliate_id.present? && affiliate.present? && affiliate.collaborator? && direct_affiliate.present?
  end

  def direct_affiliate
    return @direct_affiliate if defined?(@direct_affiliate) && @direct_affiliate&.id == direct_affiliate_id
    @direct_affiliate = direct_affiliate_id.present? ? DirectAffiliate.find_by(id: direct_affiliate_id) : nil
  end

  # Records `candidate` as the direct affiliate of a collab purchase. Only a direct affiliate of this
  # product's seller qualifies, never the collaborator or the seller themself. Returns whether it was
  # recorded.
  def assign_direct_affiliate_for_collab(candidate)
    return false unless candidate.is_a?(DirectAffiliate) && affiliate&.collaborator?
    return false unless candidate.seller_id == link.user_id
    return false if candidate.affiliate_user_id.in?([link.user_id, affiliate.affiliate_user_id])

    self.direct_affiliate_id = candidate.id
    true
  end

  # Carries the direct affiliate of `original` (a renewal, preorder charge or commission completion)
  # over to this purchase, under the same rules as checkout.
  def inherit_direct_affiliate_from(original, eligible:)
    return unless original.credits_direct_affiliate? && affiliate&.collaborator?
    candidate = original.direct_affiliate
    return unless eligible.call(candidate)
    return unless candidate.seller_id == link.user_id
    return if candidate.affiliate_user_id.in?([link.user_id, affiliate.affiliate_user_id])

    self.direct_affiliate_id = candidate.id
  end

  # The part of `affiliate_credit_cents` that belongs to `affiliate`. Equal to it unless the
  # purchase also credits a direct affiliate, in which case `affiliate_credit_cents` is the sum.
  def own_affiliate_credit_cents
    affiliate_credit_cents.to_i - (credits_direct_affiliate? ? direct_affiliate_credit_cents.to_i : 0)
  end

  # Every credit row of this purchase: the collaborator's or affiliate's, plus the direct
  # affiliate's on a collab purchase that has one.
  def all_affiliate_credits
    [affiliate_credit, direct_affiliate_credit].compact
  end

  def increment_sellers_balance!
    return if price_cents == 0

    increment_affiliates_balance!

    return unless charged_using_gumroad_merchant_account?

    # A retry has no flow of funds to rebuild the amounts from, so use the posted credit when there is one.
    if (seller_balance_transaction = balance_transactions.where(user: seller).where.not(balance_id: nil).last)
      self.purchase_success_balance = seller_balance_transaction.balance
      save! if purchase_success_balance_id != seller_balance_transaction.balance_id
      return
    end

    seller_issued_amount = BalanceTransaction::Amount.create_issued_amount_for_seller(
      flow_of_funds:,
      issued_net_cents: payment_cents - affiliate_credit_cents,
      canonical_issued_amount: presentment_canonical_issued_amount
    )

    seller_holding_amount = BalanceTransaction::Amount.create_holding_amount_for_seller(
      flow_of_funds:,
      issued_net_cents: payment_cents - affiliate_credit_cents,
      canonical_issued_amount: presentment_canonical_issued_amount,
      merchant_account:
    )

    seller_balance_transaction = find_or_create_balance_transaction!(
      user: seller,
      merchant_account:,
      issued_amount: seller_issued_amount,
      holding_amount: seller_holding_amount,
      update_user_balance: charged_using_gumroad_merchant_account?
    )

    self.purchase_success_balance = seller_balance_transaction.balance
    save!
  end

  # Returns the one credit `user` gets for this purchase, and adds it to their balance.
  #
  # Two processes can finish the same purchase at the same time, so the check and the insert happen
  # under the purchase row lock. The balance is updated after that lock is released: many sales share
  # one Balance row, and BalanceTransaction#update_balance! already applies a transaction only once.
  # That also means a credit left without a balance by a crash is completed here, not written again.
  def find_or_create_balance_transaction!(user:, merchant_account:, issued_amount:, holding_amount:, update_user_balance:)
    balance_transaction = with_purchase_row_locked do
      BalanceTransaction.where(purchase_id: id, user:).last ||
        BalanceTransaction.create!(user:, merchant_account:, purchase: self, issued_amount:, holding_amount:, update_user_balance: false)
    end
    balance_transaction.update_balance! if update_user_balance
    balance_transaction
  end

  # Unlike `with_lock`, this keeps unsaved changes: the charge data is not always saved at this point.
  def with_purchase_row_locked
    ApplicationRecord.connected_to(role: :writing) do
      self.class.transaction do
        yield self.class.lock.where(id:).pick(:purchase_state)
      end
    end
  end

  def notify_seller!
    return if webhook_failed || is_bundle_product_purchase? || is_commission_completion_purchase?

    # Dont send the seller email if this is the original charge purchase for a preorder, because we send the preorder summary email
    # once all preorders have been charged once.
    return if preorder.present? && preorder.purchases.count == 2

    after_commit do
      next if destroyed?
      ContactingCreatorMailer.notify(id).deliver_later(queue: "critical", wait: 3.seconds)
    end
  end

  def notify_affiliate!
    notify_direct_affiliate_of_collab_sale!
    return unless affiliate.affiliate_user.enable_payment_email?
    # Matches `increment_affiliates_balance!`: a cut that floors below zero is never posted.
    return unless own_affiliate_credit_cents > 0

    after_commit do
      next if destroyed?
      AffiliateMailer.notify_affiliate_of_sale(id).deliver_later
    rescue => e
      Rails.logger.error("Failed to enqueue affiliate sale notification for purchase_id=#{id} affiliate_id=#{affiliate_id}: #{e.class}: #{e.message}")
    end
  end

  def notify_direct_affiliate_of_collab_sale!
    return unless credits_direct_affiliate?
    return unless direct_affiliate.affiliate_user.enable_payment_email?
    return if direct_affiliate_credit_cents.to_i == 0

    after_commit do
      next if destroyed?
      AffiliateMailer.notify_affiliate_of_sale(id, true).deliver_later
    rescue => e
      Rails.logger.error("Failed to enqueue direct affiliate sale notification for purchase_id=#{id} direct_affiliate_id=#{direct_affiliate_id}: #{e.class}: #{e.message}")
    end
  end

  def create_product_affiliate
    return unless affiliate.present? && affiliate.global?

    # Never return create_if_missing!'s "already assigned" false: state_machines terminates the
    # after_transition chain on a callback returning exactly false, silently skipping every
    # callback queued below this one — the sale ping included.
    ProductAffiliate.create_if_missing!(affiliate:, product: link)
    nil
  end

  def create_url_redirect_for_failed_purchase
    # Creating a url redirect for purchases which are failed but will appear to have gone through to buyer. create_url_redirect! is usually called
    # on the state machine transition to successful, so we are manually calling this method for failed purchases which are being fake.
    # The buyer is assumed to be committing fraudulent behavior so the rendering of the "product" to it doesn't really matter as they will
    # not be consuming it anyway.
    create_url_redirect!
  end

  def create_artifacts_and_send_receipt!
    if link.is_bundle
      self.update!(is_bundle_purchase: true)
      link.bundle_products.alive.each do |bundle_product|
        Purchase::CreateBundleProductPurchaseService.new(self, bundle_product).perform
      end
      purchase_custom_fields.reload
    end
    create_commission! if is_commission_deposit_purchase?
    create_url_redirect!
    create_license!
    send_receipt
  end

  def create_url_redirect!
    return if url_redirect
    return if is_gift_sender_purchase
    return if is_commission_completion_purchase?

    self.url_redirect = UrlRedirect.create!(purchase: self, link:, is_rental:)
  end

  def create_license!
    return if is_gift_sender_purchase
    return unless uses_license_key?

    # The license canonically lives on the original purchase — #license reads it
    # from there for a charge row — so a charge-triggered mint must write there
    # too, or it creates an orphan the getter can never see again.
    holder = is_recurring_subscription_charge ? subscription.original_purchase : self
    return if holder.license.present?

    # Concurrent swaps can both observe the license as missing; the row lock
    # serializes them and the re-check lets only one mint. Lock without reloading the
    # holder (no with_lock): this runs inside the state transition, and a reload clears
    # the saved changes the after_commit callbacks read to see that the state changed.
    holder.transaction do
      Purchase.lock.where(id: holder.id).pick(:id)
      next if holder.reload_license.present?

      license = holder.create_license
      link.licenses << license
      license
    end
  end

  def license
    return subscription.original_purchase.license if is_recurring_subscription_charge

    super
  end

  def create_commission!
    return unless is_commission_deposit_purchase
    return if commission.present?

    Commission.create!(deposit_purchase: self, status: Commission::STATUS_IN_PROGRESS)
  end

  def commission
    if is_commission_deposit_purchase
      commission_as_deposit
    elsif is_commission_completion_purchase
      commission_as_completion
    end
  end

  def from_foreign_currency?
    !displayed_price_currency_type.to_s.casecmp("usd").zero?
  end

  def displayed_price_currency_type
    self[:displayed_price_currency_type].to_sym
  end

  def shipping_information
    return {} unless require_shipping?

    shipping_info = {}
    %w[full_name street_address country state zip_code city].each do |attr|
      shipping_info[attr.to_sym] = send(attr.to_sym) || ""
    end

    shipping_info
  end

  # Whether this order needed delivery when it was placed. The live product flags are
  # seller-mutable after checkout, so anything arguing about what the buyer was owed — dispute
  # evidence, most of all — must read the product as it stood at purchase time. Falls back to the
  # live product when no version covers the purchase, or when the purchase is mid-checkout and
  # has no created_at yet — the live product IS its checkout state.
  #
  # `purchases.created_at` has no sub-second precision, so the real checkout instant is somewhere
  # in [created_at, created_at + 1s). Resolve at the END of that window: a product saved a few
  # milliseconds after its own creation row otherwise reifies at its pre-save state and reads as
  # digital. The widened window cannot admit a seller flipping shipping post-checkout — that never
  # lands inside the same second as the sale.
  def required_delivery_at_checkout?
    product = (link.paper_trail.version_at(created_at + 1.second) if created_at) || link
    product.is_physical? || product.require_shipping? || printed_edition?
  end

  def require_shipping?
    link.require_shipping? || printed_edition?
  end

  # Whether this sale sends the buyer a parcel: a physical product, or the printed copy of a digital one.
  # Not the same as `require_shipping?`, which a digital product can also have on only to ask for an address.
  def ships_physical_good?
    link.is_physical? || printed_edition?
  end

  def printed_edition?
    return true if is_printed_edition_purchase?

    # Later charges copy the first sale's flag, so only a checkout may read the live switch.
    return false unless new_record? && !is_preorder_charge? && !is_recurring_subscription_charge

    # A bundle is one parcel, so the bundle's own purchase carries the address, the shipping and the
    # tracking for every printed copy inside it. The purchases of its products do not.
    !is_bundle_product_purchase && (variant_attributes.any?(&:ships_as_printed_edition?) || link.printed_bundle_products.any?)
  end

  def gross_amount_refunded_cents
    amount_refunded_cents + gumroad_tax_refunded_cents
  end

  # All four "refunded so far" sums exclude REVERSED failed refunds (see
  # Refund.effective): a failed refund is one the buyer's bank returned after
  # acceptance (async bank-transfer methods), meaning the buyer never received the
  # money. Once the balance debits have been reversed, counting those rows would
  # permanently understate amount_refundable_cents and block re-refunding the
  # purchase. Failed refunds that were NOT auto-reversed still count — the seller
  # is still debited for them until a human resolves the exception.
  def amount_refunded_cents
    # When the refunds association is already loaded (batch serializers like the
    # mobile purchases endpoints preload it), sum in memory using Refund#effective?
    # (the documented in-memory mirror of the .effective scope) instead of issuing
    # a per-purchase SUM query — that per-row SUM is the N+1 Sentry flags on
    # Api::Mobile::PurchasesController#search. Callers that haven't preloaded
    # refunds (including every refund-processing write path) fall through to the
    # DB-backed aggregate, so bulk SQL writes still see fresh state.
    if association(:refunds).loaded?
      # .to_i mirrors SQL SUM semantics, which skips NULL amount_cents rows.
      refunds.select(&:effective?).sum { |refund| refund.amount_cents.to_i }
    else
      refunds.effective.sum(:amount_cents)
    end
  end

  def fee_refunded_cents
    refunds.effective.sum(:fee_cents)
  end

  def tax_refunded_cents
    refunds.effective.sum(:creator_tax_cents)
  end

  def gumroad_tax_refunded_cents
    refunds.effective.sum(:gumroad_tax_cents)
  end

  def gross_amount_refundable_cents
    amount_refundable_cents + gumroad_tax_refundable_cents
  end

  def amount_refundable_cents
    return 0 unless charge_processor_id.in?(ChargeProcessor.charge_processor_ids) # We can't refund purchases where we've removed support for the payment method
    price_cents - amount_refunded_cents
  end

  # The refund amounts a seller sees and types are on the price the buyer saw. For a tax-inclusive
  # price that includes the tax.
  def listed_amount_refundable_cents(refundable_cents = amount_refundable_cents)
    return refundable_cents if !was_priced_tax_inclusive? || refundable_cents.zero?

    refundable_cents + gumroad_tax_cents - refunds_that_moved_money.sum { _1.gumroad_tax_cents.to_i }
  end

  def amount_refundable_in_currency
    amount_in_cents = usd_cents_to_currency(displayed_price_currency_type, listed_amount_refundable_cents, rate_converted_to_usd)
    # Sales JSON display path: soft-fail unknown codes via MoneyFormatter.
    MoneyFormatter.format(amount_in_cents, displayed_price_currency_type, no_cents_if_whole: true, symbol: false)
  end

  def amount_refundable_cents_in_currency
    usd_cents_to_currency(displayed_price_currency_type, listed_amount_refundable_cents, rate_converted_to_usd)
  end

  # The entered amount in USD. For a tax-inclusive price it is what the buyer gets back.
  def entered_refund_amount_cents(amount)
    amount_cents = (amount.to_d * unit_scaling_factor(displayed_price_currency_type)).to_i
    get_usd_cents(displayed_price_currency_type, amount_cents, rate: rate_converted_to_usd)
  end

  # The part of the amount that is price, in USD. The refund adds the tax for it.
  def refunding_amount_cents(amount)
    price_in_refund_cents(entered_refund_amount_cents(amount))
  end

  # A refund on a tax-inclusive price takes price and tax in the proportion that is left of them, so
  # that several partial refunds never return more of one than was paid.
  def price_in_refund_cents(refund_cents)
    return refund_cents if !was_priced_tax_inclusive? || amount_refundable_cents.zero?

    (refund_cents * amount_refundable_cents.to_r / listed_amount_refundable_cents).round
  end

  def gumroad_tax_refundable_cents
    ApplicationRecord.connected_to(role: :writing) do
      gumroad_tax_cents - gumroad_tax_refunded_cents
    end
  end

  def mark_giftee_purchase_as_refunded(is_partially_refunded: false)
    giftee_purchase = gift_given.present? ? gift_given.giftee_purchase : nil
    return if giftee_purchase.nil?

    if is_partially_refunded
      giftee_purchase.stripe_partially_refunded = true
    else
      giftee_purchase.stripe_refunded = true
    end

    giftee_purchase.save!
  end

  def made_before_bundle?
    return false unless is_bundle_purchase?

    first_product_added_at = link.bundle_products.minimum(:created_at)
    first_product_added_at.present? && created_at < first_product_added_at.change(usec: 0)
  end

  # Whether this bundle purchase has content of its own to show, next to the products it includes.
  # `LibraryPresenter#bundle_page_purchases` is the same rule as a query: keep the two in step.
  def opens_bundle_page?
    made_before_bundle? || (is_bundle_purchase? && link.has_bundle_page?)
  end

  def mark_product_purchases_as_refunded!(is_partially_refunded:)
    return unless is_bundle_purchase?

    product_purchases.each do |product_purchase|
      if is_partially_refunded
        product_purchase.update!(stripe_partially_refunded: true)
      else
        product_purchase.update!(stripe_refunded: true)
      end
    end
  end

  def mark_giftee_purchase_as_chargeback
    giftee_purchase = gift_given.present? ? gift_given.giftee_purchase : nil
    return if giftee_purchase.nil?
    # Already marked (e.g. a replayed dispute webhook re-running its side effects) —
    # rewriting the date would move the recorded chargeback time for no reason.
    return if giftee_purchase.chargeback_date.present?

    giftee_purchase.chargeback_date = DateTime.current
    giftee_purchase.save!
  end

  def fail_gift_legs!
    gift = gift_given
    return if gift.nil?

    # A gift leg that no longer validates must not roll back the gifter's own failure.
    if gift.in_progress? && !gift.mark_failed
      ErrorNotifier.notify("Could not mark gift as failed", gift_id: gift.id, errors: gift.errors.full_messages)
    end
    giftee_purchase = gift.giftee_purchase
    if giftee_purchase&.in_progress? && !giftee_purchase.mark_gift_receiver_purchase_failed
      ErrorNotifier.notify("Could not mark giftee purchase as failed", purchase_id: giftee_purchase.id, errors: giftee_purchase.errors.full_messages)
    end
  end

  def mark_giftee_purchase_as_chargeback_reversed
    giftee_purchase = gift_given.present? ? gift_given.giftee_purchase : nil
    return if giftee_purchase.nil?

    giftee_purchase.chargeback_reversed = true
    giftee_purchase.save!
  end

  def mark_product_purchases_as_chargedback!
    return unless is_bundle_purchase?
    product_purchases.each do |product_purchase|
      # Skip children that are already charged back (e.g. a replayed dispute webhook
      # re-running its side effects) so their original chargeback timestamp is preserved.
      next if product_purchase.chargeback_date.present?

      product_purchase.update!(chargeback_date: DateTime.current)
    end
  end

  def mark_product_purchases_as_chargeback_reversed!
    return unless is_bundle_purchase?
    product_purchases.each do |product_purchase|
      product_purchase.update!(chargeback_reversed: true)
    end
  end

  def mark_giftee_purchase_as_not_chargeback_reversed
    giftee_purchase = gift_given.present? ? gift_given.giftee_purchase : nil
    return if giftee_purchase.nil?

    giftee_purchase.chargeback_reversed = false
    giftee_purchase.save!
  end

  def mark_product_purchases_as_not_chargeback_reversed!
    return unless is_bundle_purchase?
    product_purchases.each do |product_purchase|
      product_purchase.update!(chargeback_reversed: false)
    end
  end

  # Public: Sets the price on the purchase object and attempts to charge the user's card.
  # Attaches a resulting `charge_intent` to the purchase. The charge intent can succeed immediately
  # (if no user action is required), fail immediately, or require user action.
  #
  # Params:
  #   - `off_session`: if set to true, it means there's no user in session and customer authentication is impossible.
  #                    We should attempt the charge and fail immediately if it requires user action.
  #
  #                    if set to `false`, it means we have a user in session and if charge requires further authentication,
  #                    the method should succeed and attach a `charge_intent` with `requires_action? == true`.
  def process!(off_session: true, locked_rate: nil)
    prepare_for_charge!(locked_rate:)
    charge!(off_session:)
  end

  def charge!(off_session: true)
    return if chargeable.nil?
    # Buyer-level ring refusal (see Purchase::ChargebackRingSignal). Checked here, before
    # create_charge_intent, so a refused purchase provably never reaches the processor;
    # card_country is set by prepare_chargeable_for_charge! which has already run.
    return if refuse_charge_for_chargeback_ring_signal?

    self.charge_intent = create_charge_intent(chargeable, off_session:)
    return if errors.present?

    if charge_intent.succeeded?
      charge_data_saved = save_charge_data(charge_intent.charge,
                                           chargeable:,
                                           allow_missing_flow_of_funds: processor_settlement_deferrable?)
      unless charge_data_saved
        FinalizeBuyerPresentmentPurchaseJob.perform_in(FinalizeBuyerPresentmentPurchaseJob::INITIAL_DELAY, id)
      end
    end

    unless charge_intent.succeeded? || waiting_for_card_confirmation? || (charge_intent.is_a?(StripeChargeIntent) && charge_intent.processing?)
      errors.add :base, "Sorry, something went wrong."
    end
  end

  def waiting_for_card_confirmation?
    charge_intent&.requires_action? || charge_intent.is_a?(StripeChargeIntent::Unconfirmed)
  end

  def processor_payment_intent_id = processor_payment_intent&.intent_id

  def membership_payment_reversed?
    return false unless membership_card_action && charge_intent&.succeeded?

    charge_intent.charge.refunded || charge_intent.charge.disputed
  end

  def confirm_charge_intent!
    return if processor_payment_intent_id.blank?

    self.charge_intent = ChargeProcessor.confirm_payment_intent!(merchant_account, processor_payment_intent_id)

    if charge_intent.succeeded?
      # Stripe can deliver the success event after the charge has been reversed.
      return if membership_payment_reversed?

      # Presentment and seller-held Stripe charges may not have settlement data yet right after an
      # SCA confirmation; defer like the create path does instead of crashing on a blank
      # flow of funds. FinalizeBuyerPresentmentChargeJob completes the purchase later.
      save_charge_data(charge_intent.charge, allow_missing_flow_of_funds: processor_settlement_deferrable?)
    else
      errors.add :base, "Sorry, something went wrong."
    end

  rescue ChargeProcessorFxQuoteInvalidError => e
    # SCA confirmation happens minutes after PaymentIntent creation, so the locked FX quote
    # can expire or drift-invalidate in between; the buyer must re-quote and retry.
    logger.info "Buyer currency quote invalidated while confirming charge intent: #{e.message} in purchase: #{external_id}"
    errors.add :base, Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE
    self.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID
    nil
  rescue ChargeProcessorInvalidRequestError => e
    # The processor rejected our request as malformed — a deterministic failure on our side,
    # not an outage. Record it under its own code so a code regression shows up in monitoring
    # instead of hiding inside Stripe-outage noise. Retry behavior is unchanged.
    logger.error "Error while confirming charge intent: #{e.message} in purchase: #{external_id}"
    errors.add :base, PurchaseErrorCode.buyer_facing_message(PurchaseErrorCode::PROCESSOR_INVALID_REQUEST, e.processor_error_code)
    self.error_code = PurchaseErrorCode::PROCESSOR_INVALID_REQUEST
    self.stripe_error_code = e.processor_error_code if stripe_error_code.blank?
    nil
  rescue ChargeProcessorUnavailableError => e
    logger.error "Error while confirming charge intent: #{e.message} in purchase: #{external_id}"
    errors.add :base, "There is a temporary problem, please try again (your card was not charged)."
    self.error_code = PurchaseErrorCode::STRIPE_UNAVAILABLE
    nil
  rescue ChargeProcessorCardError => e
    self.stripe_error_code = e.error_code
    self.stripe_transaction_id = e.charge_id
    self.was_zipcode_check_performed = true if e.error_code == "incorrect_zip"
    logger.info "Error while confirming charge intent: #{e.message} in purchase: #{external_id}"
    errors.add :base, PurchaseErrorCode.customer_error_message(e.message)
    nil
  end

  # Attempts to cancel charge intent, assuming it hasn't succeeded or failed yet.
  # Returns `true` if successfully cancelled, `false` otherwise.
  def cancel_charge_intent
    return false if processor_payment_intent_id.nil?

    begin
      cancel_charge_intent!
      true
    rescue ChargeProcessorError => e
      logger.info "Error while cancelling charge intent: #{e.message} in purchase: #{id}"
      false
    end
  end

  # Attempts to cancel charge intent, assuming it hasn't succeeded or failed yet.
  # Raises a ChargeProcessorError error if there's an error canceling the charge intent.
  def cancel_charge_intent!
    ChargeProcessor.cancel_payment_intent!(merchant_account, processor_payment_intent_id)
    Purchase::MarkFailedService.new(self).perform
    # A client-confirm checkout that prepared a method-forced (iDEAL/Bancontact)
    # PaymentIntent persisted buyer-currency presentment rows at prepare time. The
    # intent is now canceled — Stripe emits payment_intent.canceled, which we don't
    # consume, so this is the only place an abandoned checkout's snapshot gets cleaned
    # up. There is no separate intent-expiry path either: stale client-confirm intents
    # are always canceled here by FailAbandonedPurchaseWorker. A fresh checkout builds
    # a new charge and re-persists its own snapshot, so at most one live set remains.
    charge.destroy_presentment_records! if charge&.client_confirmed?
  end

  # Does early what handle_event_failed! does on payment_intent.payment_failed, and also cancels
  # the intent so the old tab cannot re-confirm it. Only a declined attempt qualifies
  # (requires_payment_method with a last_payment_error); any other status can still settle.
  # Read or cancel errors leave the purchase in_progress.
  def fail_if_payment_intent_failed!
    return false unless in_progress? && processor_payment_intent_id.present? && merchant_account.present?

    begin
      payment_intent = ChargeProcessor.get_charge_intent(merchant_account, processor_payment_intent_id)&.payment_intent
    rescue StandardError => e
      logger.info "Could not read payment intent for purchase #{id}: #{e.class} #{e.message}"
      return false
    end
    return false unless payment_intent&.status == StripeIntentStatus::REQUIRES_PAYMENT_METHOD

    last_payment_error = payment_intent[:last_payment_error]
    return false if last_payment_error.blank?

    stripe_error_code = StripeChargeProcessor.error_code_from_last_payment_error(last_payment_error.to_hash.stringify_keys)
    with_lock do
      next false unless in_progress?

      ChargeProcessor.cancel_payment_intent!(merchant_account, processor_payment_intent_id)
      # A cart charge funds every purchase in it from this one intent, so they fail together.
      (charge&.charged_purchases || [self]).each do |purchase|
        purchase = self if purchase.id == id
        purchase.with_lock do
          next unless purchase.in_progress?

          purchase.stripe_error_code = stripe_error_code if stripe_error_code.present?
          Purchase::MarkFailedService.new(purchase).perform
        end
      end
      charge.destroy_presentment_records! if charge&.client_confirmed?
      failed?
    rescue ChargeProcessorError => e
      logger.info "Could not cancel failed payment intent for purchase #{id}: #{e.message}"
      false
    end
  end

  # Attempts to cancel setup intent, assuming it hasn't succeeded or failed yet.
  # Raises a ChargeProcessorError error if there's an error canceling the setup intent.
  def cancel_setup_intent!
    ChargeProcessor.cancel_setup_intent!(merchant_account, processor_setup_intent_id)
    Purchase::MarkFailedService.new(self).perform
  end

  def calculate_display_price_with_discounts
    if once_per_cart_discount_allocation.present? && !has_cached_offer_code?
      allocated_offer_code = OfferCode.find_by(id: once_per_cart_discount_allocation[:offer_code_id])
      if allocated_offer_code&.is_cents? && allocated_offer_code.once_per_cart?
        discount = build_purchase_offer_code_discount(
          offer_code: allocated_offer_code,
          offer_code_amount: once_per_cart_discount_allocation[:amount_cents],
          offer_code_is_percent: false,
          once_per_cart: true,
          pre_discount_minimum_price_cents: minimum_paid_price_cents_per_unit_before_discount,
          duration_in_months: link.is_recurring_billing? ? allocated_offer_code.duration_in_months : nil
        )
        discount.once_per_cart_allocation_id = once_per_cart_discount_allocation[:allocation_id]
        discount.pre_discount_displayed_price_cents = verified_pre_discount_displayed_price_cents
      end
    end

    if offer_code.present? && !has_cached_offer_code?
      resolved_discount = resolved_offer_code_discount_for_buyer
      if resolved_discount.present?
        offer_code_is_percent = resolved_discount[:type] == "percent"
        offer_code_amount = offer_code_is_percent ? resolved_discount[:percents] : resolved_discount[:cents]
        self.build_purchase_offer_code_discount(offer_code:, offer_code_amount:, offer_code_is_percent:,
                                                once_per_cart: !offer_code_is_percent && offer_code.once_per_cart?,
                                                pre_discount_minimum_price_cents: minimum_paid_price_cents_per_unit_before_discount,
                                                pre_discount_displayed_price_cents: verified_pre_discount_displayed_price_cents,
                                                duration_in_months: link.is_recurring_billing? ? offer_code.duration_in_months : nil)
      else
        @offer_code_invalid_for_buyer = true
        @offer_code_invalid_for_gift = is_gift_sender_purchase?
        reject_existing_customer_offer_code
        self.offer_code = nil
      end
    end

    determine_customized_price_cents || calculate_price_range_cents || minimum_paid_price_cents
  end

  def set_price_and_rate(locked_rate: nil)
    self.displayed_price_cents = calculate_display_price_with_discounts
    self.build_purchasing_power_parity_info(factor: purchasing_power_parity_factor) if is_purchasing_power_parity_discounted? && purchasing_power_parity_factor < 1
    self.displayed_price_currency_type = link.price_currency_type
    # Reusing the quote's bound rate here (rather than a fresh `get_rate`) keeps this
    # purchase's total in agreement with what BuyerCurrencyQuote.verify! signed
    # (gumroad-private#1958) — a cache refresh between quote and charge would otherwise
    # disagree with the token by a few cents and fail closed as buyer_currency_quote_invalid.
    self.price_cents = locked_rate.present? ? get_usd_cents(displayed_price_currency_type, displayed_price_cents, rate: locked_rate) : displayed_price_usd_cents
    self.rate_converted_to_usd = locked_rate.present? ? locked_rate.to_s : get_rate(displayed_price_currency_type)
    self.total_transaction_cents = self.price_cents
    self.affiliate_credit_cents = determine_affiliate_balance_cents
    self.tax_cents = 0
    self.gumroad_tax_cents = 0
    self.shipping_cents = 0
    self.fee_cents = 0
  end

  def inherit_offer_code_from(reference_purchase)
    discount = reference_purchase.purchase_offer_code_discount
    self.offer_code = discount&.offer_code || reference_purchase.offer_code
    return if discount.blank?

    build_purchase_offer_code_discount(
      offer_code: discount.offer_code,
      offer_code_amount: discount.offer_code_amount,
      offer_code_is_percent: discount.offer_code_is_percent,
      once_per_cart: discount.once_per_cart,
      once_per_cart_allocation_id: discount.once_per_cart_allocation_id,
      pre_discount_minimum_price_cents: discount.pre_discount_minimum_price_cents,
      pre_discount_displayed_price_cents: discount.pre_discount_displayed_price_cents,
      duration_in_months: discount.duration_in_months
    )
  end

  # Client-confirm purchases have no card country at create time (it comes from the
  # ConfirmationToken at prepare), so the location guard runs once it is recorded.
  def verify_deferred_tax_location
    self.tax_location_check_deferred = false
    tax_location_valid?
  end

  def prepare_for_charge!(locked_rate: nil)
    reservable_offer_code = offer_code if offer_code&.is_cents? && offer_code.once_per_cart? &&
      offer_code.max_purchase_count.present? &&
      !does_not_count_towards_max_purchases && !is_test_purchase?

    self.chargeable = process_without_charging!(reservable_offer_code:, locked_rate:)
  end

  # Returns false when another process marked the purchase successful first.
  def update_balance_and_mark_successful!
    if is_test_purchase?
      set_succeeded_at
      mark_test_successful!
    elsif is_free_trial_purchase?
      mark_not_charged!
    elsif is_gift_receiver_purchase?
      mark_gift_receiver_purchase_successful!
    else
      set_succeeded_at
      increment_sellers_balance!
      mark_successful_once!
    end
  end

  # The transition sends the receipt, the seller's email and the webhooks, so only one process may run it.
  def mark_successful_once!
    with_purchase_row_locked do |current_state|
      next mark_successful! unless in_progress? && current_state == "successful"

      reload
      false
    end
  end

  def requires_sca?
    setup_intent&.requires_action? || charge_intent&.requires_action?
  end

  def time_fields
    fields = attributes.keys.keep_if { |key| key.include?("_at") && send(key) }
    fields << "chargeback_date" if chargeback_date
    fields
  end

  def process_refund_or_chargeback_for_affiliate_credit_balance(flow_of_funds, refund: nil, dispute: nil, refund_cents: 0, fee_cents: 0, credit: nil)
    credit ||= affiliate_credit
    # A collab purchase that also credits a direct affiliate keeps the sum of both credits in
    # affiliate_credit_cents, so each credit is compared against its own amount instead.
    total_credit_cents = credits_direct_affiliate? ? credit&.amount_cents.to_i : affiliate_credit_cents
    return if total_credit_cents == 0 || refund_cents == 0

    affiliate_credit = credit
    issued_currency, holding_currency = affiliate_reversal_currencies(credit:)
    affiliate_issued_amount = BalanceTransaction::Amount.create_issued_amount_for_affiliate(issued_affiliate_cents: -1 * refund_cents, currency: issued_currency)
    affiliate_holding_amount = BalanceTransaction::Amount.create_holding_amount_for_affiliate(issued_affiliate_cents: -1 * refund_cents, currency: holding_currency)

    affiliate_balance_transaction = BalanceTransaction.create!(
      user: affiliate_credit.affiliate_user,
      merchant_account: affiliate_merchant_account,
      refund:,
      dispute:,
      issued_amount: affiliate_issued_amount,
      holding_amount: affiliate_holding_amount,
      update_user_balance: update_user_balance_in_transaction_for_affiliate
    )

    if refund
      affiliate_credit.affiliate_credit_refund_balance = affiliate_balance_transaction.balance
    elsif dispute
      affiliate_credit.affiliate_credit_chargeback_balance = affiliate_balance_transaction.balance
    end
    affiliate_credit.save!

    if total_credit_cents != refund_cents
      affiliate_partial_refunds.create!(
        total_credit_cents:,
        amount_cents: refund_cents,
        fee_cents:,
        balance: affiliate_balance_transaction.balance,
        seller:,
        affiliate: affiliate_credit.affiliate,
        affiliate_user: affiliate_credit.affiliate_user,
        affiliate_credit:,
      )
    end
  end

  def process_refund_or_chargeback_for_purchase_balance(flow_of_funds, refund: nil, dispute: nil, refund_cents: 0)
    return if refund_cents == 0
    logger.info("process_refund_or_chargeback_for_purchase_balance::flow_of_funds::#{flow_of_funds.inspect}")
    logger.info("process_refund_or_chargeback_for_purchase_balance::refund::#{refund.inspect}")
    logger.info("process_refund_or_chargeback_for_purchase_balance::dispute::#{dispute.inspect}")
    return unless charged_using_gumroad_merchant_account?

    canonical_issued_amount = presentment_canonical_refund_or_chargeback_issued_amount(refund:, dispute:)

    seller_issued_amount = BalanceTransaction::Amount.create_issued_amount_for_seller(
      flow_of_funds:,
      issued_net_cents: -1 * refund_cents,
      canonical_issued_amount:
    )

    seller_holding_amount = BalanceTransaction::Amount.create_holding_amount_for_seller(
      flow_of_funds:,
      issued_net_cents: -1 * refund_cents,
      canonical_issued_amount:,
      merchant_account:
    )

    seller_balance_transaction = BalanceTransaction.create!(
      user: seller,
      merchant_account:,
      refund:,
      dispute:,
      issued_amount: seller_issued_amount,
      holding_amount: seller_holding_amount,
      update_user_balance: charged_using_gumroad_merchant_account?
    )

    if refund
      self.purchase_refund_balance = seller_balance_transaction.balance
    elsif dispute
      self.purchase_chargeback_balance = seller_balance_transaction.balance
    end
    save!
  end

  def decrement_balance_for_refund_or_chargeback!(flow_of_funds, refund: nil, dispute: nil)
    return unless seller_balance_update_eligible?
    snapshot_presentment_dispute_debited_gross! if dispute.present?
    # Every amount compared below is denominated in US dollar cents, including on a
    # buyer-currency (presentment) purchase where the buyer was actually charged in their own
    # currency. That is safe, and it is safe for a reason worth stating: `refund.amount_cents`
    # is the amount Gumroad's books recorded, not the amount Stripe moved. The buyer-currency
    # figure lives separately on the refund's presentment fields, and `refund_purchase!`
    # converts the processor's number into the canonical one before ever building this row.
    # So this is a canonical-to-canonical comparison. Do not "fix" it to read a presentment
    # amount — that would compare a euro figure against a dollar one and silently misclassify
    # a full refund as partial.
    return decrement_balance_for_collab_and_direct_affiliate!(flow_of_funds, refund:, dispute:) if credits_direct_affiliate?

    if (dispute && !stripe_partially_refunded) || [price_cents, total_transaction_cents].include?(refund&.amount_cents)
      # Short circuit for full refund, or dispute
      seller_refund_cents = payment_cents - affiliate_credit_cents
      affiliate_refund_cents = affiliate_credit_cents
      affiliate_refund_fee_cents = affiliate_credit&.fee_cents || 0
    else
      # refund.amount_cents = all inclusive, seller, affiliate, fee_cent, etc. Separate them out
      if dispute
        decrement_amount_cents = amount_refundable_cents
        refunded_fee_cents = ((fee_cents.to_f / price_cents.to_f) * decrement_amount_cents).floor
      else
        decrement_amount_cents = refund.amount_cents
        refunded_fee_cents = refund.fee_cents
      end
      seller_refund_cents = decrement_amount_cents - refunded_fee_cents
      if affiliate_credit_cents == 0
        affiliate_refund_cents = 0
        affiliate_refund_fee_cents = 0
      else
        # We use decrement_amount_cents instead of seller_refund_cents here. This is because
        # determine_affiliate_balance_cents makes use of displayed_price_cents and not payment_cents
        affiliate_refund_cents, affiliate_refund_fee_cents = affiliate_reversal_amounts(affiliate_credit, decrement_amount_cents, refunded_fee_cents)
        seller_refund_cents = seller_refund_cents - affiliate_refund_cents - affiliate_refund_fee_cents
      end
    end

    process_refund_or_chargeback_for_affiliate_credit_balance(flow_of_funds, refund:, dispute:, refund_cents: affiliate_refund_cents, fee_cents: affiliate_refund_fee_cents)
    process_refund_or_chargeback_for_purchase_balance(flow_of_funds, refund:, dispute:, refund_cents: seller_refund_cents)
  end

  # Refund or chargeback of a collab purchase that also credits a direct affiliate: each credit is
  # reversed pro rata, and the seller is debited what is left of the refunded amount.
  def decrement_balance_for_collab_and_direct_affiliate!(flow_of_funds, refund: nil, dispute: nil)
    if (dispute && !stripe_partially_refunded) || [price_cents, total_transaction_cents].include?(refund&.amount_cents)
      seller_refund_cents = payment_cents - affiliate_credit_cents
      reversals = all_affiliate_credits.map { |credit| [credit, credit.amount_cents.to_i, credit.fee_cents.to_i] }
    else
      if dispute
        decrement_amount_cents = amount_refundable_cents
        refunded_fee_cents = ((fee_cents.to_f / price_cents.to_f) * decrement_amount_cents).floor
      else
        decrement_amount_cents = refund.amount_cents
        refunded_fee_cents = refund.fee_cents
      end
      seller_refund_cents, reversals = partial_affiliate_reversals(decrement_amount_cents, refunded_fee_cents)
    end

    reversals.each do |credit, amount_cents, credit_fee_cents|
      process_refund_or_chargeback_for_affiliate_credit_balance(flow_of_funds, refund:, dispute:, refund_cents: amount_cents, fee_cents: credit_fee_cents, credit:)
    end
    process_refund_or_chargeback_for_purchase_balance(flow_of_funds, refund:, dispute:, refund_cents: seller_refund_cents)
  end

  # Splits a partial reversal of `decrement_amount_cents` (of which `refunded_fee_cents` is Gumroad's
  # fee) across the credits of this purchase. Each credit is reversed with the same formula a lone
  # credit gets (see affiliate_reversal_amounts), never a second one for this case.
  # Returns [seller_cents, [[credit, amount_cents, fee_cents], ...]].
  def partial_affiliate_reversals(decrement_amount_cents, refunded_fee_cents)
    seller_cents = decrement_amount_cents - refunded_fee_cents
    reversals = all_affiliate_credits.map do |credit|
      amount_cents, fee_cents = affiliate_reversal_amounts(credit, decrement_amount_cents, refunded_fee_cents)
      seller_cents -= amount_cents + fee_cents
      [credit, amount_cents, fee_cents]
    end
    [seller_cents, reversals]
  end

  # What one affiliate credit gives back on a partial refund: its share of `decrement_amount_cents`,
  # rounded up, minus its share of the Gumroad fee that came back. Every caller uses these, so a
  # purchase with a lone affiliate and one with a collaborator plus a direct affiliate are reversed
  # by the same formula, applied once per credit.
  def affiliate_reversal_amounts(credit, decrement_amount_cents, refunded_fee_cents)
    fee_cents = affiliate_reversal_fee_cents(credit, refunded_fee_cents)
    [(affiliate_reversal_share(credit) * decrement_amount_cents).ceil - fee_cents, fee_cents]
  end

  # The fraction of the price a credit was paid on. The direct affiliate's cut comes off the top, so
  # the collaborator credited beside it was paid on their own rate times what is left; every other
  # credit is paid on its own rate.
  def affiliate_reversal_share(credit)
    share = credit.basis_points / 10_000.0
    return share unless credits_direct_affiliate? && !credit.is_direct_affiliate_credit?

    share * (1 - direct_affiliate_price_share)
  end

  # New purchases retain the rate even without a credit row. Older purchases use the existing fallback.
  def direct_affiliate_price_share
    basis_points = direct_affiliate_basis_points || direct_affiliate_credit&.basis_points || direct_affiliate&.basis_points(product_id: link_id)
    basis_points.to_i / 10_000.0
  end

  # The part of `refunded_fee_cents` that a credit gives back: its share of the fee it paid at
  # checkout.
  def affiliate_reversal_fee_cents(credit, refunded_fee_cents)
    return 0 if credit.fee_cents.to_i.zero?
    return (credit.fee_cents * refunded_fee_cents / fee_cents).floor if credits_direct_affiliate? && fee_cents.to_i > 0

    (affiliate_reversal_share(credit) * refunded_fee_cents).floor
  end

  def variant_extra_cost
    return 0 if variant_attributes.empty?

    if link.is_tiered_membership
      variant_attributes.map do |variant|
        # look for variant price with given subscription_duration
        price = variant.prices.alive.is_buy.find_by(recurrence: subscription_duration)
        if !price.present? && original_price.present? && original_price.recurrence == subscription_duration
          # if purchase's original price has been deleted, still allow the user to use that deleted price
          price = variant.prices.is_buy.find_by(recurrence: subscription_duration)
        end
        price && price.price_cents ? price.price_cents : 0
      end.sum
    else
      variant_attributes.map(&:price_difference_cents).compact.sum
    end
  end

  # Public: Returns the sku for this purchase if one exists.
  #
  # Note that purchases of sku-enabled products have one SKU only.
  def sku
    variant_attributes.first.is_a?(Sku) ? variant_attributes.first : nil
  end

  # Public: Returns the custom sku (if present) or external id for this purchase if the product is sku-enabled; otherwise a special product id is returned.
  #
  # If the product has no skus (i.e. the product is not sku-enabled or it is but has no variants), then the
  # sku id of the purchase will be "pid_#{external_product_id}".
  def sku_custom_name_or_external_id
    if sku.present?
      sku.custom_name_or_external_id
    elsif link.is_physical && variant_attributes.first.present?
      variant_attributes.first.external_id
    else
      "#{SKU_ID_PREFIX_FOR_PRODUCT_WITH_NO_SKUS}#{link.external_id}"
    end
  end

  def variant_names_hash
    return nil if variant_attributes.blank?

    if sku.present?
      sku_category_name = sku.sku_category_name
      { sku_category_name.to_s => sku.name }
    else
      variant_attributes.each_with_object({}) do |variant, result|
        result[variant.variant_category.title] = variant.name
        result
      end
    end
  end

  def variant_details_hash
    return {} if variant_attributes.blank?


    if sku.present?
      variant_attributes.each_with_object({}) do |sku, result|
        result[sku.sku_category_name.to_s] = {
          is_sku: true,
          title: sku.sku_category_name,
          selected_variant: {
            id: sku.external_id,
            name: sku.name
          }
        }
      end
    else
      variant_attributes.each_with_object({}) do |variant, result|
        result[variant.variant_category.external_id] = {
          title: variant.variant_category.title,
          selected_variant: {
            id: variant.external_id,
            name: variant.name
          }
        }
      end
    end
  end

  def variant_names
    return nil if variant_attributes.not_is_default_sku.blank?

    variant_attributes.where.not(name: "Untitled").map(&:name)
  end

  def variants_list
    variants_for_display = if variant_attributes.loaded?
      variant_attributes.reject(&:is_default_sku?)
    else
      variant_attributes.not_is_default_sku
    end
    variants_displayable(variants_for_display)
  end

  def variants_and_quantity
    variants = if variant_attributes.loaded?
      variant_attributes.reject(&:is_default_sku?)
    else
      variant_attributes.not_is_default_sku
    end
    variants_and_quantity_displayable(variants, quantity)
  end

  def is_recurring_subscription_charge
    subscription.present? && !is_original_subscription_purchase && !is_gift_receiver_purchase
  end

  def touch_variants_if_limited_quantity
    variant_attributes.each do |variant|
      variant.touch if variant.max_purchase_count.present? || link.max_purchase_count.present?
    end
  end

  def has_active_subscription?
    access_subscription.alive?(include_pending_cancellation: false)
  end

  # A bundle's included products have no subscription of their own: they follow the bundle's.
  def access_subscription
    is_bundle_product_purchase? ? bundle_purchase&.subscription : subscription
  end

  def subscription_grants_access?
    return true if access_subscription.nil? || access_subscription.grant_access_to_product?

    # Deleting the bundle cancels a plan that is paid in full but not ended yet.
    is_bundle_product_purchase? && access_subscription.charges_completed?
  end

  def has_downloadable_pdf?
    url_redirect.present? && link.has_filetype?("pdf")
  end

  def has_downloadable_mobi?
    url_redirect.present? && link.has_filetype?("mobi")
  end

  def gift
    if is_gift_sender_purchase
      gift_given
    elsif is_gift_receiver_purchase
      gift_received
    end
  end

  def gifter_email
    gift&.gifter_email
  end

  def gifter_hidden_from_recipient?
    gift&.is_gifter_hidden? || false
  end

  def giftee_email
    gift&.giftee_email
  end

  def giftee_name_or_email
    if gift&.is_recipient_hidden?
      is_gift_receiver_purchase ? purchaser.name_or_username : gift.giftee_purchase.purchaser.name_or_username
    else
      giftee_email
    end
  end

  def gift_note
    gift&.gift_note
  end

  def gifter_full_name
    # With shipping info, `full_name` is the giftee's name, and checkout does not ask for the gifter's.
    full_name.present? && !require_shipping? ? full_name : nil
  end

  def paid?
    self.price_cents > 0
  end

  def does_not_count_towards_max_purchases
    is_recurring_subscription_charge || is_additional_contribution || is_preorder_charge? || is_gift_receiver_purchase || is_updated_original_subscription_purchase || is_commission_completion_purchase || (is_installment_payment && !is_original_subscription_purchase)
  end

  # Public: Determine if this purchase is a test purchase by the links owner.
  def is_test_purchase?
    link.user == purchaser
  end

  # Moving a customer's purchase into the seller's account turns it into a test purchase,
  # which only the seller can open, so the customer loses their links and library entry.
  # An unclaimed checkout under the seller's own email is theirs to claim.
  def claim_by_seller?(user)
    return false unless user.present? && link.user == user && !is_test_purchase?

    purchaser_id.present? || !email.to_s.casecmp?(user.email.to_s)
  end

  # The previous owner of a transferred purchase still knows its ID and typed the new owner's email. The pages that
  # accept those two as proof of ownership (claim, receipt, invoice) have to ask for the new owner's session instead.
  # Without a purchaser the email decides again, so support can move the purchase on to someone without an account.
  def transferred_to_another_user?(user)
    library_transferred_at.present? && purchaser_id.present? && purchaser_id != user&.id
  end

  # Public: Return json information about this purchase for the mobile api.
  def json_data_for_mobile(options = {})
    # `product_updates_data` is the list of creator posts this buyer is entitled to
    # see for the product. Working out that entitlement is the most expensive thing
    # the mobile library endpoints do, so the list and search endpoints opt out of it
    # (no mobile client reads the field from a list response — see
    # Api::Mobile::PurchasesController#purchases_to_json for the full reasoning).
    include_product_updates = options.fetch(:include_product_updates, true)

    if url_redirect.present?
      json_data = url_redirect.product_json_data(include_product_updates:)
    elsif preorder.present?
      json_data = preorder.mobile_json_data(include_product_updates:)
    else
      json_data = link.as_json(mobile: true)
      json_data[:purchase_id] = external_id
      json_data[:purchased_at] = created_at
      json_data[:product_updates_data] = update_json_data_for_mobile if include_product_updates
      json_data[:user_id] = purchaser.external_id if purchaser
      json_data[:is_archived] = is_archived
      json_data[:custom_delivery_url] = nil # Deprecated
    end

    if subscription.present?
      json_data[:subscription_data] = {
        id: subscription.external_id,
        subscribed_at: subscription.created_at.as_json,
        ended_at: subscription.deactivated_at.as_json,
        ended_reason: subscription.termination_reason,
      }
    end

    json_data[:purchase_email] = email.presence || purchaser&.email.presence
    json_data[:quantity] = quantity
    json_data[:order_id] = external_id_numeric
    json_data[:full_name] = full_name.try(:strip).presence || purchaser&.name

    json_data[:currency_symbol] = symbol_for(displayed_price_currency_type)
    json_data[:amount_refundable_in_currency] = amount_refundable_in_currency
    json_data[:refund_fee_notice_shown] = seller&.refund_fee_notice_shown? || false
    json_data[:product_rating] = alive_original_product_review.try(:rating)

    json_data[:refunded] = stripe_refunded?
    json_data[:partially_refunded] = stripe_partially_refunded
    json_data[:chargedback] = chargedback_not_reversed?

    if options[:include_sale_details]
      json_data[:variants] = variant_details_hash if variant_details_hash.present?
      json_data[:upsell] = seller_upsell_purchase.as_json if seller_upsell_purchase.present?

      if sku.present?
        json_data[:sku_id] = sku.custom_name_or_external_id
        json_data[:sku_external_id] = sku.external_id
      end

      if shipment.present?
        json_data[:shipped] = shipment.shipped?
        json_data[:tracking_url] = shipment.calculated_tracking_url
        json_data[:shipping_address] = { full_name:, street_address:, city:, state:, zip_code:, country: }
      end

      if offer_code.present?
        offer_code_for_display = original_offer_code(include_deleted: true)
        json_data[:offer_code] = {
          code: offer_code.code,
          displayed_amount_off: offer_code_for_display&.displayed_amount_off(link.price_currency_type, with_symbol: true)
        }
      end

      if affiliate.present?
        json_data[:affiliate] = {
          email: affiliate.affiliate_user.form_email,
          amount: Money.new(own_affiliate_credit_cents).format(no_cents_if_whole: true, symbol: true)
        }
      end

      json_data[:ppp] = ppp_info if ppp_info.present?

      json_data[:formatted_total_price] = formatted_total_price
      json_data[:purchase_daystamp] = created_at.in_time_zone(seller&.timezone).to_fs(:long_formatted_datetime)
    end

    json_data
  end

  # The library keeps the signup after a refund. A transfer can leave the renewal with the previous owner.
  def paid_renewals_for_mobile_posts
    return Purchase.none unless subscription_id && (purchaser_id || email.present?)

    renewals = Purchase.where(subscription_id:, link_id:).paid.not_is_upgrade_purchase.not_chargedback_or_chargedback_reversed
                       .not_is_access_revoked.not_is_original_subscription_purchase.not_is_gift_receiver_purchase
                       .not_is_archived_original_subscription_purchase.not_is_gift_sender_purchase.not_additional_contribution
    purchaser_id ? renewals.where(purchaser_id:) : renewals.where(email:)
  end

  def mobile_post_recipient
    is_gift_receiver_purchase? ? self : original_purchase
  end

  def update_json_data_for_mobile
    return @cached_product_updates_data if defined?(@cached_product_updates_data)

    # Delegate to the batched preloader even for a single purchase. The old inline
    # implementation serialized each post with per-post queries (url_redirects,
    # product_files, email_infos — one SELECT per installment), which surfaced as an
    # N+1 on the mobile url_redirect_attributes endpoint. The preloader produces
    # byte-identical output (covered by specs in purchase_installments_spec.rb) while
    # batching those lookups into a bounded number of IN queries.
    self.class.preload_product_updates_data!([self])
    @cached_product_updates_data
  end

  def self.preload_product_updates_data!(purchases)
    purchases_array = purchases.to_a
    return if purchases_array.empty?

    # The signup and its renewals share a library entry. Gift recipients have their own purchase.
    ActiveRecord::Associations::Preloader.new(
      records: purchases_array,
      associations: { subscription: :original_purchase }
    ).call

    grouped = purchases_array.group_by { |p| [p.link_id, p.email] }

    all_installments = []
    purchase_to_posts = {}

    grouped.each do |(link_id, email), group|
      blocked = group.all? { |p| p.subscription.present? && !p.subscription.alive? && p.link.block_access_after_membership_cancellation? }
      if blocked
        group.each { |p| purchase_to_posts[p.id] = [] }
        next
      end

      qualifying_ids = Purchase.where(link_id: link_id)
                               .all_success_states_including_test
                               .can_access_content
                               .not_fully_refunded
                               .not_chargedback_or_chargedback_reversed
                               .not_is_gift_sender_purchase
                               .where(email: email)
                               .pluck(:id)

      posts = product_installments(purchase_ids: qualifying_ids)
      all_installments.concat(posts)

      group.each { |p| purchase_to_posts[p.id] = posts }
    end

    uniq_installments = all_installments.uniq(&:id)
    if uniq_installments.any?
      # Preload `ordered_alive_product_files` (scoped `alive.in_order`) so we can
      # set it as `cached_alive_product_files` on each post — that way the call to
      # `alive_product_files` inside `installment_mobile_json_data` hits the cache
      # instead of re-querying, and any downstream caller of `alive_product_files`
      # on the same post in this request also benefits.
      ActiveRecord::Associations::Preloader.new(
        records: uniq_installments,
        associations: [:seller, :link, :ordered_alive_product_files]
      ).call

      uniq_installments.each do |post|
        post.cached_alive_product_files = post.ordered_alive_product_files.to_a
      end
    end

    purchase_ids = purchases_array.map(&:id)
    recipients = purchases_array.filter_map(&:mobile_post_recipient).uniq
    installment_ids = uniq_installments.map(&:id)
    if installment_ids.any?
      # `.order(:id)` + reverse_each + assignment keeps the lowest-id record per
      # [purchase_id, installment_id]. Matches the single-purchase path's
      # `purchase_url_redirect(...).first` (ORDER BY id ASC LIMIT 1) semantics:
      # when duplicate UrlRedirect rows exist for the same (purchase, installment),
      # the lowest id wins.
      existing_redirects = UrlRedirect.where(purchase_id: purchase_ids, installment_id: installment_ids)
                                      .order(:id)
                                      .reverse_each
                                      .index_by { |ur| [ur.purchase_id, ur.installment_id] }

      email_infos = mobile_post_email_infos(recipients, installment_ids)
    else
      existing_redirects = {}
      email_infos = {}
    end

    purchases_array.each do |purchase|
      if purchase.subscription.present? && !purchase.subscription.alive? && purchase.link.block_access_after_membership_cancellation?
        purchase.instance_variable_set(:@cached_product_updates_data, [])
        next
      end

      recipient_id = purchase.mobile_post_recipient&.id
      posts = purchase_to_posts[purchase.id] || []

      updates_data = posts.map do |post|
        # Pre-create the UrlRedirect when missing so the side effect happens in the
        # preload pass (a dedicated step), not inside installment_mobile_json_data's
        # serialization. This keeps the create-if-missing semantics from
        # purchase_url_redirect while isolating the DB write.
        url_redirect = existing_redirects[[purchase.id, post.id]]
        url_redirect ||= begin
          created = UrlRedirect.create!(installment: post, purchase: purchase)
          existing_redirects[[purchase.id, post.id]] = created
          created
        end

        post.installment_mobile_json_data(
          purchase: purchase,
          preloaded_purchase_url_redirect: url_redirect,
          preloaded_purchase_email_info: email_infos[[post.id, recipient_id]]
        )
      end.compact

      purchase.instance_variable_set(:@cached_product_updates_data, updates_data)
    end
  end

  def self.mobile_post_email_infos(recipients, installment_ids)
    emails = CreatorContactingCustomersEmailInfo.with_delivery_time.where(installment_id: installment_ids)
    by_recipient = emails.where(purchase_id: recipients.map(&:id)).order(:id).index_by { |email| [email.installment_id, email.purchase_id] }
    members = recipients.select(&:subscription_id)
    return by_recipient if members.empty?

    # A converted gift can leave two library entries for one membership. Match each owner separately.
    by_membership = members.group_by { |member| [member.subscription_id, member.link_id] }
    renewals = members.map(&:paid_renewals_for_mobile_posts).reduce(:or)
    deliveries = emails.sent_to_customer.joins(:purchase).merge(renewals)
                       .select("email_infos.*, purchases.subscription_id AS renewal_subscription_id, purchases.link_id AS renewal_link_id, " \
                               "purchases.purchaser_id AS renewal_buyer_id, purchases.email AS renewal_email")
    deliveries.each do |email|
      by_membership.fetch([email.renewal_subscription_id, email.renewal_link_id]).each do |member|
        next unless member.purchaser_id ? member.purchaser_id == email.renewal_buyer_id : member.email.present? && member.email.casecmp?(email.renewal_email)

        key = [email.installment_id, member.id]
        by_recipient[key] = email if !by_recipient.key?(key) || email.id > by_recipient[key].id
      end
    end
    by_recipient
  end

  # Public: Return all installments the customer should see on the content page for a given purchase.
  def product_installments
    self.class.product_installments(purchase_ids: [id])
  end

  def self.product_installments(purchase_ids:)
    return [] if purchase_ids.blank?

    purchases = Purchase.includes(:link).where(id: purchase_ids)

    # The buyer filter (WithFiltering#purchase_passes_filters) reads each purchase's
    # `variant_attributes` and license chain, and neither is shared between a batch's
    # rows — preload them for the batch instead of per purchase.
    ActiveRecord::Associations::Preloader.new(
      records: purchases.to_a,
      associations: [:variant_attributes, :license, { subscription: { original_purchase: :license } }]
    ).call

    product_ids = purchases.pluck(:link_id).uniq
    variant_ids = BaseVariant.joins(:purchases).where("purchases.id IN (?)", purchase_ids).select("base_variants.id")
    seller_ids = purchases.map(&:seller_id)

    # Posts with "hasn't bought X" targeting run an existence probe against the
    # seller's purchase history (see WithFiltering#seller_post_passes_filters).
    # Many posts share the same exclusion criteria, and the mobile library
    # endpoints call this method for a page of purchases at a time — without a
    # shared cache the same probe re-runs once per (post, purchase) pair. For
    # mega-sellers each probe can take seconds (antiwork/gumroad#6009: two
    # identical probes accounted for 19.9s of a 22s request), so memoize per
    # unique (seller, targeting criteria, buyer email) signature across the
    # whole batch. The cache key carries the post's seller id (see
    # WithFiltering#seller_post_passes_filters), so entries from different
    # sellers in the same batch can't collide.
    seller_post_filter_cache = {}

    # A buyer whose library spans many sellers still pays one probe per
    # distinct seller even with the cache above (the cache key includes the
    # seller id, so it can't dedupe across sellers — antiwork/gumroad#6185:
    # 24 sellers x ~115ms of probes in one mobile library search request).
    # The batch prefetches the buyer's purchase rows across ALL of the
    # batch's sellers in two queries and answers each probe in Ruby.
    seller_post_probe_batch = Purchase::SellerPostProbeBatch.new(purchases)

    # A seller post with "hasn't bought X" targeting needs those permalinks
    # resolved to link ids before its exclusion probe can run. With no map,
    # WithFiltering#seller_post_passes_filters resolves them itself with a
    # single-permalink `Link.where(unique_permalink: ...).pluck(:id)` on every
    # evaluation, so a mobile library page (one buyer's purchases evaluated
    # against every post of theirs the seller has) repeats the same lookups
    # once per (post, purchase) pair and the read spends its time there.
    # Resolve the batch's permalinks once and hand the same map to every filter
    # pass. A permalink that resolves to no link is stored as nil, which is what
    # the per-post query returned too, and `filter_map` drops it.
    permalink_to_link_id = {}
    resolve_permalink_to_link_id = lambda do |posts|
      missing = posts.flat_map { |post| Array.wrap(post.not_bought_products) }.uniq - permalink_to_link_id.keys
      next if missing.empty?

      missing.each { |permalink| permalink_to_link_id[permalink] = nil }
      Link.where(unique_permalink: missing).pluck(:unique_permalink, :id).each do |permalink, id|
        permalink_to_link_id[permalink] = id
      end
    end

    check_filters = lambda do |posts|
      resolve_permalink_to_link_id.call(posts)
      posts.select do |post|
        purchases.reduce(false) do |select_post, purchase|
          select_post || post.purchase_passes_filters(purchase, permalink_to_link_id:, seller_post_filter_cache:, seller_post_probe_batch:)
        end
      end
    end

    check_filters_for_past_posts = lambda do |posts|
      resolve_permalink_to_link_id.call(posts)
      posts.select do |post|
        purchases.reduce(false) do |select_post, purchase|
          next true if select_post

          next false unless purchase.link.should_show_all_posts?
          next false unless post.purchase_passes_filters(purchase, permalink_to_link_id:, seller_post_filter_cache:, seller_post_probe_batch:)
          # A seller-wide post (no product/variant targeting) is not "targeted at
          # the purchased item", but a should_show_all_posts buyer (e.g. a member)
          # is entitled to the full post history regardless of individual email
          # delivery, so accept it here too. Without this, such posts only ever
          # surface via an email_info row, so partial delivery produced
          # per-subscriber visibility gaps (gumroad-private#749). The seller-wide
          # branch must re-assert the seller boundary (post.seller_id ==
          # purchase.seller_id): unlike targeted_at_purchased_item?, which is
          # implicitly seller-scoped via the product/variant match, neither
          # targeted_at_all_seller_customers? nor purchase_passes_filters checks
          # seller ownership, so a mixed-seller purchase batch could otherwise leak
          # one seller's post to another seller's buyer.
          next false unless post.targeted_at_purchased_item?(purchase) ||
                            (post.targeted_at_all_seller_customers? && post.seller_id == purchase.seller_id)
          next false unless post.passes_member_cancellation_checks?(purchase)

          post.delivery_due?(purchase)
        end
      end
    end

    installments_with_sent_emails = Installment.product_or_variant_with_sent_emails_for_purchases(purchase_ids)
    profile_only_product_posts = Installment.profile_only_for_products(product_ids)
    profile_only_variant_posts = Installment.profile_only_for_variants(variant_ids)
    purchase_ids_with_same_email = Purchase.where(email: purchases.pluck(:email), seller_id: purchases.pluck(:seller_id))
                                           .all_success_states
                                           .not_fully_refunded
                                           .not_chargedback_or_chargedback_reversed
                                           .pluck(:id)
    # Same slim-then-reload split as the profile-only seller posts below, for
    # the same reason. This scope joins `email_infos` (one row per email the
    # buyer was sent) and MySQL discards roughly 95% of what the join touches
    # afterwards, on the `installment_type` and flag predicates — so
    # `installments.*` drags each post's LONGTEXT `message` body through the
    # join just for the Ruby-side buyer filters to read `json_data`. On
    # production this shape was 27% of the time in the slowest mobile library
    # search requests (gumroad-private#1412). Run the filter pass on slim rows,
    # then reload full rows for the few posts the buyer can actually see.
    emailed_seller_posts_scope = Installment.seller_with_sent_emails_for_purchases(purchase_ids + purchase_ids_with_same_email)
    slim_emailed_seller_posts = emailed_seller_posts_scope
                                  .select(:id, :seller_id, :installment_type, :link_id, :base_variant_id, :flags, :published_at, :json_data)
    candidate_emailed_seller_post_ids = check_filters.call(slim_emailed_seller_posts).map(&:id).uniq
    # Reload the candidates with the `email_infos` timestamps the final sort
    # reads. Same rows and same `installments.*` payload as reloading through
    # `emailed_seller_posts_scope`, but driven from the buyer's own email_info
    # rows instead of from `installments`.
    #
    # Driving from `installments` is what makes this query the slowest one in a
    # mobile library read: `email_infos` holds one row per email sent, so a
    # popular seller post fans out to hundreds of thousands of rows, while the
    # optimizer estimates a small constant per post from the index. A range on
    # `installments.id` wins and the join then walks every recipient row of
    # every candidate post, which took over ten seconds for a batch of a few
    # hundred posts. The buyer's email_info rows are a few hundred, so
    # restricting those to the (purchase, installment) pairs first and joining
    # the posts onto them returns the same rows, with the same values, in
    # milliseconds. STRAIGHT_JOIN from `installments` does not help: it pins
    # the same fan-out as the driving table.
    #
    # The derived table has to stay unmerged: MySQL 8.4 has `derived_merge=on`
    # and merges the (purchase, installment) pair subquery back into the outer
    # query, which puts `installments` as the driving table again and walks
    # every recipient row of every candidate post. `NO_MERGE(email_infos)`
    # keeps the buyer's rows materialized as the small side, and the plan then
    # starts from them.
    # A post mutated between the two queries — unpublished, flipped to
    # profile-only, or deleted — drops out here (its `installments` join
    # matches nothing) rather than reaching the sort with a stale
    # published_at, matching the profile-only path's behavior.
    emailed_seller_posts = if candidate_emailed_seller_post_ids.any?
      emailed_email_info_pairs = EmailInfo
                                   .where(purchase_id: purchase_ids + purchase_ids_with_same_email,
                                          installment_id: candidate_emailed_seller_post_ids)
                                   .select(:installment_id, :purchase_id, :sent_at, :delivered_at, :opened_at)
      Installment.seller_posts_with_sent_emails
                 .where(installments: { id: candidate_emailed_seller_post_ids })
                 .from(emailed_email_info_pairs, :email_infos)
                 .optimizer_hints("NO_MERGE(email_infos)")
                 .joins("INNER JOIN installments ON installments.id = email_infos.installment_id")
                 .select("installments.*, email_infos.sent_at, email_infos.delivered_at, email_infos.opened_at")
                 .to_a
    else
      []
    end
    # `profile_only_for_sellers` matches every profile-only seller post the
    # seller has ever published — for prolific sellers that's thousands of
    # rows, and `installments.*` drags in each post's LONGTEXT `message` body
    # just so the Ruby-side buyer filters can look at `json_data`
    # (antiwork/gumroad#6009: this single fetch was 1.27s of a 2.06s mobile
    # library search request). Run the filter pass on slim rows carrying just
    # the columns the pass needs (`json_data` for the filter criteria,
    # `seller_id` for the "hasn't bought X" sales probe, plus the scope's own
    # type/flag/timestamp columns), then load
    # full rows for the few posts the buyer can actually see.
    slim_seller_profile_posts = Installment.profile_only_for_sellers(seller_ids)
                                           .select(:id, :seller_id, :installment_type, :link_id, :base_variant_id, :flags, :published_at, :json_data)
    candidate_seller_profile_post_ids = check_filters.call(slim_seller_profile_posts).map(&:id)
    # Reload through the same scope so a post mutated between the two queries
    # (unpublished, flipped to send_emails) is dropped rather than reaching the
    # sort below with a nil published_at. index_by + filter_map keeps the
    # scope's row order — the final sort_by is stable only relative to its
    # input order, so reordering here would change tie-breaking among posts
    # with equal timestamps.
    full_seller_profile_posts_by_id = candidate_seller_profile_post_ids.any? ? Installment.profile_only_for_sellers(seller_ids).where(id: candidate_seller_profile_post_ids).index_by(&:id) : {}
    reloaded_seller_profile_posts = candidate_seller_profile_post_ids.filter_map { |id| full_seller_profile_posts_by_id[id] }
    # Re-run the buyer-filter pass on the reloaded rows so the visibility
    # decision is made against the data we actually return. The slim pass
    # above is only a candidate pre-filter: if a seller edits a post's buyer
    # filters between the two queries, deciding from the slim snapshot could
    # hand a now-restricted post to a buyer who no longer passes its filters.
    # The reloaded set is small (only posts the buyer could see), so the
    # second pass is cheap.
    #
    # The reverse race — a post the slim pass rejected whose filters change
    # to allow the buyer before the reload — is deliberately left alone: the
    # post is merely omitted from this one response and shows up on the next
    # request. That matches the pre-optimization behavior (a single query
    # also worked from one point-in-time snapshot and couldn't see edits made
    # after it ran), and closing it would mean reloading full rows for every
    # rejected post, which is exactly the cost this split avoids.
    seller_profile_posts = check_filters.call(reloaded_seller_profile_posts)
    seller_posts = check_filters.call(emailed_seller_posts) + seller_profile_posts

    profile_seller_sent_email_posts = installments_with_sent_emails + profile_only_product_posts + profile_only_variant_posts + seller_posts
    should_show_all_posts = purchases.map(&:link).any? { |product| product.should_show_all_posts? }
    if should_show_all_posts
      already_fetched_post_ids = profile_seller_sent_email_posts.map(&:id)
      past_product_posts = Installment.past_posts_to_show_for_products(product_ids:, excluded_post_ids: already_fetched_post_ids)
      past_variant_posts = Installment.past_posts_to_show_for_variants(variant_ids:, excluded_post_ids: already_fetched_post_ids)
      all_past_seller_posts = Installment.seller_posts_for_sellers(seller_ids:, excluded_post_ids: already_fetched_post_ids)
      past_seller_posts = check_filters_for_past_posts.call(all_past_seller_posts)
      past_product_or_variant_posts = check_filters_for_past_posts.call(past_product_posts + past_variant_posts)
      past_posts_to_share = past_product_or_variant_posts + past_seller_posts

      past_posts_to_share.map { |p| p.send_emails = false } # hack to get around the `i.send_emails?` check below
    else
      past_posts_to_share = []
    end

    (profile_seller_sent_email_posts + past_posts_to_share).sort_by do |i|
      i.send_emails? ? i.sent_at || i.delivered_at || i.opened_at || Time.zone.parse("1970-01-01") : i.published_at
    end.reverse
  end

  def gumroad_responsible_for_tax?
    gumroad_tax_cents.present? && gumroad_tax_cents > 0
  end

  def seller_responsible_for_tax?
    !gumroad_responsible_for_tax? && tax_cents > 0
  end

  # Public: Returns the merchant account that should be used for Affiliate
  # balances for this Purchase. Affiliate funds are always held by Gumroad,
  # and so they are always the Gumroad merchant account for the same charge
  # processor of the creators merchant account.
  def affiliate_merchant_account
    MerchantAccount.gumroad(charge_processor_id)
  end

  def attach_to_user_and_card(user, chargeable, card_data_handling_mode)
    # A reassignment-locked purchase is frozen while its ownership is under
    # review, so refuse to move it into another account no matter which flow
    # (signup, claiming from a receipt, admin receipt resend) asked for the
    # attach. The lock has to be lifted before the purchase can move again.
    if is_reassignment_locked?
      logger.info("Attaching user to purchase #{id}: skipped because the purchase is reassignment-locked")
      return false
    end

    # Signup can pass the purchase id from the confirm page with no email check.
    # A seller's own purchase must stay with the seller, or the delivery guard stops applying.
    if is_test_purchase? || claim_by_seller?(user)
      logger.info("Attaching user to purchase #{id}: skipped because the purchase or the user is its seller")
      return false
    end

    self.purchaser = user

    if chargeable.present? && successful? && chargeable.fingerprint == stripe_fingerprint
      card = CreditCard.create(chargeable, card_data_handling_mode, user)
      if card.errors.empty?
        card.users << user
        self.credit_card = card
        self.session_id = nil
      end
    end

    if preorder.present?
      preorder.purchaser = user
      preorder.save!
    end

    if subscription.present? && !is_gift_sender_purchase
      subscription.user = user
      subscription.save!
    end

    # Same legacy charge-incomplete successful rows as change_purchaser: a plain
    # save! re-runs financial_transaction_validation and the attach no-ops. Skip
    # validators only; keep callbacks and updated_at.
    save!(validate: false)
  end

  # Only this bundle's unclaimed members whose email still matches. A different email is
  # a different buyer. An existing purchaser or a reassignment lock is not ours to move.
  # find_each's snapshot is not the check: lock and reload each member first, or a claim
  # that lands after the select is overwritten.
  def attach_unclaimed_bundle_product_purchases
    @attached_bundle_members = nil
    return unless is_bundle_purchase?
    return if purchaser_id.nil?

    product_purchases.all_success_states.where(purchaser_id: nil).find_each do |member|
      attached = member.with_lock do
        next if member.purchaser_id.present?
        next unless email.present? && member.email.to_s.casecmp?(email)
        next if member.is_reassignment_locked?

        member.purchaser = purchaser
        member.save!(validate: false)
      end
      (@attached_bundle_members ||= []) << member if attached
    rescue => e
      ErrorNotifier.notify(e, context: { purchase_id: member.id, bundle_purchase_id: id, user_id: purchaser_id })
      Rails.logger.error("Purchase#attach_unclaimed_bundle_product_purchases: member #{member.id} failed for bundle purchase #{id}: #{e.class}: #{e.message}")
    end
  end

  def seller_balance_update_eligible?
    (purchase_chargeback_balance.nil? || chargeback_reversed) && (purchase_refund_balance.nil? || stripe_partially_refunded || stripe_partially_refunded_was)
  end

  def upload_invoice_pdf(pdf)
    timestamp = Time.current.strftime("%F")
    key = "#{Rails.env}/#{timestamp}/invoices/purchases/#{external_id}-#{SecureRandom.hex}/invoice.pdf"

    s3_obj = Aws::S3::Resource.new.bucket(INVOICES_S3_BUCKET).object(key)
    s3_obj.put(body: pdf)
    s3_obj
  end

  # Unsubscribe the buyer of this purchase from all of the seller's emails
  def unsubscribe_buyer(reason: CAN_CONTACT_REASON_BUYER_UNSUBSCRIBE)
    Purchase.where(email:, seller_id:, can_contact: true).find_each do |purchase|
      purchase.can_contact_reason = reason
      purchase.update!(can_contact: false)
    rescue ActiveRecord::RecordInvalid
      Rails.logger.info "Could not update purchase (#{purchase.id}) with validations turned on. Unsubscribing the buyer without running validations."

      purchase.can_contact = false
      purchase.can_contact_reason = reason
      purchase.save(validate: false)
    end

    upgrade_reversible_reasons_in_cohort(reason)

    Follower.unsubscribe(seller_id, email)
  end

  def send_notification_webhook_from_ui
    # for gifts, only send a webhook for the giftee's purchase, not for the
    # gifter's purchase
    if is_gift_sender_purchase
      giftee_purchase = gift.giftee_purchase
      giftee_purchase.send_notification_webhook if giftee_purchase
    else
      send_notification_webhook
    end
  end

  def send_notification_webhook
    return if is_gift_sender_purchase

    after_commit do
      next if destroyed?
      PostToPingEndpointsWorker.perform_in(10.seconds, id, url_parameters)
    end
  end

  def revoke_access!
    update!(is_access_revoked: true)
    send_access_notification_webhook(ResourceSubscription::ACCESS_REVOKED_RESOURCE_NAME)
  end

  def restore_access!
    update!(is_access_revoked: false)
    send_access_notification_webhook(ResourceSubscription::ACCESS_RESTORED_RESOURCE_NAME)
  end

  def sync_status_with_charge_processor(mark_as_failed: false)
    Purchase::SyncStatusWithChargeProcessorService.new(self, mark_as_failed:).perform
  end

  # Shared by every sale of one checkout, for the seller's Ping and Sales API. Nil for sales that did
  # not come from a checkout, like membership renewals.
  def checkout_id_for_seller
    return unless Feature.active?(:sale_checkout_id, seller)

    checkout_order&.external_id
  end

  # Checkout links the order only to the purchase the buyer paid for. A giftee's purchase and the
  # products inside a bundle reach it through that purchase.
  def checkout_order
    if is_bundle_product_purchase?
      bundle_purchase&.checkout_order
    elsif is_gift_receiver_purchase?
      gift_received&.gifter_purchase&.order
    else
      order
    end
  end

  # Custom query params the buyer had on the product URL at checkout (e.g. ?discord_id=x),
  # minus reserved ones. Persisted in an associated record (not an attr_accessor) because
  # the "purchase successful" webhook can fire from a freshly loaded Purchase — PayPal
  # captures, webhook-driven status syncs — long after the checkout request that knew the
  # params has ended. Sellers rely on these reaching the sale ping as `url_params`.
  def url_parameters
    record = purchase_url_parameter
    return nil if record.nil? || record.marked_for_destruction?
    record.params
  end

  def url_parameters=(params)
    if params.blank?
      # Assigning blank clears any previously assigned value. A record that was
      # never saved can simply be dropped; a persisted one is marked so autosave
      # deletes it on the next save.
      if purchase_url_parameter&.new_record?
        self.purchase_url_parameter = nil
      else
        purchase_url_parameter&.mark_for_destruction
      end
    else
      record = purchase_url_parameter
      if record&.marked_for_destruction?
        # An earlier `url_parameters = nil` on this instance marked the persisted
        # record for deletion. Reload the association to get a fresh, unmarked
        # copy so autosave updates it with the new value instead of deleting it.
        record = reload_purchase_url_parameter
      end
      (record || build_purchase_url_parameter).params = params
    end
  end

  def formatted_error_code
    fallback_code = stripe_error_code || error_code
    formatted_error_message || fallback_code.to_s.tr("_", " ").titleize
  end

  def formatted_error_message
    if stripe_charge_processor?
      PurchaseErrorCode::STRIPE_ERROR_CODES.find { |err_code, _err_msg| stripe_error_code.to_s.include?(err_code) }&.last
    else
      PurchaseErrorCode::PAYPAL_ERROR_CODES[stripe_error_code.to_s]
    end
  end

  # schedule workflows for the purchase's variant(s), optionally excluding workflows
  # that would have been scheduled for the excluded variants. (Useful when updating
  # a subscription's tier in order to avoid re-scheduling workflows that should
  # already be scheduled before the tier change, for example.)
  def schedule_workflows_for_variants(excluded_variants: [])
    return if excluded_variants.sort == variant_attributes.sort

    excluded_workflows = excluded_variants.map do |variant|
      seller.workflows.filter { |workflow| workflow.targets_variant?(variant) }
    end.flatten

    to_schedule = variant_attributes.map do |variant|
      seller.workflows.alive.filter { |workflow| !excluded_workflows.include?(workflow) && workflow.targets_variant?(variant) }
    end.flatten

    schedule_workflows(to_schedule)
  end

  def schedule_workflows(workflows)
    workflows.each do |workflow|
      next if workflow.abandoned_cart_type?
      next unless workflow.new_customer_trigger?
      next unless workflow.applies_to_purchase?(self)

      workflow.installments.alive.published.each do |installment|
        installment_rule = installment.installment_rule
        next if installment_rule.nil?

        SendWorkflowInstallmentWorker.perform_at(created_at + installment_rule.delayed_delivery_time,
                                                 installment.id, installment_rule.version, id, nil, nil)
      end
    end
  end

  def reschedule_workflow_installments(send_delay: nil)
    return unless send_delay.present? && send_delay > 1.minute # ignore quick unsubscribes + resubscribes

    all_workflows.each do |workflow|
      next unless workflow.applies_to_purchase?(self)

      # Cancellation posts belong to the subscription — Subscription#schedule_member_cancellation_workflow_jobs
      # schedules them on the next cancellation. Enqueueing them here sends them down the
      # purchase path, which never rechecks whether the membership is still cancelled.
      # Opened-no-click posts run off the buyer's open of another email, not the purchase.
      next if workflow.member_cancellation_trigger? || workflow.opened_no_click_trigger?

      active_workflow_installments = workflow.installments.includes(:installment_rule).alive.published
      has_any_past_workflow_installments = active_workflow_installments.any? do |installment|
        installment.installment_rule.present? && (original_purchase.created_at + installment.installment_rule.delayed_delivery_time < Time.current)
      end

      next unless has_any_past_workflow_installments

      active_workflow_installments.each do |installment|
        installment_rule = installment.installment_rule
        next unless installment_rule.present?
        deliver_at = original_purchase.created_at + send_delay + installment_rule.delayed_delivery_time
        after_commit do
          next if destroyed?
          SendWorkflowInstallmentWorker.perform_at(deliver_at, installment.id, installment_rule.version, id, nil)
        end
      end
    end
  end

  def schedule_all_workflows
    schedule_workflows(all_workflows)
  end

  def customizable_price?
    (link.is_tiered_membership && tier.present? ? tier.customizable_price? : link.customizable_price?) || (seller.tipping_enabled? && tip.present?)
  end

  def has_payment_error?
    purchase_state == "failed" || stripe_error_code.present? || (error_code.present? && PurchaseErrorCode::PAYMENT_ERROR_CODES.include?(error_code))
  end

  def indian_card_mandate_error_status
    return unless india_card_mandate_reliability_enabled?
    return unless credit_card&.requires_mandate?

    code = [error_code, stripe_error_code].compact.find do |value|
      value.in?([
                  PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING,
                  PurchaseErrorCode::INDIA_CARD_MANDATE_INACTIVE,
                  PurchaseErrorCode::INDIA_CARD_MANDATE_PENDING,
                  "payment_intent_mandate_invalid",
                  "india_recurring_payment_mandate_canceled",
                ])
    end
    {
      PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING => "missing",
      PurchaseErrorCode::INDIA_CARD_MANDATE_INACTIVE => "inactive",
      PurchaseErrorCode::INDIA_CARD_MANDATE_PENDING => "pending",
      "payment_intent_mandate_invalid" => "inactive",
      "india_recurring_payment_mandate_canceled" => "inactive",
    }[code]
  end

  def has_retryable_payment_error?
    PurchaseErrorCode.is_error_retryable?(error_code) ||
      PurchaseErrorCode.is_error_retryable?(stripe_error_code)
  end

  def has_payment_network_error?
    PurchaseErrorCode.is_temporary_network_error?(error_code) ||
      PurchaseErrorCode.is_temporary_network_error?(stripe_error_code)
  end

  def statement_description
    link.user.name_or_username || "Gumroad"
  end

  def tiers
    return [] unless link.is_tiered_membership?
    variant_attributes.present? ? variant_attributes : [link.default_tier]
  end

  def tier
    variant_attributes.first if link.is_tiered_membership?
  end

  def purchaser_card_supported?
    purchaser.present? && purchaser.credit_card.present? &&
        (purchaser.credit_card.charge_processor_id != PaypalChargeProcessor.charge_processor_id ||
            seller.native_paypal_payment_enabled?)
  end

  def original_purchase
    subscription_id.present? ? subscription.original_purchase : self
  end

  def true_original_purchase
    subscription_id.present? ? subscription.true_original_purchase : self
  end

  def total_fee_cents
    fee_cents + paypal_fee_usd_cents
  end

  # The slice of fee_cents that is Gumroad's own percentage revenue on this sale.
  #
  # fee_cents is a bundle: Gumroad's percentage fee, Gumroad's fixed fee, what Lulu charges
  # for a copy that it prints, and — on sales charged through a Gumroad-owned Stripe account —
  # the processor's percentage and fixed costs. Gumroad only collects the last two in order to
  # hand them on. Anything that will be paid out to somebody else is not Gumroad's to give
  # away, so a caller that needs to know how much of a charge Gumroad could absorb has to ask
  # for this rather than reading fee_cents. Used by the buyer-currency charge path, where a
  # displayed price rounded down from the exact conversion is taken out of Gumroad's share of
  # the payment and must never reach the seller's proceeds or Stripe's costs
  # (Charge::PresentmentOrchestrator).
  #
  # Returns 0 exactly where Gumroad's percentage fee is zero: a fee-waived sale (Gumroad
  # Day or the per-seller waiver), a free purchase, and Brazilian Stripe Connect sellers,
  # for whom calculate_fees zeroes the fee outright. The discover fee and the fixed Gumroad
  # fee are deliberately left out even though they are Gumroad revenue — this is meant to
  # be a floor on what is safely disposable, not an accurate total.
  def gumroad_percentage_fee_cents
    return 0 if price_cents.to_i.zero?
    return 0 if merchant_account&.is_a_brazilian_stripe_connect_account?

    fee_per_thousand = (custom_fee_per_thousand.presence || gumroad_flat_fee_per_thousand).to_i
    return 0 unless fee_per_thousand.positive?

    [price_cents.to_i * fee_per_thousand / 1000, fee_cents.to_i].min
  end

  # "not_charged" purchases that are free trial purchases should be treated as
  # successful purchases for the purposes of some tasks such as scheduling workflows,
  # while other "not_charged" purchases should not be. This method identifies
  # "not_charged" purchases that should be excluded in these cases (e.g. updated
  # subscription purchases).
  def not_charged_and_not_free_trial?
    not_charged? && !is_free_trial_purchase?
  end

  # A canceled change still needs a successful charge for the refund, but must never deliver the new tier.
  def skip_fulfillment?
    not_charged_and_not_free_trial? || membership_change_canceled_before_approval
  end

  def country_or_from_ip_address
    country.nil? ? geo_info.try(:country_name) : country
  end

  def state_or_from_ip_address
    state.nil? ? geo_info.try(:region_name) : state
  end

  def country_or_ip_country
    country.presence || ip_country
  end

  def displayed_price_cents_before_offer_code(include_deleted: false)
    offer_code_to_use = original_offer_code(include_deleted:)
    return displayed_price_cents unless offer_code_to_use.present?

    if has_cached_offer_code?
      discount = purchase_offer_code_discount
      if discount.once_per_cart? && !discount.offer_code_is_percent
        return discount.pre_discount_displayed_price_cents if discount.pre_discount_displayed_price_cents.present?

        discounted_product_price = displayed_price_cents - tip&.value_cents.to_i
        return discount.pre_discount_minimum_price_cents * quantity if discounted_product_price.zero?
        return discounted_product_price + discount.offer_code_amount
      end

      return discount.pre_discount_displayed_price_cents || discount.pre_discount_minimum_price_cents * quantity
    end

    price = offer_code_to_use.original_price(displayed_price_cents)
    price * quantity if price.present?
  end

  def verified_pre_discount_displayed_price_cents
    return verified_limited_discount_picked_price_cents unless once_per_cart_fixed_offer_code?
    return if submitted_pre_discount_price_cents.blank?

    minimum_total = minimum_paid_price_cents_per_unit_before_discount * quantity
    return if submitted_pre_discount_price_cents < minimum_total

    perceived_product_price = perceived_price_cents.to_i - tip&.value_cents.to_i
    return if perceived_product_price.negative?
    transformed_price = transformed_once_per_cart_price_cents(submitted_pre_discount_price_cents)
    return unless [transformed_price, transformed_price - 1].include?(perceived_product_price)

    submitted_pre_discount_price_cents
  end

  def displayed_price_per_unit_cents
    displayed_price_cents / quantity
  end

  # The upsell that sold this product, when it is the product owner's own. An affiliate can sell the
  # product through theirs, and its name and trigger are not the owner's to see.
  def seller_upsell_purchase
    upsell_purchase if upsell_purchase&.upsell&.seller_id == seller_id
  end

  def original_offer_code(include_deleted: false)
    return nil if offer_code&.deleted? && !include_deleted && !purchase_offer_code_discount&.offer_code&.tiered?

    if has_cached_offer_code?
      original_offer_code = purchase_offer_code_discount.offer_code
      flags = original_offer_code.flags
      once_per_cart_flag = OfferCode.flag_mapping["flags"][:once_per_cart]
      flags = purchase_offer_code_discount.once_per_cart? ? flags | once_per_cart_flag : flags & ~once_per_cart_flag
      purchase_offer_code_discount.offer_code_is_percent ?
        OfferCode.new(amount_percentage: purchase_offer_code_discount.offer_code_amount, code: original_offer_code.code, name: original_offer_code.name, flags:) :
        OfferCode.new(amount_cents: purchase_offer_code_discount.offer_code_amount, code: original_offer_code.code, name: original_offer_code.name, flags:)
    else
      offer_code
    end
  end

  def discover_fee_per_thousand
    recommended_purchase_info&.discover_fee_per_thousand || GUMROAD_DISCOVER_EXTRA_FEE_PER_THOUSAND
  end

  def is_direct_to_australian_customer?
    ships_physical_good? && country == Compliance::Countries::AUS.common_name
  end

  def submit_products_after_first_sale
    SubmitSellerToIndexnowJob.perform_async(seller_id, id) if seller_id
  rescue => e
    SubmitSellerToIndexnowJob.report_enqueue_failure(e, seller_id:)
  end

  def enqueue_update_sales_related_products_infos_job(increment = true)
    UpdateSalesRelatedProductsInfosJob.perform_async(id, increment)
  end

  def enqueue_high_volume_fee_eligibility_refresh
    return if seller_id.blank?
    # Flag-off sellers skip the per-sale refresh: it locks the seller's users row and sums
    # the month's sales, one job per sale. The nightly job still pre-warms them; when ramping,
    # run RefreshHighVolumeSellerFeeEligibilityJob for the ramped sellers to cover same-day crossers.
    return unless seller && Feature.active?(:high_volume_seller_fee, seller)
    # The rate is on for every seller, so this runs on every sale. A free sale adds nothing to the
    # month's paid total, so it can never be the sale that crosses $20,000: skip the lock and the sum.
    return if price_cents.to_i <= 0

    # A sale that crosses $20k must lower the very next sale's fee, so refresh
    # synchronously while the seller is below the cached threshold. Already-eligible
    # sellers can't lose eligibility on a sale, so they take the cheaper async path.
    # Reload before branching: a concurrent refund can clear the cached eligibility
    # this in-memory seller still shows, which would wrongly skip the sync refresh.
    if !seller.reload.high_volume_fee_eligible?
      refresh_high_volume_fee_eligibility
    else
      RefreshHighVolumeSellerFeeEligibilityJob.perform_async(seller_id)
    end
  end

  # Always in the background: this sums a year of the seller's sales. A sale that lands before the
  # job runs keeps the rate the seller already had.
  def enqueue_annual_high_volume_fee_eligibility_refresh
    return if seller.nil? || price_cents.to_i <= 0
    return unless Feature.active?(:annual_high_volume_seller_fee, seller)
    # A sale cannot take the annual rate away, only a refund can.
    return if seller.annual_high_volume_fee_eligible? && !stripe_refunded_previously_changed?

    RefreshAnnualHighVolumeSellerFeeEligibilityJob.perform_async(seller_id)
  end

  def refresh_high_volume_fee_eligibility
    return if seller.nil?

    seller.refresh_high_volume_fee_eligibility!
  rescue => e
    # Never fail the refund or the sale over the fee cache; fall back to the async repair.
    # Do not enqueue a blank seller_id — that is the job's nightly full-fleet sentinel.
    Rails.logger.error("high_volume_fee sync refresh failed for seller #{seller_id}: #{e.message}")
    RefreshHighVolumeSellerFeeEligibilityJob.perform_async(seller_id) if seller_id.present?
  end

  def free_purchase?
    price_cents == 0 && shipping_cents == 0
  end

  def display_referrer
    if recommended_by == RecommendationType::GUMROAD_LIBRARY_RECOMMENDATION
      "Gumroad Library"
    elsif was_product_recommended || was_discover_fee_charged
      case recommended_by
      when RecommendationType::GUMROAD_RECEIPT_RECOMMENDATION
        "Gumroad Receipt"
      when RecommendationType::GUMROAD_LIBRARY_RECOMMENDATION
        "Gumroad Library"
      when RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION
        "Gumroad Product Recommendations"
      when RecommendationType::PRODUCT_RECOMMENDATION
        "Gumroad Product Page"
      when RecommendationType::WISHLIST_RECOMMENDATION
        "Gumroad Wishlist"
      else
        "Gumroad Discover"
      end
    elsif referrer == "direct"
      "Direct"
    elsif referrer.present?
      referrer_domain = Referrer.extract_domain(referrer)
      if referrer_domain.start_with?("#{seller.username}.gumroad.")
        "Profile"
      else
        COMMON_REFERRERS_NAMES[referrer_domain] || referrer_domain
      end
    end
  end

  def ppp_info
    if is_purchasing_power_parity_discounted && purchasing_power_parity_info.present?
      { country: ip_country, discount: "#{((1 - purchasing_power_parity_info.factor) * 100).round}%" }
    end
  end

  def requires_reusable_payment_method?
    is_preorder_authorization? || link.is_recurring_billing? || link.native_type == Link::NATIVE_TYPE_COMMISSION || is_installment_payment
  end

  def save_charge_data(processor_charge, chargeable: nil, allow_missing_flow_of_funds: false)
    self.charge_processor_id = processor_charge.charge_processor_id
    self.stripe_refunded = processor_charge.refunded
    self.stripe_transaction_id = processor_charge.id
    self.processor_fee_cents = processor_charge.fee
    self.processor_fee_cents_currency = processor_charge.fee_currency
    self.stripe_fingerprint = chargeable&.fingerprint || processor_charge.card_fingerprint
    self.stripe_card_id = processor_charge.card_instance_id
    self.card_expiry_month = processor_charge.card_expiry_month
    self.card_expiry_year = processor_charge.card_expiry_year
    self.was_zipcode_check_performed = !processor_charge.zip_check_result.nil?
    record_paypal_charge_currency_amounts(processor_charge)
    save!

    record_stripe_payment_method_type(processor_charge)

    check_indian_card_mandate_was_registered(processor_charge)

    charge.update_charge_details_from_processor!(processor_charge) if charge.present?
    return false if allow_missing_flow_of_funds && stripe_charge_processor? && processor_charge.flow_of_funds.blank?

    load_flow_of_funds(processor_charge)
    true
  end

  def record_paypal_charge_currency_amounts(processor_charge)
    return unless processor_charge.is_a?(PaypalCharge) && processor_charge.purchase_unit.present?

    amounts = Purchase::PaypalChargeCurrencySnapshot.amounts_for(purchase: self, purchase_unit: processor_charge.purchase_unit)
    self.paypal_charge_currency_amounts = amounts if amounts.present?
  end

  # The purchase_payment_flows row is written at checkout time with a "card" placeholder,
  # before the charge exists — at that point the server only knows the buyer paid through
  # the Payment Element, not with which method. Once the processor tells us the real
  # method family ("upi", "ideal", ...), correct the row so payment-method rollout
  # metrics don't count every local method as a card. Observability only: never let a
  # metrics correction break charge processing.
  def record_stripe_payment_method_type(processor_charge)
    return unless stripe_charge_processor?

    method_type = processor_charge.payment_method_type
    return if method_type.blank?
    return if purchase_payment_flow.nil?
    return if purchase_payment_flow.stripe_payment_method_type == method_type

    purchase_payment_flow.update!(stripe_payment_method_type: method_type)
  rescue => e
    ErrorNotifier.notify(e, purchase: external_id)
  end

  # A charge that rebills a card the buyer saved earlier: subscription renewals and
  # preorder releases. These run off-session against credentials from a past purchase,
  # unlike first-time checkout charges (even off-session ones in multi-seller carts).
  def is_a_saved_card_rebill?
    preorder.present? || is_recurring_subscription_charge
  end

  def is_an_async_off_session_charge_in_india?
    return false unless stripe_charge_processor? && is_a_saved_card_rebill?

    credit_card&.recurring_upi? || (!credit_card&.upi? && card_country == Compliance::Countries::IND.alpha2)
  end

  # Indian cards must register an RBI e-mandate when a recurring payment is first set up;
  # without one, every future off-session renewal is declined by the issuer. Stripe can
  # complete the registration charge WITHOUT creating a Mandate object, and today that
  # only surfaces a year later as an unexplainable renewal decline. Report it at
  # registration time instead, so the affected subscriptions are visible immediately.
  def check_indian_card_mandate_was_registered(processor_charge)
    return if india_card_mandate_reliability_enabled?
    return unless stripe_charge_processor?
    return unless credit_card&.requires_mandate?
    # Only the purchase that registers the recurring payment is expected to carry a mandate.
    return unless is_original_subscription_purchase? || is_preorder_authorization? || is_upgrade_purchase?
    # Multi-product checkouts register the mandate on a separate setup intent, not this charge.
    return if is_multi_buy?
    return if processor_charge.card_mandate.present?

    ErrorNotifier.notify(
      "Indian card recurring purchase completed without a registered e-mandate — its renewals will be declined by the issuer",
      purchase: external_id,
      stripe_charge: processor_charge.id
    )
  rescue => e
    # This check is observability only; never let it break charge processing.
    ErrorNotifier.notify(e, purchase: external_id)
  end

  def mark_indian_card_mandate_registration!
    return unless india_card_mandate_reliability_enabled?
    return if is_indian_card_mandate_registration?

    update_flag!(:is_indian_card_mandate_registration, true, true)
    clear_flags_change
  end

  def verify_indian_card_mandate_registration!
    return unless india_card_mandate_reliability_enabled?
    return unless is_indian_card_mandate_registration?
    return unless credit_card&.requires_mandate?

    mandate, status = retrieve_indian_card_mandate
    record_indian_card_mandate_status!(status, mandate_id: mandate&.id)
    mandate
  end

  def retrieve_indian_card_mandate
    source_payment_method_id = nil
    mandate_id = if processor_setup_intent_id.present?
      setup_intent = ChargeProcessor.get_setup_intent(merchant_account, processor_setup_intent_id)
      raise "Indian card mandate check found an incomplete SetupIntent" unless setup_intent&.succeeded?

      source_payment_method_id = setup_intent.payment_method_id
      setup_intent.mandate
    elsif stripe_transaction_id.present?
      processor_charge = ChargeProcessor.get_charge(charge_processor_id, stripe_transaction_id, merchant_account:)
      source_payment_method_id = processor_charge.card_instance_id
      processor_charge.card_mandate
    elsif processor_payment_intent_id.present? || charge&.stripe_payment_intent_id.present?
      payment_intent_id = processor_payment_intent_id || charge.stripe_payment_intent_id
      charge_intent = ChargeProcessor.get_charge_intent(merchant_account, payment_intent_id)
      raise "Indian card mandate check found an incomplete PaymentIntent" unless charge_intent&.succeeded?

      source_payment_method_id = charge_intent.payment_method_id
      charge_intent.charge.card_mandate
    end

    mandate = ChargeProcessor.get_mandate(merchant_account, mandate_id) if mandate_id.present?
    status = mandate&.status || "missing"
    raise "Unknown Stripe mandate status: #{status}" unless status.in?(%w[active inactive pending missing])

    payment_method_id = credit_card.processor_payment_method_id.presence || source_payment_method_id
    unless StripeChargeProcessor.mandate_matches_payment_method?(mandate, payment_method_id)
      ErrorNotifier.notify(
        "Indian card mandate does not match the purchase payment method",
        purchase: external_id
      ) if mandate.present?
      return [nil, "missing"]
    end

    [mandate, status]
  end

  def record_indian_card_mandate_status!(status, mandate_id: nil)
    previous_status = indian_card_mandate_status
    with_lock do
      self.indian_card_mandate_missing = status == "missing"
      self.indian_card_mandate_inactive = status == "inactive"
      self.indian_card_mandate_pending = status == "pending"
      save!
    end
    stored_mandate_id = mandate_id if credit_card&.processor_payment_method_id.present?
    subscription&.update_renewal_for_indian_card_mandate!(
      status,
      expected_credit_card_id: credit_card_id,
      expected_registration_purchase_id: id,
      mandate_id: stored_mandate_id,
      clear_reauthorization: status == "active" && indian_card_charge_intent_matches_subscription_terms?,
      notify_buyer: status.in?(%w[inactive missing]),
      notify_buyer_if_already_disabled: previous_status == "pending" && status.in?(%w[inactive missing])
    )
    return if status == "active" || status == previous_status

    ErrorNotifier.notify(
      "Indian card recurring purchase completed without an active e-mandate",
      purchase: external_id,
      mandate_status: status
    )
  end

  def indian_card_charge_intent_matches_subscription_terms?
    return false unless subscription&.indian_card_mandate_requires_reauthorization?
    return false if processor_payment_intent_id.blank?

    intent = ChargeProcessor.get_charge_intent(merchant_account, processor_payment_intent_id)
    return false unless intent&.succeeded?

    card = credit_card
    expected_terms = subscription.indian_card_mandate_terms
    mandate_options = intent.card_mandate_options
    return false if card.nil? || expected_terms.blank? || mandate_options.blank?

    # A restart can need a larger cap because its billing address has higher tax.
    amount_matches = if is_installment_payment && !is_original_subscription_purchase? && subscription.is_installment_plan?
      mandate_options.amount.to_i >= expected_terms[:amount]
    else
      mandate_options.amount.to_i == expected_terms[:amount]
    end

    intent.payment_method_id == card.processor_payment_method_id &&
      intent.customer_id == card.stripe_customer_id &&
      intent.setup_future_usage == "off_session" &&
      intent.currency.to_s.downcase == expected_terms[:currency] &&
      amount_matches &&
      mandate_options.amount_type == "maximum" &&
      mandate_options.interval == expected_terms[:interval] &&
      mandate_options.interval_count&.to_i == expected_terms[:interval_count]&.to_i &&
      Array(mandate_options.supported_types).include?("india")
  end

  def indian_card_mandate_status
    return "missing" if indian_card_mandate_missing?
    return "inactive" if indian_card_mandate_inactive?
    return "pending" if indian_card_mandate_pending?
    "active" if is_indian_card_mandate_registration?
  end

  def india_card_mandate_reliability_enabled?
    Feature.active?(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller) &&
      !is_multi_buy? &&
      !order&.purchases&.many? &&
      !StripeIntentChargeRouting.direct_charge_account?(merchant_account)
  end

  # Same idea as check_indian_card_mandate_was_registered, but for purchases whose recurring
  # payment was registered on a Stripe SetupIntent instead of a charge (multi-product
  # checkouts, free trials, preorders). When the setup intent needed buyer authentication
  # (3DS), the synchronous check in Order::ChargeService never runs — the intent only
  # succeeds later, once the buyer confirms. This is called from that confirmation path,
  # re-fetching the setup intent so a registration that completed without a Mandate object
  # is still reported instead of surfacing as an unexplainable decline at first renewal.
  def check_indian_card_setup_intent_mandate_was_registered
    return unless stripe_charge_processor?
    return unless credit_card&.requires_mandate?
    return if processor_setup_intent_id.blank?

    setup_intent = ChargeProcessor.get_setup_intent(merchant_account, processor_setup_intent_id)
    return unless setup_intent&.succeeded?
    return if setup_intent.mandate.present?

    ErrorNotifier.notify(
      "Indian card recurring purchase completed without a registered e-mandate — its renewals will be declined by the issuer",
      purchase: external_id,
      stripe_setup_intent: processor_setup_intent_id
    )
  rescue => e
    # This check is observability only; never let it break charge processing.
    ErrorNotifier.notify(e, purchase: external_id)
  end

  # Off-session charges on Indian cards and UPI remain in processing for 26 hours on Stripe.
  # We keep the purchase in_progress for that duration, so avoid forced updates (from admin or background jobs).
  def can_force_update?
    in_progress? && (!is_an_async_off_session_charge_in_india? || created_at < 26.hours.ago)
  end

  def linked_license
    if license_key.present?
      license
    elsif is_gift_sender_purchase && gift.giftee_purchase.present? && gift.giftee_purchase.license_key.present?
      gift.giftee_purchase.license
    end
  end

  def load_and_prepare_chargeable(credit_card)
    chargeable = load_chargeable_for_charging
    return chargeable if errors.present?

    validate_chargeable_for_charging(chargeable)
    return chargeable if errors.present?

    if credit_card.present?
      self.credit_card = credit_card
      if credit_card.errors.present?
        self.stripe_error_code = credit_card.stripe_error_code
        self.error_code = credit_card.error_code
        self.errors.add :base, credit_card.errors.messages[:base].first
      end
    end

    prepare_chargeable_for_charge!(chargeable)
  end

  def mandate_options_for_stripe(with_currency: false)
    return unless chargeable&.requires_mandate?
    # We only need to create a mandate if off session charges are required later i.e.
    # either this is a membership purchase or a preorder authorisation purchase.
    return unless is_original_subscription_purchase? || is_preorder_authorization? || is_upgrade_purchase? || setup_future_charges
    # For carts with multiple products, we've already created a setup intent
    # before initiating the checkout and associated a mandate with it
    # Ref: Stripe::SetupIntentsController#create
    return if is_multi_buy?

    # Reauth / card-update purchases enter this method via setup_future_charges, not
    # the original/upgrade flags. Passing nil recurrence here registers a sporadic
    # mandate, which RBI issuers then refuse for the same monthly membership.
    recurrence = subscription_duration if is_original_subscription_purchase? || is_upgrade_purchase? || setup_future_charges
    # An installment plan's price carries no recurrence, the plan does. A new checkout's
    # subscription is only created after this charge succeeds, so fall back to the plan itself.
    recurrence = subscription.recurrence if recurrence.blank? && subscription&.is_installment_plan?
    recurrence = installment_plan.recurrence if recurrence.blank? && is_installment_payment && installment_plan
    interval, interval_count = StripeChargeProcessor.indian_card_mandate_interval(recurrence)

    mandate_options = {
      payment_method_options: {
        card: {
          mandate_options: {
            reference: StripeChargeProcessor::MANDATE_PREFIX + (Rails.env.production? ? external_id : SecureRandom.hex),
            amount_type: "maximum",
            amount: mandate_maximum_amount_cents,
            start_date: Time.current.to_i,
            interval:,
            interval_count:,
            supported_types: ["india"]
          }.compact
        }
      }
    }
    mandate_options[:payment_method_options][:card][:mandate_options][:currency] = "usd" if with_currency
    mandate_options
  end

  # The e-mandate registered with the first charge caps every future off-session charge on
  # this card (RBI rules for Indian cards; see mandate_options_for_stripe). Sizing that cap
  # to the first charge's total breaks subscriptions bought with a limited-duration discount
  # code: once the discount's billing cycles run out, the renewal charges the full
  # undiscounted price, which is guaranteed to exceed a cap sized to the discounted first
  # charge — the renewal then fails at the card network and the buyer has to come back and
  # re-authenticate manually. Size the cap to the largest charge this subscription can
  # legitimately make: the undiscounted equivalent of today's total when the discount is
  # temporary, today's total otherwise.
  def mandate_maximum_displayed_price_cents
    reference_purchase = is_upgrade_purchase? ? subscription.original_purchase : self
    displayed_price_cents = reference_purchase.displayed_price_cents.to_i
    discount = reference_purchase.purchase_offer_code_discount
    return displayed_price_cents if discount.blank? || discount.duration_in_billing_cycles.blank?

    pre_discount_cents = discount.pre_discount_displayed_price_cents ||
      discount.pre_discount_minimum_price_cents * reference_purchase.quantity
    [pre_discount_cents, displayed_price_cents].max
  end

  def indian_card_mandate_price_cents(renewal_price_cents, fixed_rate: nil)
    displayed_price_cents = mandate_maximum_displayed_price_cents
    displayed_price_cents = renewal_price_cents if displayed_price_cents.zero?
    displayed_currency = self[:displayed_price_currency_type].presence || link.price_currency_type
    get_usd_cents(displayed_currency, displayed_price_cents, rate: fixed_rate)
  end

  # Read from the subscription, not an in-memory attribute, so reloaded purchases (receipt
  # previews, mandate caps) see the same exemption the renewal charge will.
  def vat_exempt_territory?
    subscription&.vat_exempt_territory? == true
  end

  def indian_card_mandate_amount_for_billing_info(billing_info, price_cents, buyer_vat_id: business_vat_id)
    info = billing_info.to_h.symbolize_keys
    country = Compliance::Countries.find_by_name(info[:country])&.alpha2 || info[:country]
    return 0 unless price_cents.positive?

    tax = SalesTaxCalculator.new(
      product: link,
      price_cents:,
      shipping_cents: shipping_cents.to_i,
      quantity:,
      buyer_location: {
        postal_code: info[:zip_code] || info[:postal_code],
        country:,
        state: info[:state],
        ip_address:,
        **vat_exempt_territory_location,
      },
      buyer_vat_id:,
      from_discover: was_discover_fee_charged?,
      tax_inclusive: was_priced_tax_inclusive?,
      printed_edition: printed_edition?
    ).calculate
    tax.price_cents + shipping_cents.to_i + tax.tax_cents.to_i
  end

  # `fixed_rate` pins the displayed-to-USD conversion the free-trial branch needs, so a
  # cached-rate refresh between sizing a mandate and validating it compares equal amounts.
  def mandate_maximum_amount_cents(fixed_rate: nil)
    # An upgrade purchase only charges the prorated difference today, and any active
    # discount record lives on the subscription's original purchase rather than on the
    # upgrade purchase itself. Future renewals bill that original purchase (which
    # `Subscription#update_current_plan!` rebuilds to reflect the new plan), so for
    # upgrades derive every input below — charged total, discount record, discounted
    # price, quantity — from the original purchase. Mixing sources would pair the
    # original purchase's total with the upgrade's small prorated price (wildly
    # inflating the cap) or miss a temporary discount that only exists on the original
    # purchase (undersizing the cap so renewals fail).
    #
    # An installment restart must use that same original purchase. The subscription's
    # mandate terms and the post-auth amount check already do; the restart's own total
    # is often a later, smaller installment and would register a cap that cannot match.
    reference_purchase = if use_subscription_original_for_mandate_cap?(fixed_rate:)
      subscription.original_purchase
    else
      self
    end
    base_cents = reference_purchase.total_transaction_cents
    if reference_purchase.is_free_trial_purchase? || reference_purchase.installment_plan_relisted_in_another_currency?
      renewal_price_cents = if reference_purchase.subscription.present?
        reference_purchase.subscription.current_subscription_price_cents
      else
        reference_purchase.mandate_maximum_displayed_price_cents
      end
      price_cents = if reference_purchase.subscription.present?
        reference_purchase.subscription.indian_card_mandate_price_cents(
          reference_purchase,
          renewal_price_cents,
          fixed_rate:
        )
      else
        reference_purchase.indian_card_mandate_price_cents(
          renewal_price_cents,
          fixed_rate: reference_purchase.rate_converted_to_usd.presence
        )
      end
      base_cents = reference_purchase.indian_card_mandate_amount_for_billing_info(
        reference_purchase.slice(:country, :state, :zip_code),
        price_cents
      )
    end
    discount = reference_purchase.purchase_offer_code_discount
    return base_cents if discount.blank? || discount.duration_in_billing_cycles.blank?
    return base_cents unless reference_purchase.displayed_price_cents.to_i.positive?

    # Scale the charged total (which already includes tax) by the pre-discount/discounted
    # price ratio instead of re-deriving price + tax + FX from scratch — the mandate is an
    # upper bound, so a proportional estimate is sufficient and much simpler.
    pre_discount_cents = discount.pre_discount_displayed_price_cents ||
      discount.pre_discount_minimum_price_cents * reference_purchase.quantity
    [(Rational(base_cents * pre_discount_cents, reference_purchase.displayed_price_cents)).ceil, base_cents].max
  end

  # Remaining installments bill the product's current listed price, so after a relisting the
  # signup total is a stale conversion and must not size the mandate.
  def installment_plan_relisted_in_another_currency?
    return false unless is_installment_payment && subscription&.is_installment_plan?

    displayed_currency = self[:displayed_price_currency_type].presence
    displayed_currency.present? && displayed_currency.to_s.downcase != link.price_currency_type.to_s.downcase
  end

  # Stripe rejects a mandate maximum below this charge, so when the original cap is
  # smaller, the cap stays on the charge. Compare that US-cent cap, not a rupee terms amount.
  private def use_subscription_original_for_mandate_cap?(fixed_rate: nil)
    original = subscription&.original_purchase
    return false if original.nil?
    return true if is_upgrade_purchase?
    return false unless installment_plan_restart_mandate?

    original.mandate_maximum_amount_cents(fixed_rate:) >= total_transaction_cents.to_i
  end

  private def installment_plan_restart_mandate?
    setup_future_charges &&
      is_installment_payment &&
      !is_original_subscription_purchase? &&
      subscription&.is_installment_plan?
  end

  def name_or_email
    full_name.presence || email
  end

  def build_flow_of_funds_from_combined_charge(combined_flow_of_funds)
    # Nothing to split until the processor has produced settlement data. Returning nil keeps a
    # missing flow readable as "not settled yet" (Purchase::SyncStatusWithChargeProcessorService
    # and #pending_buyer_presentment_settlement? both read it that way) instead of raising mid-split.
    return if combined_flow_of_funds.nil?

    raise ArgumentError, "Purchase #{id} is not part of charge #{charge&.id}" unless charge.purchases.exists?(id:)

    # The charge can also hold purchases that were not charged (free trials, preorder
    # authorizations). Its amount excludes them, so weighing them would make the weights add up to
    # more than the total and take cents from the charged purchases. They get a share of 0.
    charge_purchases = charge.charged_purchases.sort_by(&:id)
    purchase_index = charge_purchases.index { |purchase| purchase.id == id }

    # The "portion" ratios use total_transaction_cents (whole charge), the
    # gumroad amount, and the seller (complement) amount respectively. Each
    # amount is split across all purchases in the charge with the
    # largest-remainder method so the per-purchase shares always reconcile to
    # the combined charge amount; this purchase takes its own share by index.
    #
    # The weights are canonical US dollar cents while the amounts being split come from the
    # processor and may be in the buyer's currency on a buyer-currency (presentment) charge.
    # That mismatch is harmless because the weights are only ever used as a ratio against each
    # other: each weight is a purchase's canonical total and the divisor is the charge's
    # canonical total, so the ratio carries no denomination of its own and applying it to a
    # buyer-currency amount is correct. The split also preserves whatever currency the
    # combined flow of funds arrived in, rather than relabelling it as dollars.
    #
    # This is load-bearing, not theoretical. A multi-item cart from one seller is a single
    # buyer-currency charge covering several purchases (Charge::PresentmentAllocator splits the
    # presentment total across them), and every checkout purchase is part of a combined charge,
    # so those purchases do reach this split with buyer-currency amounts.
    transaction_weights = charge_purchases.map(&:total_transaction_cents)
    gumroad_weights = charge_purchases.map(&:total_transaction_amount_for_gumroad_cents)
    seller_weights = charge_purchases.map { |purchase| purchase.total_transaction_cents - purchase.total_transaction_amount_for_gumroad_cents }

    share = lambda do |total_cents, weights, weight_total|
      next 0 if purchase_index.nil?

      Charge.allocate_by_largest_remainder(total_cents, weights, weight_total)[purchase_index]
    end

    issued_amount_cents = share.call(combined_flow_of_funds.issued_amount.cents, transaction_weights, charge.amount_cents)
    settled_amount_cents = share.call(combined_flow_of_funds.settled_amount.cents, transaction_weights, charge.amount_cents)
    gumroad_amount_cents = if charge.gumroad_amount_cents == 0
      0
    else
      share.call(combined_flow_of_funds.gumroad_amount.cents, gumroad_weights, charge.gumroad_amount_cents)
    end

    issued_amount = FlowOfFunds::Amount.new(currency: combined_flow_of_funds.issued_amount.currency, cents: issued_amount_cents)
    settled_amount = FlowOfFunds::Amount.new(currency: combined_flow_of_funds.settled_amount.currency, cents: settled_amount_cents)
    gumroad_amount = FlowOfFunds::Amount.new(currency: combined_flow_of_funds.gumroad_amount.currency, cents: gumroad_amount_cents)

    if combined_flow_of_funds.merchant_account_gross_amount.present?
      seller_weight_total = charge.amount_cents - charge.gumroad_amount_cents
      merchant_account_gross_amount_cents = share.call(combined_flow_of_funds.merchant_account_gross_amount.cents, seller_weights, seller_weight_total)
      merchant_account_gross_amount = FlowOfFunds::Amount.new(currency: combined_flow_of_funds.merchant_account_gross_amount.currency,
                                                              cents: merchant_account_gross_amount_cents)
      merchant_account_net_amount_cents = share.call(combined_flow_of_funds.merchant_account_net_amount.cents, seller_weights, seller_weight_total)
      merchant_account_net_amount = FlowOfFunds::Amount.new(currency: combined_flow_of_funds.merchant_account_net_amount.currency,
                                                            cents: merchant_account_net_amount_cents)
    end

    FlowOfFunds.new(issued_amount:, settled_amount:, gumroad_amount:, merchant_account_gross_amount:, merchant_account_net_amount:)
  end

  # The purchase whose buyer can actually leave the review. For a gift, the
  # sender's purchase can never be reviewed — the recipient's linked purchase
  # owns the review (see Purchase::Reviews#original_product_review) — so review
  # reminders resolve a gift-sender purchase to the recipient's purchase. That
  # recipient purchase is not part of the order (order purchases only join
  # checkout line items), which is why callers can't find it by iterating the
  # order's purchases directly.
  def purchase_for_review_reminder
    is_gift_sender_purchase? ? gift_given&.giftee_purchase : self
  end

  def eligible_for_review_reminder?
    # Delegate to the same gate that decides whether the review form is shown and
    # the review counted (`Purchase::Reviews#allows_review_to_be_counted?`). If the
    # two checks drift apart, buyers get a reminder email whose link opens a page
    # with no review form (e.g. purchases flagged `should_exclude_product_review`
    # after a charge reversal, or access-revoked free purchases).
    # `can_contact` is the receipt footer's unsubscribe, and the only opt-out a guest can
    # reach — they have no User row to carry `opted_out_of_review_reminders`.
    allows_review_to_be_counted? &&
      product_review.blank? &&
      !seller&.disable_review_reminders? &&
      can_contact? &&
      (purchaser.present? ? !purchaser.opted_out_of_review_reminders? : true)
  end

  # Review reminders are scheduled at the order level, but the order row is only
  # saved at creation — before any purchase has succeeded — so the order's own
  # after_save hook can't see an eligible purchase yet. Scheduling from the
  # purchase-success transition instead guarantees the reminder is evaluated once
  # a purchase actually reaches a reviewable state.
  def schedule_order_review_reminder
    return if is_test_purchase?

    order&.schedule_review_reminder
  end

  # Recorded from an after-commit job rather than from the state-machine transition, because
  # `after_transition` runs inside the purchase's own transaction: two line items settling
  # concurrently each read the other as still in progress and both skip the write, leaving a
  # partial order permanently unflagged. The job re-reads sibling states after commit and is
  # idempotent, so Sidekiq retries and repeat transitions are both safe.
  def enqueue_record_order_charge_outcome
    order_id = order_purchase&.order_id
    RecordOrderChargeOutcomeJob.perform_async(order_id) if order_id.present?
  end

  # The sender checks its own gates, so this only has to not fail the purchase: a queue outage
  # must never reach the checkout response.
  def enqueue_meta_conversion_event
    SendMetaConversionEventJob.perform_async(id)
  rescue => e
    Rails.logger.error("Failed to enqueue the Meta conversion event for purchase_id=#{id}: #{e.class}: #{e.message}")
  end

  def schedule_indian_card_mandate_registration_check
    return unless is_indian_card_mandate_registration?
    return unless india_card_mandate_reliability_enabled?

    after_commit do
      CheckIndianCardMandateRegistrationJob.perform_async(id)
    end
  end

  def check_for_blocked_customer_emails
    blocked_email = blockable_emails_if_fraudulent_transaction.find do |email|
      BlockedCustomerObject.email_blocked?(email:, seller_id:)
    end

    return if blocked_email.blank?

    self.error_code = PurchaseErrorCode::BLOCKED_CUSTOMER_EMAIL_ADDRESS
    errors.add :base, "Your card was not charged, as the creator has prevented you from purchasing this item. Please contact them for more information."
  end

  def validate_purchasing_power_parity
    return if purchasing_power_parity_card_country_verified?(card_country)
    errors.add :base, "In order to apply a purchasing power parity discount, you must use a card issued in the country you are in. Please try again with a local card, or remove the discount during checkout."
    self.error_code = PurchaseErrorCode::PPP_CARD_COUNTRY_NOT_MATCHING
  end

  # Shared by server-confirmed charges and client-confirm previews.
  # True when PPP verification does not apply, or the card's country matches the buyer's IP country.
  def purchasing_power_parity_card_country_verified?(card_country_alpha2)
    return true if !is_purchasing_power_parity_discounted || seller.purchasing_power_parity_payment_verification_disabled?
    card_country_alpha2 == purchasing_power_parity_country_code
  end

  # Client-confirm checkout has no chargeable to drive Order::ChargeService's merchant-account setup.
  # Resolve it here so gumroad_amount_cents includes processor fees.
  def resolve_merchant_account_and_recompute_fees!(charge_processor_id, merchant_account: nil)
    self.charge_processor_id ||= charge_processor_id
    prepare_merchant_account(charge_processor_id, resolved_merchant_account: merchant_account)
  end

  def total_price_before_installments
    return nil unless is_installment_payment

    price_before_discount = minimum_paid_price_cents_per_unit_before_discount
    minimum_price_cents = if once_per_cart_fixed_offer_code?
      price_before_discount * quantity - offer_amount_off(price_before_discount * quantity)
    else
      (price_before_discount - offer_amount_off(price_before_discount)) * quantity
    end
    minimum_price_cents *= purchasing_power_parity_factor if is_purchasing_power_parity_discounted? && link.purchasing_power_parity_enabled? && offer_code_for_pricing.blank?

    calculated_price = once_per_cart_fixed_offer_code? ? currency_minimum_or_zero(minimum_price_cents) : minimum_price_cents.round
    calculated_price > 0 ? calculated_price : price_cents
  end

  # Set by the checkout validation on this instance only, so the order response can offer the buyer a
  # way back to their cart; nothing about the refusal is persisted.
  def new_customer_offer_code_refused?
    @new_customer_offer_code_refused == true
  end

  private
    def record_printed_edition
      self.is_printed_edition_purchase = printed_edition?
      self.printed_bundle_variant_ids = link.printed_bundle_products.map(&:variant_id) if is_printed_edition_purchase? && link.is_bundle?
    end

    # Unsaved and read-only, so nothing can persist it as a presentment row: a row would turn
    # on the buyer-currency refund and balance paths, which PayPal does not use.
    # Not linked to this purchase either, so building it never fills the purchase_presentment
    # association.
    def paypal_charge_currency_presentment
      return unless charge_processor_id == PaypalChargeProcessor.charge_processor_id

      amounts = paypal_charge_currency_amounts
      return unless amounts.is_a?(Hash) && Purchase::PaypalChargeCurrencySnapshot::KEYS.all? { !amounts[_1].nil? }

      # Keyed by the snapshot, so a snapshot recorded or reloaded later is never served stale.
      @_paypal_charge_currency_presentment ||= {}
      @_paypal_charge_currency_presentment[amounts] ||= PurchasePresentment.new(
        processor: PaypalChargeProcessor.charge_processor_id,
        presentment_currency: amounts["currency"],
        presentment_price_cents: amounts["price_cents"].to_i,
        presentment_tip_cents: amounts["tip_cents"].to_i,
        presentment_seller_tax_cents: amounts["seller_tax_cents"].to_i,
        presentment_gumroad_tax_cents: amounts["gumroad_tax_cents"].to_i,
        presentment_shipping_cents: amounts["shipping_cents"].to_i,
        presentment_total_cents: amounts["total_cents"].to_i,
        presentment_gumroad_amount_cents: 0
      ).tap(&:readonly!)
    end

    # For presentment charges the processor-issued amount is in buyer currency, but the
    # "issued amount" booked to balances must stay the canonical seller/accounting amount;
    # this override is what the BalanceTransaction::Amount factories substitute in.
    def presentment_canonical_issued_amount
      return if purchase_presentment.blank?

      FlowOfFunds::Amount.new(currency: Currency::USD, cents: total_transaction_cents)
    end

    # [issued, holding] labels of the ledger a reversal offsets — the recorded chargeback debit for a
    # re-credit, else the credit itself — so legacy foreign-labelled legs keep netting in one currency
    # whatever the source's payout state (same cents, no FX). Read fresh: the associations can predate a repair.
    def affiliate_reversal_currencies(dispute_won: false, credit: nil)
      credit ||= affiliate_credit
      return [Currency::USD, Currency::USD] if credit.nil?

      ApplicationRecord.connected_to(role: :writing) do
        success_id, chargeback_id = AffiliateCredit.where(id: credit.id).pick(:affiliate_credit_success_balance_id, :affiliate_credit_chargeback_balance_id)
        source_id = dispute_won ? chargeback_id || success_id : success_id
        merchant_account_id, *labels = Balance.where(id: source_id).pick(:merchant_account_id, :currency, :holding_currency)
        merchant_account_id.present? && merchant_account_id == affiliate_merchant_account&.id ? labels : [Currency::USD, Currency::USD]
      end
    end

    # This purchase's refunds that actually moved money, as an in-memory array.
    #
    # Presentment refund amounts live as snapshots in refunds.json_data rather than
    # database columns (see gumroad#5419: aggregate refunded-presentment reporting has to
    # be derived deliberately, never SUM()ed in SQL), so every buyer-currency refund
    # figure has to walk the refunds in Ruby. Uses the same effective?/loaded? pattern as
    # amount_refunded_cents, so callers that preload :refunds — the Sales API, the CSV
    # export, and the receipt and invoice presenters — issue no extra query per purchase.
    def refunds_that_moved_money
      association(:refunds).loaded? ? refunds.select(&:effective?) : refunds.effective.to_a
    end

    # Made by #refund_gumroad_taxes!, which returns the tax and none of the price.
    def tax_only_refunds
      refunds_that_moved_money.select { _1.amount_cents.to_i.zero? && _1.gumroad_tax_cents.to_i.positive? }
    end

    # Refund counterpart of presentment_canonical_issued_amount: the processor refund is
    # issued in the buyer's currency, but the balance debit must be booked against the
    # canonical gross refund amount recorded on the refund row.
    def presentment_canonical_refund_issued_amount(refund)
      return if purchase_presentment.blank? || refund.blank?

      FlowOfFunds::Amount.new(currency: Currency::USD, cents: -1 * refund.total_transaction_cents)
    end

    # Dispute counterpart: the processor pulls the disputed amount in the buyer's
    # currency, but the balance debit must be booked against the canonical gross that
    # remains chargeable on this purchase (full canonical gross, or the unrefunded
    # remainder when the purchase was partially refunded before the dispute). The gross
    # is snapshotted right before the debit runs, so the debit and the eventual
    # dispute-won re-credit always book the same number.
    def presentment_canonical_dispute_issued_amount
      return if purchase_presentment.blank?

      FlowOfFunds::Amount.new(currency: Currency::USD, cents: -1 * (presentment_dispute_debited_gross_cents || gross_amount_refundable_cents))
    end

    # Dispute-won counterpart: the re-credit mirrors the dispute debit, so it books the
    # same canonical gross back with a positive sign. It reads the gross that was
    # snapshotted when the debit was booked, so refunds recorded between the debit and
    # the win (webhook refunds create the row but skip the balance decrement while a
    # dispute is active) cannot make the re-credit diverge from the debit.
    #
    # Disputes debited before the snapshot existed get no override: their debit was
    # booked straight from the processor flow of funds (in the buyer's currency), so the
    # re-credit mirrors the same flow of funds and returns exactly what was taken.
    # Reconstructing a canonical amount here could only diverge from that debit.
    def presentment_canonical_dispute_won_issued_amount
      return if purchase_presentment.blank?
      return if presentment_dispute_debited_gross_cents.blank?

      FlowOfFunds::Amount.new(currency: Currency::USD, cents: presentment_dispute_debited_gross_cents)
    end

    # Records, at dispute-debit time, the canonical gross the debit is about to book.
    # Idempotent: a webhook re-fire keeps the first snapshot.
    def snapshot_presentment_dispute_debited_gross!
      return if purchase_presentment.blank?
      return if presentment_dispute_debited_gross_cents.present?

      self.presentment_dispute_debited_gross_cents = gross_amount_refundable_cents
      save!
    end

    # Selects the canonical override for a refund-or-chargeback balance debit. Returns
    # nil for non-presentment purchases so the processor flow of funds is used as-is.
    def presentment_canonical_refund_or_chargeback_issued_amount(refund:, dispute:)
      return if purchase_presentment.blank?

      dispute.present? ? presentment_canonical_dispute_issued_amount : presentment_canonical_refund_issued_amount(refund)
    end

    def web_csv_parity_fields
      {
        utm_source: utm_link&.utm_source,
        utm_medium: utm_link&.utm_medium,
        utm_campaign: utm_link&.utm_campaign,
        utm_term: utm_link&.utm_term,
        utm_content: utm_link&.utm_content,
        tip_cents: tip&.value_usd_cents,
        tax_cents: web_csv_tax_cents,
        price_including_listed_tax_cents:,
        shipping_cents:,
        tax_label: (tax_label(include_tax_rate: false) if has_tax_label?),
        tax_included_in_price:,
        payment_processor: web_csv_payment_processor,
        processor_transaction_id: (stripe_transaction_id if web_csv_payment_processor.present?),
        processor_fee_cents: (processor_fee_cents if web_csv_payment_processor.present?),
        processor_fee_currency: (processor_fee_cents_currency if web_csv_payment_processor.present?),
        access_revoked: is_access_revoked,
        preorder_authorization_time: (preorder.created_at if is_preorder_charge?),
        variants_price_cents: variant_extra_cost,
        review: alive_original_product_review&.message,
        cancellation_date: subscription&.user_requested_cancellation_at,
        subscription_end_date: subscription&.termination_date,
        sent_abandoned_cart_email: sent_abandoned_cart_email?
      }
    end

    def web_csv_tax_cents
      gumroad_responsible_for_tax? ? gumroad_tax_cents : tax_cents
    end

    # Sales API v2 buyer-presentment fields (gumroad#5419, Phase 4 / Open Question 8).
    # Present only when this purchase was charged in the buyer's own currency (a
    # purchase_presentment row exists — i.e. the processor charge currency differed
    # from Gumroad's canonical USD accounting path). Strictly additive: canonical
    # fields like price, tip_cents, and tax_cents keep their existing seller/accounting
    # meaning, and these amounts are buyer-currency minor units (whole yen for
    # zero-decimal currencies like JPY), NOT seller revenue.
    # Returns nil for canonical-USD sales so as_json's delete_if drops the key entirely.
    def buyer_presentment_api_fields
      presentment = purchase_presentment
      return if presentment.nil?

      {
        currency: presentment.presentment_currency,
        price_cents: presentment.presentment_price_cents,
        tip_cents: presentment.presentment_tip_cents,
        seller_tax_cents: presentment.presentment_seller_tax_cents,
        gumroad_tax_cents: presentment.presentment_gumroad_tax_cents,
        shipping_cents: presentment.presentment_shipping_cents,
        total_cents: presentment.presentment_total_cents,
        # String to survive JSON round-trips without float precision loss.
        fx_rate: presentment.charge_presentment&.fx_rate&.to_s,
        refunded_cents: buyer_presentment_refunded_cents
      }
    end

    def web_csv_payment_processor
      return "paypal" if paypal_order_id?

      "stripe_connect" if charged_using_stripe_connect_account?
    end

    def resolved_offer_code_discount_for_buyer
      if offer_code.existing_customers_only? || offer_code.tiered?
        # A discount earned by owning the product is the owner's own: it does not carry over to a
        # gift, or one qualified owner could gift unlimited copies at the owner price. A gift is
        # priced as for a buyer with no ownership, so an existing-customers code is refused and a
        # tiered code gives only its zero-month tier.
        evaluated_discount = offer_code.evaluate_for_buyer(is_gift_sender_purchase? ? nil : offer_code_buyer, product: link)
        return nil if offer_code.existing_customers_only? && evaluated_discount.blank?
        return nil if offer_code.tiered? && evaluated_discount.nil?
        return evaluated_discount if offer_code.tiered? && evaluated_discount.present?
      end

      offer_code.is_percent? ?
        { type: "percent", percents: offer_code.amount } :
        { type: "fixed", cents: offer_code.amount }
    end

    def offer_code_buyer
      instance_variable_defined?(:@authenticated_offer_code_buyer) ? authenticated_offer_code_buyer : purchaser
    end

    def auto_delete_single_use_offer_code
      offer_code.auto_delete_if_single_use_exhausted!
    rescue => e
      Rails.logger.warn("Failed to auto-delete single-use offer code #{offer_code.id}: #{e.message}")
    end

    # The offer code whose discount applies to this purchase's PRICE. Unlike #original_offer_code
    # (used for display), pricing honors the cached discount even after the live code is soft
    # deleted — so legacy installment charges keep the agreed discount — and applies a commission
    # deposit's code to its completion purchase. Must be used consistently across the discount
    # amount, the negative-price clamp, and the PPP guard so they never disagree.
    #
    # Deliberately not memoized: a purchase's discount state changes during its lifecycle (the
    # cached discount is built mid-pricing; the offer code can be deleted), so each caller must
    # resolve against the current state. The cost is negligible — no query, since the discount
    # and its offer code are already loaded on the pricing path.
    def offer_code_for_pricing
      original_offer_code(include_deleted: is_commission_completion_purchase? || has_cached_offer_code?)
    end

    def offer_amount_off(purchase_min_price)
      return 0 unless offer_code_applies_to_selected_variant?

      offer_code_for_pricing&.amount_off(purchase_min_price) || 0
    end

    # The price floor stays at the undiscounted price when the buyer picked an option the seller
    # limited the code away from, so a tampered checkout cannot buy an ineligible option for free.
    # A cached discount is a pricing stub carrying no scope of its own, so read the persisted code.
    def offer_code_applies_to_selected_variant?
      offer_code = purchase_offer_code_discount&.offer_code || offer_code_for_pricing
      return true if offer_code.nil?

      offer_code.applicable_to_variants?(link, variant_attributes)
    end

    def currency_minimum_or_zero(price_cents)
      rounded_price = price_cents.round
      return link.currency["min_price"] if rounded_price.positive? && rounded_price < link.currency["min_price"]

      rounded_price
    end

    def once_per_cart_fixed_offer_code?
      pricing_offer_code = offer_code_for_pricing
      pricing_offer_code&.is_cents? && pricing_offer_code.once_per_cart?
    end

    # What a pay-what-you-want member renews at once a limited-duration code ends.
    def verified_limited_discount_picked_price_cents
      return unless tier&.customizable_price? && offer_code&.duration_in_billing_cycles.present?

      # A free first payment saves no card to charge the picked price to.
      return unless perceived_price_cents.to_i.positive?

      unit_price = pre_discount_unit_price_cents
      return if unit_price.nil? || unit_price < minimum_paid_price_cents_per_unit_before_discount

      # Checkout and Ruby can round the percentage a cent apart on each unit.
      discounted_total = [unit_price - offer_amount_off(unit_price), 0].max * quantity
      return if (discounted_total - perceived_price_cents).abs > quantity

      unit_price * quantity
    end

    def transformed_once_per_cart_price_cents(pre_discount_price_cents)
      price = [pre_discount_price_cents - offer_amount_off(pre_discount_price_cents), 0].max
      price = currency_minimum_or_zero(price)
      price = if is_free_trial_purchase
        0
      elsif is_commission_completion_purchase
        price * (1 - Commission::COMMISSION_DEPOSIT_PROPORTION)
      elsif link.native_type == Link::NATIVE_TYPE_COMMISSION
        price * Commission::COMMISSION_DEPOSIT_PROPORTION
      elsif is_installment_payment
        calculate_installment_payment_price_cents(price)
      else
        price
      end
      price -= prorated_discount_price_cents if is_upgrade_purchase && prorated_discount_price_cents
      price.round
    end

    def displayed_price_usd_cents
      get_usd_cents(displayed_price_currency_type, displayed_price_cents)
    end

    def transcode_product_videos
      # Transcode videos immediately after successful purchase
      link.transcode_videos!(queue: "critical")

      # Videos uploaded in the future would be automatically transcoded since the product would contain at least one
      # successful purchase. We can disable transcode on purchase to avoid unnecessary transcode attempts.
      link.transcode_videos_on_purchase = false
      # Flag bookkeeping only: validating here would let an unrelated product validation (a published
      # bundle that has lost all its products) abort the transition and leave a paid purchase stuck.
      link.save!(validate: false)
    end

    def process_without_charging!(reservable_offer_code: nil, locked_rate: nil)
      set_price_and_rate(locked_rate:)
      calculate_fees
      if reservable_offer_code
        # Serialize the final availability check with the reservation write.
        reservable_offer_code.with_lock do
          save if reservable_offer_code_available?(reservable_offer_code)
        end
      else
        save
      end

      return if errors.present? || is_gift_receiver_purchase

      create_sales_tax_info!

      self.was_priced_tax_inclusive = priced_tax_inclusive?
      calculate_shipping(locked_rate:)
      save

      if free_purchase?
        check_for_blocked_customer_emails
        return
      end

      should_prepare_for_charge = !is_test_purchase? && !skip_preparing_for_charge
      if should_prepare_for_charge
        unless is_part_of_combined_charge?
          chargeable = load_chargeable_for_charging
          return if errors.present?

          validate_chargeable_for_charging(chargeable)
          return if errors.present?

          chargeable = prepare_chargeable_for_charge!(chargeable)
          return if errors.present?
        end
      end

      purchase_sales_tax_info.card_country_code = card_country if is_part_of_combined_charge?
      calculate_taxes
      return if errors.present?

      self.price_cents += tax_cents if was_tax_excluded_from_price
      self.total_transaction_cents = self.price_cents + gumroad_tax_cents

      # Actually add the shipping amount to price cents and update total transaction cents
      self.price_cents += shipping_cents
      self.total_transaction_cents += shipping_cents

      apply_buyer_currency_quote_canonical_components!
      return if errors.present?

      calculate_fees

      purchase_sales_tax_info.save
      save
      tip.save! if errors.empty? && tip&.has_changes_to_save?
      validate_lulu_copies_are_paid_for
      return if errors.present?

      return unless should_prepare_for_charge

      unless is_part_of_combined_charge?
        validate_purchasing_power_parity
        return if errors.present?

        if is_preorder_authorization || is_free_trial_purchase?
          create_setup_intent(chargeable) if setup_future_charges
          return
        end

        check_for_blocked_customer_emails
        return if errors.present?
      end

      chargeable
    end

    def apply_buyer_currency_quote_canonical_components!
      components = buyer_currency_quote_canonical_components
      return if components.blank?
      # PayPal/Braintree discard the quote before verify!. A leftover token must
      # not overwrite the USD split, and a stale token must not fail the charge.
      return unless buyer_currency_quote_components_may_apply?

      component_price_cents = components.fetch(:price_cents).to_i
      component_tip_cents = components.fetch(:tip_cents).to_i
      component_seller_tax_cents = components.fetch(:seller_tax_cents).to_i
      component_gumroad_tax_cents = components.fetch(:gumroad_tax_cents).to_i
      component_shipping_cents = components.fetch(:shipping_cents).to_i
      signed_total_cents = component_price_cents + component_tip_cents +
        component_seller_tax_cents + component_gumroad_tax_cents + component_shipping_cents

      submitted_tip_cents = tip&.value_usd_cents.to_i
      submitted_price_cents = price_cents.to_i - submitted_tip_cents - shipping_cents.to_i
      submitted_price_cents -= tax_cents.to_i if was_tax_excluded_from_price
      submitted_components = [
        submitted_price_cents,
        submitted_tip_cents,
        tax_cents.to_i,
        gumroad_tax_cents.to_i,
        shipping_cents.to_i,
      ]
      signed_components = [
        component_price_cents,
        component_tip_cents,
        component_seller_tax_cents,
        component_gumroad_tax_cents,
        component_shipping_cents,
      ]
      # Rounding slack is for FX pennies, not non-price component presence.
      # Stripe verify! only sees line totals, so a component appearing or
      # disappearing within slack, or a same-total remap, must fail closed.
      unless component_tip_cents.positive? == submitted_tip_cents.positive? &&
          component_seller_tax_cents.positive? == tax_cents.to_i.positive? &&
          component_gumroad_tax_cents.positive? == gumroad_tax_cents.to_i.positive? &&
          component_shipping_cents.positive? == shipping_cents.to_i.positive? &&
          signed_components.zip(submitted_components).all? do |signed_cents, submitted_cents|
            (signed_cents - submitted_cents).abs <= BUYER_CURRENCY_QUOTE_ROUNDING_SLACK_CENTS
          end &&
          (submitted_components.sum - signed_total_cents).abs <= BUYER_CURRENCY_QUOTE_ROUNDING_SLACK_CENTS
        reject_stale_buyer_currency_quote_components!
        return
      end

      tip.value_usd_cents = component_tip_cents if tip.present?
      self.tax_cents = component_seller_tax_cents
      self.gumroad_tax_cents = component_gumroad_tax_cents
      self.shipping_cents = component_shipping_cents
      self.price_cents = component_price_cents + component_tip_cents
      self.price_cents += component_seller_tax_cents if was_tax_excluded_from_price
      self.price_cents += component_shipping_cents
      self.total_transaction_cents = signed_total_cents
    end

    def buyer_currency_quote_components_may_apply?
      charge_processor_id.blank? || stripe_charge_processor?
    end

    def reject_stale_buyer_currency_quote_components!
      errors.add :base, Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE
      self.error_code = PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID
    end

    def load_flow_of_funds(processor_charge)
      # Nil means two different things: on Gumroad-held money the canonical USD total is all
      # there is to record, but on seller-held money Stripe settlement data simply has not
      # arrived yet (StripeCharge#build_flow_of_funds), and dollars there become the holding
      # amount of an account denominated in its own currency — a balance no payout picks up
      # (gumroad-private#1471). Presentment stays nil for the same reason.
      unknown_stripe_ownership = stripe_charge_processor? && settlement_merchant_account.nil?
      if funds_held_by_gumroad? && !buyer_presentment? && !charge&.charge_presentment.present? && !unknown_stripe_ownership
        # Sized to the whole charge, because the combined-charge split below divides by it.
        # Stripe with a missing merchant_account is unknown ownership, not Gumroad-held USD.
        flow_amount_cents = is_part_of_combined_charge? ? charge.amount_cents : total_transaction_cents
        processor_charge.flow_of_funds ||= FlowOfFunds.build_simple_flow_of_funds(Currency::USD, flow_amount_cents)
      end

      self.flow_of_funds = if is_part_of_combined_charge?
        build_flow_of_funds_from_combined_charge(processor_charge.flow_of_funds)
      else
        processor_charge.flow_of_funds
      end
    end

    # Only Stripe routes charges into seller-owned accounts (destination and direct), so every
    # other processor is Gumroad-held. Not charged_using_gumroad_merchant_account?, which is also
    # true of a seller's own custom account, nor MerchantAccount#holder_of_funds, which answers
    # the same question by dispatching through the charge-processor registry.
    # Prefer the Charge's account when a Charge exists: that is where the money actually sat.
    def funds_held_by_gumroad?
      !(stripe_charge_processor? && settlement_merchant_account&.user_id.present?)
    end

    # Charge.merchant_account wins when the Charge row exists, even if that account is nil.
    # Falling back to Purchase.merchant_account only when there is no Charge keeps a leftover
    # Gumroad account from minting USD on a seller-held charge, and a nil purchase account
    # from suppressing the USD fallback on a known Gumroad-held charge.
    def settlement_merchant_account
      charge.present? ? charge.merchant_account : merchant_account
    end

    def additional_fields_for_creator_app_api
      alert_string = if self.price_cents == 0 && !ships_physical_good?
        "New download of #{link.name}"
      else
        "New sale of #{link.name} for #{formatted_total_price}"
      end

      {
        alert: alert_string,
        product_thumbnail_url: link.thumbnail&.alive&.url.presence,
        formatted_total_price:,
        refunded: stripe_refunded?,
        partially_refunded: stripe_partially_refunded,
        chargedback: chargedback_not_reversed?,
      }
    end

    def determine_affiliate_balance_cents
      return 0 if affiliate.nil?
      return 0 if affiliate.affiliate_user_id == seller_id

      if credits_direct_affiliate?
        # Collab purchase with a direct affiliate: the affiliate's commission comes off the top, then
        # the collaborator takes their cut of what is left. The column holds the sum of both credits.
        # Either cut can floor below zero on a cheap product, where the fee leaves too little of the
        # price. A credit that is not positive is never posted (`increment_affiliates_balance!`
        # skips it), so it has to count as zero here too — otherwise the seller's net is debited a
        # credit nobody received.
        direct_cents = (direct_affiliate_cut * commissionable_price_usd_cents - determine_direct_affiliate_fee_cents).floor
        collaborator_cents = (affiliate_cut * (1 - direct_affiliate_cut) * commissionable_price_usd_cents - determine_affiliate_fee_cents).floor
        self.direct_affiliate_credit_cents = direct_cents.clamp(0, nil)
        return self.direct_affiliate_credit_cents + collaborator_cents.clamp(0, nil)
      end

      affiliate_cents = affiliate_cut * commissionable_price_usd_cents
      affiliate_cents -= determine_affiliate_fee_cents
      affiliate_cents.floor
    end

    # Nobody earns a share of the tax inside a tax-inclusive price.
    def commissionable_price_usd_cents
      was_priced_tax_inclusive? ? price_cents - shipping_cents : displayed_price_usd_cents
    end

    def affiliate_cut
      return affiliate.basis_points(product_id: link_id) / 10_000.0 unless credits_direct_affiliate?

      self.collaborator_basis_points ||= affiliate_credit&.basis_points || affiliate.basis_points(product_id: link_id)
      collaborator_basis_points / 10_000.0
    end

    def determine_affiliate_fee_cents
      return 0 if fee_cents.blank? || (!affiliate.collaborator? && (seller.bears_affiliate_fee? || Feature.active?(:sellers_bear_affiliate_fees)))
      # With a direct affiliate on a collab purchase, the collaborator pays their cut of the fee that
      # is left after the direct affiliate's share.
      return affiliate_cut * (shared_fee_cents - determine_direct_affiliate_fee_cents) if credits_direct_affiliate?
      affiliate_cut * shared_fee_cents
    end

    def direct_affiliate_cut
      self.direct_affiliate_basis_points ||= direct_affiliate_credit&.basis_points || direct_affiliate.basis_points(product_id: link_id)
      direct_affiliate_basis_points / 10_000.0
    end

    # Same rule as a direct affiliate on a product without a collaborator.
    def determine_direct_affiliate_fee_cents
      return 0 if fee_cents.blank? || seller.bears_affiliate_fee? || Feature.active?(:sellers_bear_affiliate_fees)
      direct_affiliate_cut * shared_fee_cents
    end

    # An affiliate gets no share of the shipping, so pays no share of what Lulu charges for it.
    def shared_fee_cents = fee_cents - [shipping_cents.to_i, lulu_cost_cents].min

    # Private: truncate the referrer so that they fit in our mysql string column.
    def truncate_referrer
      self.referrer = referrer.first(191) if referrer
    end

    # Private: Prepare for charging the chargeable and retrieve any information about the chargeable that's needed
    # for risk analysis prior to charge. Will also return a chargeable that may be the same object or a new object.
    # If a new chargeable is to be converted into a CreditCard for later use by a user, or for a preorder or subscription
    # then the given chargeable will be used to persist a credit card and then a new chargeable will be created from that
    # credit card. The new chargeable will be returned.
    #
    # Returns: The final chargeable that should be used for charging. May be the same object passed in or different.
    def prepare_chargeable_for_charge!(chargeable)
      begin
        self.card_visual = chargeable.visual
        self.card_expiry_month = chargeable.expiry_month if chargeable.expiry_month.present?
        self.card_expiry_year = chargeable.expiry_year if chargeable.expiry_year.present?

        if credit_card.nil? && save_chargeable?
          self.setup_future_charges = true
          self.credit_card = CreditCard.create(chargeable, card_data_handling_mode, purchaser)

          if credit_card.errors.present?
            self.stripe_error_code = credit_card.stripe_error_code
            self.error_code = credit_card.error_code
            errors.add :base, credit_card.errors.messages[:base].first
            return
          end

          credit_card.users << purchaser if purchaser.present?
        end

        # Attach shipping address to the purchaser if option is selected.
        if save_shipping_address && purchaser.present? && street_address.present?
          purchaser.update!(
            street_address:,
            city:,
            state:,
            zip_code:,
            country:
          )
        end

        # The chargeable will be prepared and information within the chargeable may be updated or now be available.
        # The chargeable may also contact a charge processor so this call may not be fast and if the call fails or
        # the chargeable is declined by the processor (indicated by the false value) we'll stop the purchase here.
        chargeable.prepare!

        # after the chargeable is prepared, all information about it is updated into the purchase
        self.charge_processor_id = chargeable.charge_processor_id
        self.stripe_fingerprint = chargeable.fingerprint
        self.card_type = chargeable.card_type
        self.card_country = chargeable.country
        purchase_sales_tax_info.card_country_code = chargeable.country
        self.credit_card_zipcode = chargeable.zip_code
        self.card_visual = chargeable.visual
        self.card_expiry_month = chargeable.expiry_month
        self.card_expiry_year = chargeable.expiry_year
      rescue ChargeProcessorInvalidRequestError => e
        # The processor rejected our request as malformed — a deterministic failure on our
        # side, not an outage. Record it under its own code so a code regression shows up in
        # monitoring instead of hiding inside Stripe-outage noise. Retry behavior is unchanged.
        logger.error "Error while preparing chargeable: #{e.message} in purchase: #{external_id}"
        errors.add :base, PurchaseErrorCode.buyer_facing_message(PurchaseErrorCode::PROCESSOR_INVALID_REQUEST, e.processor_error_code)
        self.error_code = PurchaseErrorCode::PROCESSOR_INVALID_REQUEST
        self.stripe_error_code = e.processor_error_code if stripe_error_code.blank?
      rescue ChargeProcessorUnavailableError => e
        logger.error "Error while preparing chargeable: #{e.message} in purchase: #{external_id}"
        errors.add :base, "There is a temporary problem, please try again (your card was not charged)."
        self.error_code = charge_processor_unavailable_error
      rescue ChargeProcessorCardError => e
        self.stripe_error_code = e.error_code
        logger.info "Error while preparing chargeable: #{e.message} in purchase: #{external_id}"
        errors.add :base, PurchaseErrorCode.customer_error_message(e.message)
      end

      chargeable
    end

    def save_chargeable?
      (purchaser.present? && save_card && chargeable&.can_be_saved?) || requires_reusable_payment_method?
    end

    def charge_processor_unavailable_error
      if charge_processor_id.blank? || stripe_charge_processor?
        PurchaseErrorCode::STRIPE_UNAVAILABLE
      else
        PurchaseErrorCode::PAYPAL_UNAVAILABLE
      end
    end

    def prepare_merchant_account(charge_processor_id, resolved_merchant_account: nil)
      # Note: This assumes for the time being that all chargeables have only one internal chargeable.
      # Single-seller callers may pass a pre-resolved account to skip the per-purchase lookup.
      self.merchant_account = if credit_card&.recurring_upi?
        # UPI Autopay is enrolled on Gumroad's Stripe account; a seller connecting Stripe later
        # must not move the saved Customer and PaymentMethod to an account that cannot see them.
        MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)
      else
        resolved_merchant_account || eur_native_usd_transfer_account_for(charge_processor_id) ||
          seller.merchant_account(charge_processor_id) || MerchantAccount.gumroad(charge_processor_id)
      end
      if merchant_account&.is_a_brazilian_stripe_connect_account? && affiliate.present?
        self.error_code = PurchaseErrorCode::BRAZILIAN_MERCHANT_ACCOUNT_WITH_AFFILIATE
        errors.add(:base, "Affiliate sales are not currently supported for this product.")
      end
      calculate_fees
    end

    # The platform account, when the checkout's signed native-EUR quote moved this
    # destination-charge seller's charge onto it (Checkout::BuyerCurrencyEligibility::
    # EUR_NATIVE_USD_TRANSFER_FEATURE_NAME). Set by the charge services from the verified token.
    def eur_native_usd_transfer_account_for(charge_processor_id)
      return if charge_processor_id != StripeChargeProcessor.charge_processor_id

      eur_native_usd_transfer_merchant_account
    end

    def create_setup_intent(chargeable)
      with_charge_processor_error_handler do
        mandate_options = mandate_options_for_stripe(with_currency: true)
        mark_indian_card_mandate_registration! if mandate_options.present?
        self.setup_intent = ChargeProcessor.setup_future_charges!(self.merchant_account, chargeable,
                                                                  mandate_options:,
                                                                  seller:)
        return unless setup_intent.present?

        self.processor_setup_intent_id = setup_intent.id
        credit_card.store_stripe_setup_intent_id!(merchant_account, setup_intent.id) if credit_card&.requires_mandate?
        save!

        unless setup_intent.succeeded? || setup_intent.requires_action?
          errors.add :base, "Sorry, something went wrong."
        end
      end
    end

    # Processor args for an off-session purchase whose buyer-currency price was fixed earlier.
    # UPI renewals require their stored INR terms; other rails retain the canonical-USD fallback.
    def later_charge_presentment_processor_args(off_session:)
      return {} unless off_session || charge_shown_in == :listed_currency

      upi_autopay = credit_card&.recurring_upi?
      indian_card_mandate_currency = if !upi_autopay && subscription&.india_card_mandate_reliability_enabled? &&
                                        credit_card&.requires_mandate?
        subscription.indian_card_mandate_terms&.dig(:currency)
      end
      return {} if indian_card_mandate_currency == Currency::USD

      required_currency = if upi_autopay
        Currency::INR
      elsif indian_card_mandate_currency.present?
        indian_card_mandate_currency
      end
      return {} if charge_shown_in == :usd && required_currency.blank?

      if upi_autopay
        if Feature.inactive?(Checkout::PaymentMethodResolver::UPI_RECURRING_SERVICING_FEATURE)
          defer_upi_recurring_renewal!("servicing flag inactive")
        end
        fail_upi_recurring_authorization!("charge processor changed") unless charge_processor_id == StripeChargeProcessor.charge_processor_id
        fail_upi_recurring_authorization!("merchant account changed") unless merchant_account&.stripe_charge_processor?
        fail_upi_recurring_authorization!("purchase is not a subscription renewal") if subscription.blank? || is_original_subscription_purchase?
      else
        return {} unless charge_processor_id == StripeChargeProcessor.charge_processor_id
        return {} unless merchant_account&.stripe_charge_processor?
        return {} unless required_currency.present? || Checkout::BuyerCurrencyEligibility.seller_enabled?(seller)
      end

      required_currency_errors = if required_currency.present? && !upi_autopay
        {
          required_currency_error_code: PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING,
          required_currency_error_message: "Your card's recurring payment authorization is not active. Please update your payment method to continue."
        }
      else
        {}
      end
      result = Purchase::LaterChargePresentmentService.new(
        merchant_account:,
        purchases: [self],
        amount_cents: total_transaction_cents,
        gumroad_amount_cents: total_transaction_amount_for_gumroad_cents,
        required_currency:,
        **required_currency_errors
      ).perform
      return {} if result.blank?

      {
        processor_amount_cents: result.processor_amount_cents,
        processor_currency: result.processor_currency,
        processor_gumroad_amount_cents: result.processor_gumroad_amount_cents,
        stripe_fx_quote_id: result.stripe_fx_quote_id,
      }
    end

    def fail_upi_recurring_authorization!(reason)
      ErrorNotifier.notify("UPI Autopay renewal rejected before Stripe submit", reason:, purchase_id: id)
      raise ChargeProcessorCardError.new(
        PurchaseErrorCode::UPI_RECURRING_AUTHORIZATION_REQUIRED,
        StripeChargeProcessor::UPI_PAYMENT_METHOD_UPDATE_MESSAGE
      )
    end

    def defer_upi_recurring_renewal!(reason)
      ErrorNotifier.notify("UPI Autopay renewal deferred before Stripe submit", reason:, purchase_id: id)
      raise ChargeProcessorUnavailableError, "UPI Autopay renewals are temporarily paused"
    end

    # Converts the RBI e-mandate cap into the currency this charge will actually settle in. See
    # Charge::CreateService#mandate_options_in_charge_currency for the full reasoning; this is the
    # renewal-path counterpart, kept deliberately identical in behaviour.
    def mandate_options_in_charge_currency(mandate_options, presentment_args, canonical_amount_cents)
      return mandate_options if mandate_options.blank?

      presentment_currency = presentment_args[:processor_currency]
      return mandate_options if presentment_currency.blank? || presentment_currency == Currency::USD

      canonical_cap_cents = mandate_options.dig(:payment_method_options, :card, :mandate_options, :amount)
      return mandate_options if canonical_cap_cents.blank?
      return mandate_options unless canonical_amount_cents.to_i.positive?

      presentment_cap_cents = (Rational(canonical_cap_cents * presentment_args[:processor_amount_cents].to_i,
                                        canonical_amount_cents)).ceil
      # A cap below the amount being charged would decline this very renewal.
      presentment_cap_cents = [presentment_cap_cents, presentment_args[:processor_amount_cents].to_i].max

      inner = mandate_options[:payment_method_options][:card][:mandate_options]
                .merge(amount: presentment_cap_cents)
                .except(:currency)
      mandate_options.deep_merge(
        payment_method_options: { card: { mandate_options: inner } }
      )
    end

    def validate_indian_card_mandate_for_rebill!(chargeable)
      return unless stripe_charge_processor?
      return if subscription.blank?
      return unless india_card_mandate_reliability_enabled?
      return unless credit_card&.requires_mandate?

      mandate, status, source = subscription&.indian_card_mandate_for(credit_card_id) || [nil, "missing", nil]
      source&.record_indian_card_mandate_status!(status, mandate_id: mandate&.id)

      if status == "active"
        stripe_chargeable = chargeable.get_chargeable_for(StripeChargeProcessor.charge_processor_id)
        stripe_chargeable.validated_stripe_mandate_id = mandate.id
        return
      end

      if status == "pending" && source.present?
        source.mark_indian_card_mandate_registration!
        CheckIndianCardMandateRegistrationJob.perform_async(source.id)
      end
      ErrorNotifier.notify(
        "Off-session charge on an Indian card has no active e-mandate to reference",
        reference: external_id,
        mandate_status: status,
        fail_fast: true
      )
      error_code = {
        "missing" => PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING,
        "inactive" => PurchaseErrorCode::INDIA_CARD_MANDATE_INACTIVE,
        "pending" => PurchaseErrorCode::INDIA_CARD_MANDATE_PENDING,
      }.fetch(status)
      raise ChargeProcessorCardError.new(
        error_code,
        "Your card's recurring payment authorization is not active. Please update your payment method to continue."
      )
    end

    def create_charge_intent(chargeable, off_session: true)
      with_charge_processor_error_handler do
        amount_cents = total_transaction_cents
        amount_for_gumroad_cents = total_transaction_amount_for_gumroad_cents
        description = "You bought #{link.long_url}!"
        mandate_options = mandate_options_for_stripe
        mark_indian_card_mandate_registration! if mandate_options.present?

        # Renewals and preorder releases rebill a saved card whose e-mandate (Indian cards)
        # was registered at the original purchase, so a missing mandate on those charges is
        # an anomaly worth reporting/failing on. First-time checkout charges can also run
        # off-session (multi-seller carts) but must not be treated that way.
        mandate_expected = is_a_saved_card_rebill?
        validate_indian_card_mandate_for_rebill!(chargeable) if mandate_expected

        # Delayed product charges reuse the buyer-currency price fixed at checkout.
        #
        # Empty hash means no valid fixing applies, so the charge keeps its canonical behavior.
        presentment_args = later_charge_presentment_processor_args(off_session:)
        # The RBI e-mandate cap is registered in US dollars, but Stripe reads mandate_options
        # amounts in the mandate's own currency and the mandate inherits the intent's currency.
        # An unconverted cap on a presentment charge registers as (say) ₹10.00 instead of $10.00
        # and every subsequent renewal is declined off-session. Same conversion the checkout lane
        # applies in Charge::CreateService#mandate_options_in_charge_currency.
        mandate_options = mandate_options_in_charge_currency(mandate_options, presentment_args, amount_cents)

        charge_intent = ChargeProcessor.create_payment_intent_or_charge!(self.merchant_account,
                                                                         chargeable,
                                                                         amount_cents,
                                                                         amount_for_gumroad_cents,
                                                                         external_id,
                                                                         description,
                                                                         statement_description:,
                                                                         transfer_group: id,
                                                                         off_session:,
                                                                         setup_future_charges:,
                                                                         mandate_options:,
                                                                         mandate_expected:,
                                                                         seller:,
                                                                         ask_buyer_when_bank_requires: ask_buyer_when_bank_requires == true,
                                                                         **presentment_args)

        if charge_intent.id.present?
          if processor_payment_intent.present?
            processor_payment_intent.update!(intent_id: charge_intent.id)
          else
            create_processor_payment_intent!(intent_id: charge_intent.id)
          end
        end
        save!
        if credit_card&.requires_mandate? && mandate_options.present?
          # New on-session mandate terms live on this PaymentIntent. Clear this account's
          # prior SI so renewals do not keep preferring an inactive authorization.
          credit_card.update!(
            json_data: credit_card.json_data_without_setup_intent_for(merchant_account)
                                   .merge("stripe_payment_intent_id" => charge_intent.id)
          )
        end

        charge_intent
      end
    end

    def with_charge_processor_error_handler
      yield
    rescue ChargeProcessorInvalidRequestError => e
      # The processor rejected our request as malformed — a deterministic failure on our side,
      # not an outage. Record it under its own code so a code regression shows up in monitoring
      # instead of hiding inside Stripe-outage noise. Retry behavior is unchanged. A named cause
      # (e.g. PayPal COMPLIANCE_VIOLATION) gets its own code and buyer message.
      logger.error "Charge processor error: #{e.message} in purchase: #{external_id}"
      self.error_code = PurchaseErrorCode.for_processor_error(e.processor_error_code)
      errors.add :base, PurchaseErrorCode.buyer_facing_message(error_code, e.processor_error_code)
      self.stripe_error_code = e.processor_error_code if stripe_error_code.blank?
      nil
    rescue ChargeProcessorUnavailableError => e
      logger.error "Charge processor error: #{e.message} in purchase: #{external_id}"
      errors.add :base, "There is a temporary problem, please try again (your card was not charged)."
      self.error_code = charge_processor_unavailable_error
      nil
    rescue ChargeProcessorPayeeAccountRestrictedError => e
      logger.error "Charge processor error: #{e.message} in purchase: #{external_id}"
      errors.add :base, "There is a problem with creator's PayPal account, please try again later (your card was not charged)."
      self.stripe_error_code = PurchaseErrorCode::PAYPAL_MERCHANT_ACCOUNT_RESTRICTED
      nil
    rescue ChargeProcessorPayerCancelledBillingAgreementError => e
      logger.error "Error while creating charge: #{e.message} in purchase: #{external_id}"
      errors.add :base, "Customer has cancelled the billing agreement on PayPal."
      self.stripe_error_code = PurchaseErrorCode::PAYPAL_PAYER_CANCELLED_BILLING_AGREEMENT
      nil
    rescue ChargeProcessorPaymentDeclinedByPayerAccountError => e
      logger.error "Error while creating charge: #{e.message} in purchase: #{external_id}"
      errors.add :base, "Customer PayPal account has declined the payment."
      self.stripe_error_code = PurchaseErrorCode::PAYPAL_PAYER_ACCOUNT_DECLINED_PAYMENT
      nil
    rescue ChargeProcessorUnsupportedPaymentTypeError => e
      logger.info "Charge processor error: Unsupported PayPal payment method selected"
      errors.add :base, "We weren't able to charge your PayPal account. Please select another method of payment."
      self.stripe_error_code = e.error_code
      self.stripe_transaction_id = e.charge_id
      nil
    rescue ChargeProcessorUnsupportedPaymentAccountError => e
      logger.info "Charge processor error: PayPal account used is not supported"
      errors.add :base, "Your PayPal account cannot be charged. Please select another method of payment."
      self.stripe_error_code = e.error_code
      self.stripe_transaction_id = e.charge_id
      nil
    rescue ChargeProcessorCardError => e
      self.stripe_error_code = e.error_code
      self.stripe_transaction_id = e.charge_id
      self.was_zipcode_check_performed = true if e.error_code == "incorrect_zip"
      logger.info "Charge processor error: #{e.message} in purchase: #{external_id}"
      errors.add :base, PurchaseErrorCode.customer_error_message(e.message)
      nil
    rescue ChargeProcessorErrorRateLimit => e
      logger.error "Charge processor error: #{e.message} in purchase: #{external_id}"
      errors.add :base, "There is a temporary problem, please try again (your card was not charged)."
      self.error_code = charge_processor_unavailable_error
      raise e
    rescue ChargeProcessorErrorGeneric => e
      logger.error "Charge processor error: #{e.message} in purchase: #{external_id}"
      errors.add :base, "There is a temporary problem, please try again (your card was not charged)."
      self.stripe_error_code = e.error_code
      nil
    end

    # Private: Returns true if a custom file receipt should be sent for this
    # purchase, false otherwise.
    #
    # if it's a gift sender purchase, then there's no url_redirect for this
    # purchase and we should just send a normal receipt without a link.
    def needs_custom_file_receipt
      link.customize_file_per_purchase? && !is_gift_sender_purchase
    end

    # Private: Loads the chargeable object that should be used for charging this purchase. This may be the chargeable
    # object created when an external party created the purchase (self.chargeable) or it may created here
    # if the purchase is being made on a logged in user's (self.purchaser) credit card or a credit card has been
    # predefined (e.g. in the preorder flow this happens).
    # In case the purchase is a subscription it should charge the subscription.credit_card, in case it is present
    #
    # If a card parameter error has been give to the purchase, it will be handled here during the loading process since
    # no card data has been provided and the error is the explanation for why that is the case.
    #
    # Returns: The final chargeable that should be used for charging. May be the same object passed in or different.
    # If there is no chargeable available nil will be returned.
    def load_chargeable_for_charging
      if card_data_handling_error.present?
        logger.error %(Card params error in purchase: #{external_id} -
                       #{card_data_handling_error.error_message} #{card_data_handling_error.card_error_code})
        if card_data_handling_error.is_card_error?
          self.stripe_error_code = card_data_handling_error.card_error_code
          errors.add :base, PurchaseErrorCode.customer_error_message(card_data_handling_error.error_message)
        else
          self.error_code = charge_processor_unavailable_error
          errors.add :base, "There is a temporary problem, please try again (your card was not charged)."
        end
        return nil
      end

      if chargeable.present?
        prepare_merchant_account(chargeable.charge_processor_id)
        return chargeable
      elsif subscription.present? && subscription.credit_card.present?
        self.credit_card = subscription.credit_card
      elsif purchaser_card_supported?
        self.credit_card = purchaser.credit_card
      end

      if credit_card.present?
        # set the card data handling mode to nothing since we're not handling card data if we're using a pre-existing saved card
        self.card_data_handling_mode = nil
        self.charge_processor_id ||= credit_card.charge_processor_id
        prepare_merchant_account(credit_card.charge_processor_id)
        return credit_card.to_chargeable(merchant_account:)
      end

      logger.error "No credit card information provided in purchase: #{external_id}."
      self.error_code = PurchaseErrorCode::CREDIT_CARD_NOT_PROVIDED
      errors.add :base, PurchaseErrorCode.customer_error_message
      nil
    end

    def validate_chargeable_for_charging(chargeable)
      raise "A chargeable backed by multiple charge processors was provided in purchase: #{external_id}." if chargeable.charge_processor_ids.length != 1
    end

    def price_not_too_high
      return if self.price_cents.nil? || self.price_cents <= StripeChargeProcessor::MAX_CHARGE_USD_CENTS

      self.error_code = PurchaseErrorCode::PRICE_TOO_HIGH
      errors.add(:base, "Sorry, we limit purchases to $999,999.99.")
    end

    def price_not_too_low
      return if errors.present?
      return if is_bundle_product_purchase?

      min_price = link.currency["min_price"]
      formatted_min_price = formatted_price(link.price_currency_type, min_price)

      # normal purchases of customizable_price products cannot be less than minimum for currency, unless they're 0.
      if customizable_price? && displayed_price_cents < min_price && self.price_cents != 0
        self.error_code = PurchaseErrorCode::CONTRIBUTION_TOO_LOW
        errors.add(:base, "The amount must be at least #{formatted_min_price}.")
        return
      end

      return if displayed_price_cents >= minimum_paid_price_cents

      self.error_code = PurchaseErrorCode::PRICE_CENTS_TOO_LOW
      errors.add(:base, "Please enter an amount greater than or equal to the minimum.")
    end

    # Private: validator that guarantees that the right transaction information is present for paid purchases.
    def financial_transaction_validation
      return if self.price_cents.to_i > 0 &&
                stripe_transaction_id.present? &&
                merchant_account.present? &&
                (stripe_fingerprint.present? || paypal_order_id) &&
                charge_processor_id.present?

      return if (self.price_cents == 0 || self.price_cents.nil?) &&
                stripe_transaction_id.blank? &&
                stripe_fingerprint.blank? &&
                charge_processor_id.nil? &&
                self.merchant_account.nil?

      errors.add(:base, "We couldn't charge your card. Try again or use a different card.")
    end

    def zip_code_from_geoip
      self.zip_code ||= geo_info.try(:postal_code)
    end

    def create_sales_tax_info!
      return if purchase_sales_tax_info

      purchase_sales_tax_info = PurchaseSalesTaxInfo.new
      purchase_sales_tax_info.ip_address = ip_address
      purchase_sales_tax_info.postal_code = zip_code
      purchase_sales_tax_info.state_code = state

      purchase_sales_tax_info.country_code = Compliance::Countries.find_by_name(country)&.alpha2
      purchase_sales_tax_info.ip_country_code = Compliance::Countries.find_by_name(ip_country)&.alpha2
      purchase_sales_tax_info.elected_country_code = sales_tax_country_code_election
      purchase_sales_tax_info.business_vat_id = business_vat_id if RegionalVatIdValidationService.new(business_vat_id, country_code: purchase_sales_tax_info.country_code, state_code: purchase_sales_tax_info.state_code).process

      self.purchase_sales_tax_info = purchase_sales_tax_info
      self.purchase_sales_tax_info.save!

      subscription&.update_business_vat_id!(purchase_sales_tax_info.business_vat_id) if purchase_sales_tax_info.business_vat_id.present?
    end

    def charge_discover_fee?
      return false unless link.recommendable? || (not_is_original_subscription_purchase? && original_purchase&.was_discover_fee_charged?)
      was_product_recommended? && !RecommendationType.is_free_recommendation_type?(recommended_by)
    end
    public :charge_discover_fee?

    # Calculates the fees we charge based on price_cents
    #
    # This is called multiple times from process!.
    # This function should only set fee_cents and not change any other state.
    def calculate_fees
      return unless self.price_cents

      if price_cents == 0 || merchant_account&.is_a_brazilian_stripe_connect_account?
        self.fee_cents = 0
        return
      end

      fee_per_thousand = calculate_gumroad_fee_per_thousand

      if charge_discover_fee?
        discover_fee_per_thousand = calculate_additional_discover_fee_per_thousand
        if discover_fee_per_thousand > 0
          fee_per_thousand += discover_fee_per_thousand
          self.was_discover_fee_charged = true
        end
      end

      variable_fee_cents = (price_cents * fee_per_thousand / 1000.0).round

      fixed_processor_fee_cents = charge_processor_fee? ? PROCESSOR_FIXED_FEE_CENTS : 0
      fixed_fee_cents = if is_recurring_subscription_charge
        if subscription.mor_fee_applicable?
          was_discover_fee_charged? ? 0 : GUMROAD_FIXED_FEE_CENTS + fixed_processor_fee_cents
        else
          fixed_processor_fee_cents
        end
      else
        was_discover_fee_charged? ? 0 : GUMROAD_FIXED_FEE_CENTS + fixed_processor_fee_cents
      end

      self.fee_cents = variable_fee_cents + fixed_fee_cents
      # Without its tax, a price near $1 does not cover the fee. A seller must not pay to make a sale.
      if tax_in_listed_price_cents.positive?
        self.fee_cents = [fee_cents, [price_cents - LOWEST_PRICE_PAYMENT_CENTS, 0].max].min
      end
      self.fee_cents += lulu_cost_cents
      self.affiliate_credit_cents = determine_affiliate_balance_cents
    end

    def calculate_additional_discover_fee_per_thousand
      if is_recurring_subscription_charge || is_updated_original_subscription_purchase
        subscription.original_purchase.discover_fee_per_thousand - (custom_fee_per_thousand.presence || GUMROAD_DISCOVER_EXTRA_FEE_PER_THOUSAND) - (subscription.mor_fee_applicable? && charged_using_gumroad_merchant_account? ? PROCESSOR_FEE_PER_THOUSAND : 0)
      elsif is_preorder_charge?
        preorder.authorization_purchase.discover_fee_per_thousand - (custom_fee_per_thousand.presence || GUMROAD_DISCOVER_EXTRA_FEE_PER_THOUSAND) - PROCESSOR_FEE_PER_THOUSAND
      else
        GUMROAD_DISCOVER_FEE_PER_THOUSAND - (custom_fee_per_thousand.presence || GUMROAD_DISCOVER_EXTRA_FEE_PER_THOUSAND) - (charge_processor_fee? ? PROCESSOR_FEE_PER_THOUSAND : 0)
      end
    end

    def calculate_gumroad_fee_per_thousand
      calculate_custom_fee_per_thousand
      (custom_fee_per_thousand.presence || gumroad_flat_fee_per_thousand) +
        (charge_processor_fee? ? PROCESSOR_FEE_PER_THOUSAND : 0) +
        pix_iof_fee_per_thousand
    end

    # Copies that Lulu prints can only be paid to our account. Counting on that before the account is known refuses a
    # price that is too low while the buyer still has the cart.
    def charge_processor_fee?
      charged_using_gumroad_merchant_account? || lulu_copies.present?
    end

    # The Brazilian IOF tax Gumroad absorbs on the buyer's behalf and recovers from the seller
    # (see PIX_IOF_FEE_PER_THOUSAND). Keyed on card_type because that is where the purchase records
    # which payment method it is being paid with — set from the buyer's Payment Element selection at
    # intent-prepare time, before fees are computed, and re-confirmed from Stripe's own
    # payment_method_details once the charge exists. Only Pix carries it; every other method reads 0.
    #
    # Gated on the charge riding Gumroad's own Stripe account, for the same reason
    # PROCESSOR_FEE_PER_THOUSAND above is: we can only recover a cost we actually paid. On a direct
    # charge the money never touches a Gumroad account — Stripe settles into the seller's own
    # account and deducts the IOF from that balance itself — so the seller has already absorbed it.
    # Adding it to fee_cents there would bill them for the same tax a second time.
    def pix_iof_fee_per_thousand
      return 0 unless card_type == CardType::PIX
      return 0 unless charged_using_gumroad_merchant_account?

      PIX_IOF_FEE_PER_THOUSAND
    end

    def calculate_custom_fee_per_thousand
      return if custom_fee_per_thousand.present?
      return if charge_discover_fee?

      if is_recurring_subscription_charge || is_updated_original_subscription_purchase
        original_purchase = subscription.original_purchase
        fee = original_purchase&.custom_fee_per_thousand.presence || seller.custom_fee_per_thousand
        self.custom_fee_per_thousand = fee if fee.present?
      elsif is_preorder_charge?
        self.custom_fee_per_thousand = preorder.authorization_purchase.custom_fee_per_thousand if preorder.authorization_purchase.custom_fee_per_thousand.present?
      elsif seller.custom_fee_per_thousand.present?
        self.custom_fee_per_thousand = seller.custom_fee_per_thousand
      end
    end

    def gumroad_flat_fee_per_thousand
      return 0 if seller.waive_gumroad_fee_on_new_sales? && subscription.blank? && !is_preorder_charge?
      # Discover keeps its full 30%: the 5% volume rate applies to direct sales only,
      # so don't let it lower the base under the discover surcharge.
      return User::HIGH_VOLUME_FEE_PER_THOUSAND if seller.high_volume_seller_fee? && !charge_discover_fee?

      GUMROAD_FLAT_FEE_PER_THOUSAND
    end

    def vat_exempt_territory_location
      vat_exempt_territory? ? { vat_exempt_territory: true } : {}
    end

    def calculate_taxes
      return unless self.price_cents
      return if price_cents == 0
      return unless tax_location_valid?
      return if seller.has_brazilian_stripe_connect_account?

      customer_country = country_or_ip_country
      country_code = Compliance::Countries.find_by_name(customer_country)&.alpha2

      in_eu_country = Compliance::Countries::EU_VAT_APPLICABLE_COUNTRY_CODES.include?(country_code)
      in_australia = customer_country == Compliance::Countries::AUS.common_name
      in_singapore = customer_country == Compliance::Countries::SGP.common_name
      in_norway = customer_country == Compliance::Countries::NOR.common_name
      in_other_taxable_country = (Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_ALL_PRODUCTS).include?(country_code)
      in_other_taxable_country ||= (Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS).include?(country_code) && (!ships_physical_good? || link.is_bundle?)
      # Will return zip from shipping information if available before guessing from IP.
      # Shipping info is saved in Purchase during its creation the in the Purchases controller
      # See best_guess_zip for more detail on parsing / guessing zip
      postal_code = best_guess_zip

      calculator = SalesTaxCalculator.new(product: link,
                                          price_cents:,
                                          shipping_cents: shipping_cents.to_i,
                                          quantity:,
                                          buyer_location: { postal_code:, country: country_code, state:, ip_address:, **vat_exempt_territory_location },
                                          buyer_vat_id: business_vat_id,
                                          from_discover: was_product_recommended,
                                          tax_inclusive: was_priced_tax_inclusive?,
                                          printed_edition: printed_edition?)

      return unless in_eu_country || in_australia || in_singapore || in_norway || (in_other_taxable_country && Feature.active?("collect_tax_#{country_code.downcase}")) || calculator.is_us_taxable_state || calculator.is_ca_taxable

      tax_calculation = calculator.calculate

      if tax_calculation.zip_tax_rate.present?
        self.zip_tax_rate = tax_calculation.zip_tax_rate

        if tax_calculation.zip_tax_rate.is_seller_responsible
          self.tax_cents = tax_calculation.tax_cents
        else
          self.gumroad_tax_cents = tax_calculation.tax_cents
        end
      elsif tax_calculation.used_taxjar

        if tax_calculation.gumroad_is_mpf
          self.gumroad_tax_cents = tax_calculation.tax_cents
        else
          self.tax_cents = tax_calculation.tax_cents
        end

        if tax_calculation.taxjar_info.present?
          (purchase_taxjar_info || build_purchase_taxjar_info).tap do |info|
            info.combined_tax_rate = tax_calculation.taxjar_info[:combined_tax_rate]
            info.state_tax_rate = tax_calculation.taxjar_info[:state_tax_rate]
            info.county_tax_rate = tax_calculation.taxjar_info[:county_tax_rate]
            info.city_tax_rate = tax_calculation.taxjar_info[:city_tax_rate]
            info.gst_tax_rate = tax_calculation.taxjar_info[:gst_tax_rate]
            info.pst_tax_rate = tax_calculation.taxjar_info[:pst_tax_rate]
            info.qst_tax_rate = tax_calculation.taxjar_info[:qst_tax_rate]
            info.jurisdiction_state = tax_calculation.taxjar_info[:jurisdiction_state]
            info.jurisdiction_county = tax_calculation.taxjar_info[:jurisdiction_county]
            info.jurisdiction_city = tax_calculation.taxjar_info[:jurisdiction_city]
            info.save!
          end
        end
      end

      if was_priced_tax_inclusive?
        self.price_cents = tax_calculation.price_cents
        if tax_calculation.removed_tax_cents.positive?
          self.business_tax_removed_cents = tax_calculation.removed_tax_cents
          self.business_tax_removed_rate = tax_calculation.removed_tax_rate.to_s
        end
        # The tax comes out of the price first and out of the tip only when the price cannot hold it.
        tip.value_usd_cents = [tip.value_usd_cents, price_cents].min if tip.present?
      end

      self.was_purchase_taxable = gumroad_tax_cents > 0 || tax_cents > 0
      self.was_tax_excluded_from_price = !was_priced_tax_inclusive?
    end

    def priced_tax_inclusive?
      country_code = Compliance::Countries.find_by_name(country_or_ip_country)&.alpha2
      first_sale = first_sale_of_later_charge
      return TaxInclusivePricing.applies_to?(seller:, country_code:) if first_sale.nil?

      promised = tax_inclusive_pricing_at_restart
      promised = first_sale.was_priced_tax_inclusive? if promised.nil?
      promised && Compliance::Countries.listed_price_includes_tax?(country_code)
    end

    # The sale that set the terms of this charge, when this is not a new sale.
    def first_sale_of_later_charge
      if is_commission_completion_purchase?
        commission.deposit_purchase
      elsif is_preorder_charge?
        preorder.authorization_purchase
      elsif is_recurring_subscription_charge || is_updated_original_subscription_purchase
        subscription&.original_purchase
      end
    end

    def calculate_shipping(locked_rate: nil)
      return unless ships_physical_good?
      return if country.blank?

      self.shipping_cents = if later_installment_of_printed_edition?
        0
      elsif is_recurring_subscription_charge
        subscription.original_purchase.shipping_cents
      elsif is_preorder_charge?
        preorder.authorization_purchase.shipping_cents
      else
        link.shipping_cents_to(shipping_country_code, quantity:, printed_edition: printed_edition?, rate: locked_rate, versions: variant_attributes, zip_code:)
      end
    end

    # Each renewal of a physical subscription ships again. An installment plan pays for one copy, so its
    # shipping belongs to the first payment.
    def later_installment_of_printed_edition?
      printed_edition? && is_installment_payment? && is_recurring_subscription_charge
    end

    def shipping_country_code
      Compliance::Countries.find_by_name(country)&.alpha2
    end

    def validate_shipping
      return unless ships_physical_good?
      return if country.blank?
      # The copy went out with the first payment, so where the seller ships today no longer matters.
      return if later_installment_of_printed_edition?

      country_code = shipping_country_code
      new_sale = !does_not_count_towards_max_purchases
      if Compliance::Countries.blocked_location?(alpha2: country_code, subdivision_code: state)
        self.error_code = PurchaseErrorCode::BLOCKED_SHIPPING_COUNTRY
        errors.add :base, "The creator cannot ship the product to the country you have selected."
      elsif !Product::Shipping.supported_country?(country_code) && new_sale
        # Only new sales are held to the supported countries. Follow-on charges for a sale already
        # made (renewals, preorder charges, plan changes, later installments, commission
        # completions, gift receivers) keep shipping where the original sale was made.
        self.error_code = PurchaseErrorCode::NO_SHIPPING_COUNTRY_CONFIGURED
        errors.add :base, "#{printed_edition? ? "Printed editions" : "Physical products"} on Gumroad can only ship to the United States, Canada, and the United Kingdom."
      elsif new_sale && printed_edition? && (setup_error = link.lulu_setup_error(versions: variant_attributes))
        self.error_code, message = setup_error
        errors.add :base, message
      elsif !link.ships_to?(country_code, printed_edition: printed_edition?, versions: variant_attributes, new_sale:)
        self.error_code = PurchaseErrorCode::NO_SHIPPING_COUNTRY_CONFIGURED
        errors.add :base, "The creator cannot ship the product to the country you have selected."
      elsif new_sale && printed_edition?
        error = link.lulu_shipping_error(country_code, versions: variant_attributes, quantity:, zip_code:)
        if error
          self.error_code, message = error
          errors.add :base, message
        end
      end
    end

    def validate_quantity
      return if quantity > 0

      self.error_code = PurchaseErrorCode::INVALID_QUANTITY
      errors.add :base, "Sorry, you've selected an invalid quantity."
    end

    # Sanctions screening for every purchase, not just physical ones. Before this, a digital product
    # was only protected by the buy button being hidden at render time (`Link#compliance_blocked`),
    # which a buyer reaching /checkout directly — or whose page was rendered from a different IP —
    # never sees. Physical products keep failing in `validate_shipping` with their own error code, so
    # we return early when it already objected. This also runs on subscription renewals, which is
    # deliberate: continuing to bill an existing subscriber in a sanctioned jurisdiction is the same
    # prohibited transaction as the first charge.
    def validate_sanctioned_location
      return if errors.present?
      return if is_test_purchase?

      return unless sanctioned_location_signals.any? do |alpha2, subdivision_code|
        Compliance::Countries.blocked_location?(alpha2:, subdivision_code:)
      end

      self.error_code = PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
      errors.add :base, "Sorry, this item is not available in your location."
    end

    # [alpha2, subdivision] pairs we know about the buyer at create time. `card_country` is not here
    # because it is only populated once the charge comes back, which is after this callback.
    # `ip_country`/`ip_state` are only filled in by `Order::CreateService`, so we geolocate
    # `ip_address` ourselves as well rather than trusting one caller to have done it.
    #
    # A renewal's IP fields were copied off the original purchase by `Subscription#build_purchase`
    # and describe where the buyer was when they subscribed, so they are excluded: screening them
    # would keep rejecting a subscriber who has since moved out of a sanctioned jurisdiction, with
    # no way for them to correct it. The declared address is still screened — the subscriber can
    # update it from Manage subscription, so it is the signal we maintain.
    def sanctioned_location_signals
      signals = [[Compliance::Countries.find_by_name(country)&.alpha2, state]]
      unless ip_location_inherited
        signals << [Compliance::Countries.find_by_name(ip_country)&.alpha2, ip_state]
        signals << [geo_info&.country_code, geo_info&.region_name]
      end
      signals.reject { |alpha2, _subdivision| alpha2.blank? }
    end

    def validate_offer_code
      return if errors.present?
      return reject_existing_customer_offer_code if @offer_code_invalid_for_buyer
      # accept the offer code that was used when the buyer preordered/subscribed
      return if is_preorder_charge? || is_recurring_subscription_charge || is_gift_receiver_purchase || (is_installment_payment && !is_original_subscription_purchase)
      return reject_returning_customer_offer_code if returning_customer_for_new_customer_offer_code?
      return if discount_code.blank?

      if offer_code.nil?
        self.error_code = PurchaseErrorCode::OFFER_CODE_INVALID
        errors.add :base, "Sorry, the discount code you wish to use is invalid."
        return
      end

      if offer_code.inactive?
        self.error_code = PurchaseErrorCode::OFFER_CODE_INACTIVE
        errors.add :base, "Sorry, the discount code you wish to use is inactive."
        return
      end

      unless (offer_code_cart_quantity || quantity) >= (offer_code.minimum_quantity || 0)
        self.error_code = PurchaseErrorCode::OFFER_CODE_INSUFFICIENT_QUANTITY
        errors.add :base, "Sorry, the discount code you wish to use has an unmet minimum quantity."
        return
      end

      unless offer_code.applicable_to_variants?(link, variant_attributes)
        self.error_code = PurchaseErrorCode::OFFER_CODE_INVALID
        errors.add :base, "This code does not apply to the selected option."
        return
      end

      return if offer_code_usage_available?(offer_code)

      add_offer_code_usage_error(offer_code)

      true
    end

    def reservable_offer_code_available?(reservable_offer_code)
      return false if errors.present?
      return true if offer_code_usage_available?(reservable_offer_code, lock: true)

      add_offer_code_usage_error(reservable_offer_code, lock: true)
      false
    end

    def offer_code_usage_available?(offer_code, lock: false)
      return true if offer_code.max_purchase_count.nil?

      units = offer_code_applied_once_per_cart?(offer_code) ? 1 : quantity
      offer_code_quantity_left(offer_code, lock:) >= units
    end

    def offer_code_applied_once_per_cart?(offer_code)
      discount = purchase_offer_code_discount
      discount.present? ? discount.once_per_cart? && !discount.offer_code_is_percent : offer_code.is_cents? && offer_code.once_per_cart?
    end

    def offer_code_quantity_left(offer_code, lock: false)
      allocation_ids = [purchase_offer_code_discount&.once_per_cart_allocation_id].compact if offer_code_applied_once_per_cart?(offer_code)
      offer_code.quantity_left(
        excluding_purchase: self,
        excluding_once_per_cart_allocation_ids: allocation_ids,
        lock:
      )
    end

    def add_offer_code_usage_error(offer_code, lock: false)
      if offer_code_quantity_left(offer_code, lock:).positive?
        self.error_code = PurchaseErrorCode::EXCEEDING_OFFER_CODE_QUANTITY
        errors.add :base, "Sorry, the discount code you are using is invalid for the quantity you have selected."
      else
        self.error_code = PurchaseErrorCode::OFFER_CODE_SOLD_OUT
        errors.add :base, "Sorry, the discount code you wish to use has reached its usage limit."
      end
    end

    def reject_existing_customer_offer_code
      self.error_code = PurchaseErrorCode::OFFER_CODE_INVALID
      if @offer_code_invalid_for_gift
        errors.add(:base, "Sorry, this discount code is for existing customers and can't be used on a gift.")
      else
        errors.add(:base, "Sorry, this discount code is only for existing customers.")
      end
    end

    # The checkout email decides even when it differs from the signed-in account: a buyer who
    # already bought under that email is not new to the store.
    def returning_customer_for_new_customer_offer_code?
      new_customer_code = purchase_offer_code_discount&.offer_code || offer_code
      return false unless new_customer_code&.new_customers_only?
      return false if is_commission_completion_purchase?
      # A plan change re-prices the subscription the code was first redeemed on.
      return false if is_updated_original_subscription_purchase && subscription.present? &&
        subscription.purchases.where(offer_code_id: new_customer_code.id).where.not(id:).exists?

      buyer = offer_code_buyer
      new_customer_code.returning_customer?(
        purchaser_ids: [buyer&.id, purchaser_id],
        emails: [email, buyer&.email],
        excluding_purchase: self
      )
    end

    def reject_returning_customer_offer_code
      self.error_code = PurchaseErrorCode::OFFER_CODE_INVALID
      # Says which identity matched rather than that the person bought before: a shared or reused email matches too.
      errors.add(:base, "This code is only for new customers of this store. The account or email used for this order has a previous purchase.")
      @new_customer_offer_code_refused = true
      # Like the existing-customer rejection: the failed row records no discount it was refused.
      self.offer_code = nil
      self.purchase_offer_code_discount = nil
    end

    def validate_subscription
      return unless is_recurring_subscription_charge
      return if subscription.alive?
      # Only the buyer's restart charge can run before the membership becomes active.
      return if is_membership_restart && previous_original_purchase_id.present?

      self.error_code = PurchaseErrorCode::SUBSCRIPTION_INACTIVE
      errors.add :base, "This subscription has been canceled."
    end

    def perceived_price_cents_matches_price_cents
      return if errors.present?
      return if perceived_price_cents.nil?
      return if is_upgrade_purchase?
      return if is_commission_completion_purchase?
      return if is_applying_plan_change
      return if perceived_price_equals_link_price?
      return if customizable_price_that_has_not_changed?

      self.error_code = PurchaseErrorCode::PERCEIVED_PRICE_CENTS_NOT_MATCHING
      # This message is shown to buyers verbatim (checkout surfaces errors via
      # errors.full_messages), so it must live on :base — attaching it to an attribute
      # would prepend "Price cents" to the buyer-facing alert.
      errors.add(:base, "The price just changed! Refresh the page for the updated price.")
      true
    end

    def determine_customized_price_cents
      customizable_price? ? perceived_price_cents : nil
    end

    def calculate_installment_payment_price_cents(total_price_cents)
      return unless is_installment_payment

      nth_installment = subscription&.purchases&.successful&.count || 0
      installment_payments = fetch_installment_payments_from_snapshot_or_plan(total_price_cents)
      installment_payments[nth_installment] || installment_payments.last
    end

    def calculate_price_range_cents
      return unless price_range

      clean = price_range.to_s

      unless link.single_unit_currency?
        clean = clean.gsub(/[^-0-9.,]/, "") # allow commas for now
        if clean.rindex(/,/).present? && clean.rindex(/,/) >= clean.length - 3 # euro style!
          clean = clean.delete(".") # remove euro 1000^x delimiters
          clean = clean.tr(",", ".")             # replace euro comma with decimal
        end
      end
      clean = clean.gsub(/[^-0-9.]/, "")         # remove commas

      string_to_price_cents(link.price_currency_type.to_sym, clean)
    end

    def perceived_price_equals_link_price?
      [minimum_paid_price_cents, minimum_paid_price_cents - 1].include?(perceived_price_cents.to_i)
    end

    def customizable_price_that_has_not_changed?
      customizable_price? && perceived_price_cents.to_i >= minimum_paid_price_cents
    end

    def sold_out
      # Allow recurring billing and pre-order charges even after the product is sold out.
      return if does_not_count_towards_max_purchases
      return if link.max_purchase_count.nil?
      sales_count = link.sales_count_for_inventory.to_i
      return if (sales_count + quantity) <= link.max_purchase_count

      if sales_count == link.max_purchase_count
        self.error_code = PurchaseErrorCode::PRODUCT_SOLD_OUT
        errors.add :base, "Sold out, please go back and pick another option."
      else
        self.error_code = PurchaseErrorCode::EXCEEDING_PRODUCT_QUANTITY
        errors.add :base, "You have chosen a quantity that exceeds what is available."
      end
    end

    def variants_available
      closed_variants = closed_new_variants
      return reject_closed_variants(closed_variants) if closed_variants.any?
      return if does_not_count_towards_max_purchases
      return if link.variant_categories_alive.empty?
      new_variants_available = new_variants.empty? || new_variants.map(&:available?).reduce { |a, e| a && e }

      return if new_variants_available && variants_available_for_quantity?

      if !new_variants_available
        self.error_code = PurchaseErrorCode::VARIANT_SOLD_OUT
        errors.add :base, "Sold out, please go back and pick another option."
      else
        self.error_code = PurchaseErrorCode::EXCEEDING_VARIANT_QUANTITY
        errors.add :base, "You have chosen a quantity that exceeds what is available."
      end
    end

    # Unlike the inventory checks, a plan change onto a closed tier is rejected, so
    # is_updated_original_subscription_purchase is not exempt. new_variants leaves out
    # a stored current tier. Older memberships stored none and are on the default tier
    # (Purchase#tiers). A scheduled plan change being applied was accepted before the close.
    def closed_new_variants
      return [] if is_recurring_subscription_charge || is_additional_contribution || is_preorder_charge? ||
                   is_gift_receiver_purchase || is_commission_completion_purchase || is_applying_plan_change ||
                   (is_installment_payment && !is_original_subscription_purchase)

      candidates = new_variants
      if is_updated_original_subscription_purchase && link.is_tiered_membership? && original_variant_attributes.blank?
        candidates -= [link.default_tier]
      end
      candidates.select(&:closed_to_new_buyers?)
    end

    def reject_closed_variants(variants)
      Rails.logger.info("[Purchase] new purchase rejected reason=tier_closed_to_new_purchases product_id=#{link.external_id} variant_ids=#{variants.map(&:external_id).join(",")}")
      self.error_code = PurchaseErrorCode::VARIANT_SOLD_OUT
      errors.add :base, "Sold out, please go back and pick another option."
    end

    def variants_available_for_quantity?
      new_variants.map(&:quantity_left).each do |quantity_left|
        return false if quantity_left && quantity_left < quantity
      end

      true
    end

    def new_variants
      original_variant_attributes.present? ? variant_attributes - original_variant_attributes : variant_attributes
    end

    def variants_satisfied
      return if is_preorder_charge?
      return if is_commission_completion_purchase?
      return if is_recurring_subscription_charge
      return if link.native_type == Link::NATIVE_TYPE_COFFEE

      # A scheduled switch only needs to cover the categories the member bought.
      if is_applying_plan_change && link.is_legacy_subscription? && !link.skus_enabled && !original_variant_attributes.nil?
        return if variant_attributes.map(&:variant_category_id).tally == original_variant_attributes.map(&:variant_category_id).tally
      end

      if link.skus_enabled
        return if variant_attributes.length == 1 && link.skus.alive.where(id: variant_attributes.first.id).exists?
        return if variant_attributes.empty? && link.skus.alive.empty?
      else
        return if (link.variant_categories_alive.map(&:id) & variant_attributes.map(&:variant_category_id)).count == link.variant_categories_alive.count
      end

      self.error_code = PurchaseErrorCode::MISSING_VARIANTS
      errors.add :base, "The product's variants have changed, please refresh the page!"
    end

    def product_is_sellable
      return if is_recurring_subscription_charge || is_preorder_charge? || is_test_purchase? || is_updated_original_subscription_purchase || is_commission_completion_purchase
      return unless seller.suspended? || !link.alive?

      self.error_code = PurchaseErrorCode::NOT_FOR_SALE
      errors.add :base, "This product is not currently for sale."
    end

    def product_is_not_blocked
      return if price_cents.zero?
      return if Feature.inactive?(:block_purchases_on_product)
      return if PlatformBlock.product.active.find_by(object_value: link_id).blank?

      self.error_code = PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT
      errors.add :base, "Your card was not charged."
    end

    def validate_purchase_type
      if is_rental && link.buy_only?
        self.error_code = PurchaseErrorCode::NOT_FOR_RENT
        errors.add :base, "This product cannot be rented."
      elsif !is_rental && link.rent_only?
        self.error_code = PurchaseErrorCode::ONLY_FOR_RENT
        errors.add :base, "This product can only be rented."
      end
    end

    def not_double_charged
      return if is_bundle_product_purchase
      return if is_automatic_charge
      return if is_gift_receiver_purchase
      return if is_updated_original_subscription_purchase
      return if is_commission_completion_purchase
      return if link.allow_double_charges

      cancel_parallel_charge_intents

      limiting_purchase_states = [
        is_preorder_authorization ? "preorder_authorization_successful" : "successful",
        "in_progress"
      ]

      # Upgrades keep the short window: the subscription updater fires that same-link charge on
      # purpose. Everything else gets the confirmation window, because resubmitting after a
      # checkout error means reading the banner first — minutes, not seconds.
      last_allowed_purchase_at = if is_upgrade_purchase?
        10.seconds.ago
      elsif ships_physical_good? || link.quantity_enabled || link.is_licensed
        2.hours.ago
      else
        3.minutes.ago
      end

      # An unfinished prior gets a longer window: when its processor status is still nil the
      # settling check below cannot see it, and finalization can lag well past 3 minutes.
      last_allowed_in_progress_at = if is_upgrade_purchase?
        last_allowed_purchase_at
      else
        [last_allowed_purchase_at, UNFINISHED_PURCHASE_RETRY_BLOCK.ago].min
      end
      outside_window = ->(purchase) { !purchase.in_progress? && purchase.created_at <= last_allowed_purchase_at }

      recipient_email = is_gift_sender_purchase ? giftee_email : email
      already = self.class.where(
        email: recipient_email,
        ip_address:,
        link_id: link.id,
        purchase_state: limiting_purchase_states
      ).where("purchases.created_at > ?", last_allowed_in_progress_at)

      already = already.where("purchases.id != ?", id) if id
      already = already.not_is_gift_sender_purchase unless is_gift_sender_purchase

      # A gift purchase is stored under the *sender's* email, so the lookup above can't see an
      # earlier gift of this product to the same recipient — it has to go through the gift record.
      # This uses the same time window as the lookup above on purpose: the point is to stop one
      # checkout being submitted twice, not to cap a recipient at one gift of a product for life.
      # Without the window, a single successful gift permanently blocked every later gift of that
      # product to that address, from any sender.
      unless is_recurring_subscription_charge
        already_gifted = self.class.joins(:gift_given).where(
          gifts: { giftee_email: recipient_email },
          link:,
          purchase_state: limiting_purchase_states
        ).where("purchases.created_at > ?", last_allowed_in_progress_at)
        already_gifted = already_gifted.where("purchases.id != ?", id) if id
        already += already_gifted
      end

      already = already.reject(&outside_window)

      if variant_attributes.present?
        already = already.select do |purchase|
          purchase.variant_attributes.sort == variant_attributes.sort
        end
      end

      # An explicit buyer confirmation only gets past a SUCCESSFUL prior purchase — an
      # in_progress/settling one hasn't finished, so a second charge there would be an actual
      # double charge rather than a deliberate repeat buy.
      already = already.reject(&:successful?) if confirmed_duplicate_purchase
      already -= fail_priors_with_failed_payment_intent(already)

      add_errors_for_existing_purchase(already)
      return if errors.present?

      not_double_charged_while_payment_settling(recipient_email)
    end

    # Blocks a repeat purchase while an earlier attempt's payment is still settling.
    #
    # The time-boxed check above assumes payments resolve within minutes, which is true for
    # cards but not for delayed-notification methods like ACH bank debits: those stay
    # `in_progress` for several business days while the debit clears, leaving a window where
    # the same buyer can accidentally pay for the same product twice.
    #
    # The `payment_settling` scope only matches attempts whose payment was actually confirmed
    # and is now clearing — not attempts the buyer started and walked away from (see the scope
    # definition for how the two are told apart). That means a buyer who abandoned checkout
    # can always come back and buy, while a buyer whose bank debit is mid-flight is told to wait.
    def not_double_charged_while_payment_settling(recipient_email)
      settling = self.class.payment_settling.where(
        email: recipient_email,
        link_id: link.id
      )

      settling = settling.where("purchases.id != ?", id) if id
      settling = settling.not_is_gift_sender_purchase unless is_gift_sender_purchase

      # Gift purchases are stored under the sender's email, so they only turn up via the gift
      # record. The time-boxed check above ignores gifts older than the product-specific window,
      # which means an unresolved gift paid by bank debit would otherwise be invisible here — so
      # look it up explicitly, with no window, exactly like the non-gift settling lookup.
      #
      # `payment_settling` requires a stripe_status, so a gift stuck `in_progress` with no status
      # at all, older than the window above, is caught by neither check. That gap is inherited
      # rather than introduced: direct purchases of the same products have always behaved this way,
      # because the window above is what bounds them too. Widening it here would only re-create the
      # lifetime block this change exists to remove.
      unless is_recurring_subscription_charge
        settling_gifts = self.class.payment_settling.joins(:gift_given).where(
          gifts: { giftee_email: recipient_email },
          link:
        )
        settling_gifts = settling_gifts.where("purchases.id != ?", id) if id
        settling += settling_gifts
      end

      if variant_attributes.present?
        settling = settling.select do |purchase|
          purchase.variant_attributes.sort == variant_attributes.sort
        end
      end

      if settling.any?
        # Same two-reader problem as add_errors_for_existing_purchase below, and it reaches this
        # site for the first time now that the gift lookup above is windowed: a gift settling over
        # a bank debit for days is no longer caught up there, so it lands here instead. "Your
        # previous payment" is wrong for both readers this can face — a *different* sender gifting
        # the same product has made no previous payment, and a giftee buying it directly has not
        # either. Telling either of them "do not pay again" abandons a legitimate purchase.
        #
        # The gift wording also has to stay neutral about *who owns* the blocking gift. The gift it
        # names may have been sent by someone else entirely — two people can independently gift the
        # same product to the same person — and the receipt for it goes to whoever started it. So
        # never promise this reader an email: they may not be the one who gets it.
        #
        # A sender can also be blocked by something that is not a gift at all. This lookup finds
        # anything settling under the recipient's address, and the recipient buying the product
        # for themselves is stored under exactly that address, so their own purchase matches. Tell
        # the sender what is actually in flight rather than describing every match as a gift.
        errors.add :base, if is_gift_sender_purchase && settling.any?(&:is_gift_sender_purchase)
          "A gift of this product to #{giftee_email} is still being paid for. Wait for that to finish before sending it again."
        elsif is_gift_sender_purchase
          "#{giftee_email} is in the middle of buying this product themselves. Wait for that to finish before gifting it to them."
        elsif settling.any?(&:is_gift_sender_purchase)
          "Someone is in the middle of gifting you this product. Give that a moment to complete before paying for it yourself."
        else
          "Your previous payment for this product is still processing. We will email you a receipt as soon as it completes — please do not pay again."
        end
      end
    end

    def cancel_parallel_charge_intents
      potential_duplicates = self.class.where(
        browser_guid:,
        link_id: link.id,
        purchase_state: "in_progress"
      ).where.not(processor_payment_intent_id: nil)
       .where("created_at > ?", 1.hour.ago)

      potential_duplicates.each(&:cancel_charge_intent)
    end

    # The payment_intent.payment_failed webhook that fails these can land minutes late, and until
    # then the retry is refused with a promise of an email that will never come.
    def fail_priors_with_failed_payment_intent(purchases)
      purchases
        .select { _1.in_progress? && _1.processor_payment_intent_id.present? }
        .first(FAILED_PAYMENT_INTENT_RECHECK_LIMIT)
        .select(&:fail_if_payment_intent_failed!)
    end

    # The wording here has to work for two different readers. On a normal purchase the person
    # reading it is the buyer, so "you" is right. On a gift the person reading it is the sender,
    # who has not been charged and whose mailbox is not where anything was delivered — telling
    # them "it has been emailed to you" reads like the gift went through, so they try again.
    #
    # The gift wording also has to stay neutral about *who owns* the gift it is describing. Two
    # people can independently gift the same product to the same person, so the blocking gift may
    # belong to a different sender, and its receipt goes to them rather than to whoever is reading
    # this. Describe the gift and what to do about it; never promise this reader an email.
    def add_errors_for_existing_purchase(purchases)
      # A gift sender can be blocked by something that is not a gift. The lookup that produced
      # these keys on the recipient's address, and the recipient buying the product for themselves
      # is stored under exactly that address, so their own purchase matches. Only call it a gift
      # when the purchase actually being reported is one — checked per state, because a recipient
      # can have both a settled direct purchase and someone's in-flight gift at the same time.
      if (successful = purchases.select(&:successful?)).any?
        errors.add :base, if is_gift_sender_purchase && successful.any?(&:is_gift_sender_purchase)
          "This product was just sent as a gift to #{giftee_email}. Check with them before sending it again."
        elsif is_gift_sender_purchase
          "#{giftee_email} just bought this product themselves. Check with them before sending it as a gift."
        else
          # Gift cases are left without this code: "buy it again anyway" isn't the right
          # resolution for either gift reader, so the client has nothing to offer them.
          self.error_code = PurchaseErrorCode::DUPLICATE_PURCHASE_CONFIRMATION_REQUIRED
          "You have already paid for this product. It has been emailed to you. Do you want to buy it again?"
        end
      elsif purchases.any?(&:preorder_authorization_successful?)
        errors.add :base, "You have already pre-ordered this product. A confirmation has been emailed to you."
      elsif (in_progress = purchases.select(&:in_progress?)).any?
        errors.add :base, if is_gift_sender_purchase && in_progress.any?(&:is_gift_sender_purchase)
          "A gift of this product to #{giftee_email} is already going through. Wait for it to finish before sending another."
        elsif is_gift_sender_purchase
          "#{giftee_email} is in the middle of buying this product themselves. Wait for that to finish before gifting it to them."
        else
          "You have already attempted to purchase this product. We will email you shortly if the purchase is successful."
        end
      end
    end

    def must_have_valid_email
      return if email && !email_changed?

      errors.add(:base, "valid email required") unless EmailFormatValidator.valid?(email)
    end

    def seller_is_link_user
      errors.add(:base, "link does not belong to user") unless seller == link.user
    end

    def free_trial_purchase_set_correctly
      return if !is_free_trial_purchase? && !link.free_trial_enabled?
      return if gift.present?

      if is_free_trial_purchase? && !link.free_trial_enabled? && !is_updated_original_subscription_purchase
        errors.add(:base, "free trial must be enabled on the product")
        return
      end

      if is_free_trial_purchase? && is_recurring_subscription_charge
        errors.add(:base, "recurring charges should not be marked as free trial purchases")
        return
      end

      if is_original_subscription_purchase? && !is_updated_original_subscription_purchase
        previous_purchases = link.sales.all_success_states.where(email:).where.not(subscription_id:)
        already_purchased = previous_purchases.exists?

        if already_purchased && is_free_trial_purchase?
          existing_subscriptions = Subscription.includes(:purchases).where(id: previous_purchases.map(&:subscription_id).compact)
          return if existing_subscriptions.all? { |s| s.purchases.successful.not_fully_refunded.not_chargedback_or_chargedback_reversed.exists? } # permit purchase if all existing subscriptions have at least one paid charge
          errors.add(:base, "You've already purchased this product and are ineligible for a free trial. Please visit the Manage Membership page to re-start or make changes to your subscription.")
        elsif !already_purchased && !is_free_trial_purchase?
          errors.add(:base, "purchase should be marked as a free trial purchase")
        end
      end
    end

    def gift_purchases_cannot_be_on_installment_plans
      return unless is_installment_payment

      if is_gift_sender_purchase? || is_gift_receiver_purchase?
        errors.add(:base, "Gift purchases cannot be on installment plans.")
      end
    end

    # Runs inside the success transition's transaction, so a raise here rolls back a purchase
    # the processor already charged. A Redis outage degrades to a stale product cache instead.
    def queue_product_cache_invalidation
      InvalidateProductCacheWorker.perform_in(1.minute, link_id)
    rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS => e
      Rails.logger.warn("queue_product_cache_invalidation enqueue failed (#{e.class}) purchase=#{id} link=#{link_id}")
      begin
        ErrorNotifier.notify(e, purchase_id: id, link_id:, cache_invalidation_enqueue_failed: true)
      rescue StandardError => notifier_error
        Rails.logger.warn("queue_product_cache_invalidation failure could not be reported (#{id}): #{notifier_error.class}")
      end
    end

    def set_succeeded_at
      update(succeeded_at: Time.current) unless succeeded_at.present?
    end

    def schedule_subscription_jobs
      if subscription.charges_completed?
        EndSubscriptionWorker.perform_at(subscription.period.from_now, subscription.id)
      elsif is_free_trial_purchase?
        subscription.schedule_charge(subscription.free_trial_ends_at)
        FreeTrialExpiringReminderWorker.perform_at(subscription.free_trial_ends_at - Subscription::FREE_TRIAL_EXPIRING_REMINDER_EMAIL, subscription_id)
      else
        subscription.schedule_renewal_reminder
        subscription.schedule_charge(succeeded_at + subscription.period)
      end
    end

    def schedule_rental_expiration_reminder_emails
      return if is_gift_sender_purchase

      [7.days, 3.days, 1.day].each do |time_till_rental_expiration|
        SendRentalExpiresSoonEmailWorker.perform_in(
          UrlRedirect::TIME_TO_WATCH_RENTED_PRODUCT_AFTER_PURCHASE - time_till_rental_expiration,
          id,
          time_till_rental_expiration.to_i)
      end
    end

    def schedule_workflow_jobs
      # for gifts, only send a webhook for the giftee's purchase, not for the gifter's purchase
      return if is_gift_sender_purchase
      return if is_recurring_subscription_charge

      after_commit do
        next if destroyed?
        ScheduleWorkflowEmailsWorker.perform_in(5.seconds, id)
      end
    end

    def send_refunded_notification_webhook
      return if is_gift_sender_purchase

      PostToPingEndpointsWorker.perform_in(5.seconds, id, url_parameters, ResourceSubscription::REFUNDED_RESOURCE_NAME)
    end

    def send_access_notification_webhook(resource_name)
      # A gift's access belongs to the giftee's purchase.
      return if is_gift_sender_purchase

      after_commit do
        next if destroyed?
        PostToPingEndpointsWorker.perform_in(5.seconds, id, url_parameters, resource_name)
      end
    end

    def log_transition
      logger.info "Purchase: purchase ID #{id} transitioned to #{purchase_state}"
    end

    def tax_location_valid?
      return true if tax_location_check_deferred
      return true if country.nil?
      return true if link.is_physical || require_shipping?
      return true if card_country.nil? && country == ip_country

      country_code = Compliance::Countries.find_by_name(country)&.alpha2
      ip_country_code = Compliance::Countries.find_by_name(ip_country)&.alpha2

      ip_and_card_locations = [ip_country_code, card_country]

      taxable_countries = Compliance::Countries::EU_VAT_APPLICABLE_COUNTRY_CODES | Compliance::Countries::GST_APPLICABLE_COUNTRY_CODES | Compliance::Countries::OTHER_TAXABLE_COUNTRY_CODES | Compliance::Countries::NORWAY_VAT_APPLICABLE_COUNTRY_CODES
      Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_ALL_PRODUCTS.each do |country_code|
        taxable_countries << country_code if Feature.active?("collect_tax_#{country_code.downcase}")
      end
      Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS.each do |country_code|
        taxable_countries << country_code if Feature.active?("collect_tax_#{country_code.downcase}") && !ships_physical_good?
      end

      # Perform location checks only when taxed in a taxable country
      # OR
      # Both card country and IP country are in a taxable country
      card_and_ip_country_are_taxable = (ip_and_card_locations & taxable_countries).size == 2
      card_and_ip_country_are_taxable ||= (ip_and_card_locations.uniq & taxable_countries).size == 1
      return true if !country_code.in?(taxable_countries) && !card_and_ip_country_are_taxable

      # Trust buyer's country selection when IP/card are from non-taxable countries
      return true if country_code.in?(taxable_countries) && (ip_and_card_locations & taxable_countries).empty?

      # Country matched
      return true if country_code.in?(ip_and_card_locations)

      # A wallet overwrites the buyer's country with its billing country and records no card country,
      # leaving nothing the buyer could change. Tax is still collected for both taxable countries.
      return true if wallet_payment && card_country.nil? && country_code.in?(taxable_countries) && ip_country_code.in?(taxable_countries)

      self.error_code = PurchaseErrorCode::TAX_VALIDATION_FAILED
      errors.add :base, "We couldn't confirm the country you selected. It needs to match where you're connecting from or where your card was issued. If you're using a VPN, turn it off and try again."
      false
    end

    def format_price_in_cents(price_cents, format: :long)
      formatted_price = format_just_price_in_cents(price_cents, displayed_price_currency_type)
      price = price_for_recurrence
      return formatted_price if price.nil?

      # Only pass the charge count for subscriptions that charge exactly once so
      # their price renders as "$99 once". Fixed-length subscriptions with several
      # charges keep their plain recurring label here: the historical call site
      # never passed a count (it called a misspelled method via `try`, which
      # always returned nil), and suddenly appending "x N" would change price
      # strings on the API and seller-notification surfaces built on this method.
      charge_occurrence_count = subscription&.single_charge? ? 1 : nil
      formatted_price_with_recurrence(formatted_price, price.recurrence, charge_occurrence_count, format:)
    end

    # Runs inside the success transition's transaction, so a raise here rolls back a purchase the
    # processor already charged. The update is async because sales_volume reads the purchases index,
    # which this sale has not reached yet; the unique job collapses a burst into one update.
    def update_product_search_index!
      SendToElasticsearchWorker.perform_in(5.seconds, link.id, "update", %w[is_recommendable sales_volume total_fee_cents past_year_fee_cents])
    rescue *ProductFile::EXPECTED_ENQUEUE_ERRORS => e
      Rails.logger.warn("update_product_search_index! enqueue failed (#{e.class}) purchase=#{id} link=#{link_id}")
      begin
        ErrorNotifier.notify(e, purchase_id: id, link_id:, product_search_index_enqueue_failed: true)
      rescue StandardError => notifier_error
        Rails.logger.warn("update_product_search_index! failure could not be reported (#{id}): #{notifier_error.class}")
      end
    end

    def enqueue_product_search_refresh_after_refund
      SendToElasticsearchWorker.perform_async(link_id, "update", %w[is_recommendable])
    rescue => enqueue_error
      report_product_search_refresh_error(enqueue_error, "enqueue")

      begin
        ProductIndexingService.perform(
          product: link,
          action: "update",
          attributes_to_update: %w[is_recommendable]
        )
      rescue => indexing_error
        report_product_search_refresh_error(indexing_error, "update synchronously")
      end
    end

    def report_product_search_refresh_error(error, action)
      Rails.logger.error("Failed to #{action} product search after refunding purchase #{id}: #{error.class}: #{error.message}")
      ErrorNotifier.notify(error, purchase_id: id, link_id:)
    rescue
      nil
    end

    def schedule_product_search_refresh_after_refund
      return unless will_save_change_to_stripe_refunded?

      previous_value, new_value = stripe_refunded_change_to_be_saved
      return if (previous_value == true) == (new_value == true)

      after_commit { enqueue_product_search_refresh_after_refund }
    end

    def send_failure_email
      after_commit do
        next if destroyed?

        if paid? && charge_processor_id.in?([PaypalChargeProcessor.charge_processor_id, BraintreeChargeProcessor.charge_processor_id])
          CustomerMailer.paypal_purchase_failed(id).deliver_later(queue: "critical")
        end
      end
    end

    def license_json
      selected_license = linked_license

      return {} unless selected_license

      {
        license_key: selected_license.serial,
        license_id: selected_license.external_id,
        license_disabled: selected_license.disabled?,
        license_uses: selected_license.uses,
        is_multiseat_license: is_multiseat_license?
      }
    end

    def subscription_duration
      price_for_recurrence&.recurrence
    end

    def assign_default_rental_expired
      return unless is_rental_changed?
      self.rental_expired = is_rental? ? false : nil
      true
    end

    def assign_is_multiseat_license
      # Uses the call-gated check so a call product with a stale/API-set flag never
      # produces a purchase that reports seats (receipts, pings, license verify).
      self.is_multiseat_license = link.multiseat_license_enabled?
    end

    def price_for_recurrence
      price || subscription&.price
    end

    def all_workflows
      link.workflows.alive + seller.workflows.alive.seller_or_audience_type
    end

    def geo_info
      @geo_info ||= GeoIp.lookup(ip_address)
    end

    def has_cached_offer_code?
      purchase_offer_code_discount.present?
    end

    def purchasing_power_parity_factor
      @_purchasing_power_parity_factor ||= PurchasingPowerParityService.new.get_factor(purchasing_power_parity_country_code, seller)
    end

    # A restarted membership keeps the `ip_country` of its first purchase, so the restart passes where the buyer is now.
    def purchasing_power_parity_country_code
      Compliance::Countries.find_by_name(purchasing_power_parity_country.presence || ip_country)&.alpha2
    end

    def fetch_installment_plan
      installment_plan || subscription&.last_payment_option&.installment_plan
    end

    def fetch_installment_payments_from_snapshot_or_plan(total_price_cents)
      payment_option = subscription&.last_payment_option

      if payment_option&.installment_plan_snapshot.present?
        payment_option.installment_plan_snapshot.calculate_installment_payment_price_cents
      else
        fetch_installment_plan.calculate_installment_payment_price_cents(total_price_cents)
      end
    end

    # First-party consent outranks an inherited or unrecorded suppression. Those rows are
    # already `can_contact: false` so the loop above skips them, which would leave a
    # reversible reason standing after the buyer themselves acted -- exactly the misreading
    # this attribute exists to prevent.
    def upgrade_reversible_reasons_in_cohort(reason)
      return if reason == CAN_CONTACT_REASON_INHERITED

      Purchase.where(email:, seller_id:, can_contact: false).find_each do |purchase|
        next if purchase.can_contact_reason.in?([CAN_CONTACT_REASON_BUYER_UNSUBSCRIBE, CAN_CONTACT_REASON_SPAM_REPORT])

        purchase.can_contact_reason = reason
        purchase.save(validate: false)
      end
    end

    # An opted-out row stops counting for its old seller and address when it resubscribes or moves away.
    def lifted_buyer_opt_out?
      can_contact_before_last_save == false && (can_contact || saved_change_to_email? || saved_change_to_seller_id?)
    end

    def fence_lifted_buyer_opt_out
      FeatureAnnouncementNewsletterCutover.fence_buyer_resubscribe(seller_id_before_last_save, email_before_last_save)
    end

    # Only a saved row turning off is a new opt-out: one created off (the column defaults to on) inherited it.
    # The reason isn't checked, since "inherited" can outlive the seller turning that row on and off again.
    def new_buyer_opt_out?
      !previously_new_record? && saved_change_to_can_contact?(from: true, to: false)
    end

    def mirror_buyer_opt_out
      FeatureAnnouncementNewsletterCutover.mirror_buyer_opt_out(seller_id, email)
    end

    def toggle_off_can_contact_if_buyer_has_unsubscribed
      return unless new_record?
      return unless can_contact?
      return unless Purchase.where(email:, seller_id:, can_contact: false).exists?
      # A subscription's contactability lives on its original purchase: that is the only row
      # `should_be_audience_member?` accepts for a subscription, so it is what decides whether
      # the buyer hears from the creator at all. If the buyer re-subscribed, the original
      # purchase is contactable again, and this new renewal charge must not be stamped
      # uncontactable just because some older sibling row is still marked false. Doing so used to
      # silently drop a paying member back out of the creator's audience on their next renewal.
      return if subscription&.original_purchase&.can_contact?

      self.can_contact = false
      self.can_contact_reason = CAN_CONTACT_REASON_INHERITED
    end
end
