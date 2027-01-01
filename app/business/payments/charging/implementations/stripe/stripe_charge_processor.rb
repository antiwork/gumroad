# frozen_string_literal: true

class StripeChargeProcessor
  include StripeErrorHandler
  extend CurrencyHelper

  DISPLAY_NAME = "Stripe"

  # The most Stripe accepts in one charge whatever the payment method: cards go higher, other
  # methods stop at 8 digits. https://docs.stripe.com/currencies#minimum-and-maximum-charge-amounts
  MAX_CHARGE_USD_CENTS = 999_999_99

  class NoRefundFeeTransferError < StandardError; end
  class UnmatchedApplicationFeeRefundError < StandardError; end

  # https://stripe.com/docs/api/charges/object#charge_object-status
  VALID_TRANSACTION_STATUSES = %w(succeeded pending).freeze

  PAYMENT_INTENT_LIFECYCLE_EVENTS = %w(payment_intent.processing payment_intent.succeeded).freeze

  # The two events consumed from Stripe's refund.* family (the replacement for the
  # deprecated charge.refund.updated). Matched exactly rather than by "refund." prefix:
  # refund.created fires the moment a refund is requested — while the app's own refund
  # transaction may still be uncommitted — and letting it through would race that
  # transaction via the processor-initiated-refund fallback in
  # Charge::Refundable#handle_event_refund_updated!.
  HANDLED_REFUND_EVENTS = %w(refund.updated refund.failed).freeze

  # Capital repayments Stripe did not withhold from a sale: started by the seller, or collected by Stripe.
  MANUAL_CAPITAL_REPAYMENT_REASONS = %w(user_initiated collection).freeze
  CAPITAL_REPAYMENT_SEARCH_WINDOW = 5.minutes

  # https://stripe.com/docs/api/refunds/create#create_refund-reason
  REFUND_REASON_FRAUDULENT = "fraudulent"
  EXTERNAL_REFUND_REVERSAL_METADATA_KEY = "external_refund_id"

  # Concurrent refunds of one seller can each see room on the same payout transfer; Stripe
  # refuses whichever reversal no longer fits, and that fee can still come from another transfer.
  REFUND_FEE_REVERSAL_CAPACITY_ERROR = /remaining to reverse|already fully reversed/i
  MAX_REFUND_FEE_REVERSAL_TRANSFERS = 3
  # Stripe's refusals for a destination account that is restricted, rejected or closed. Retrying cannot fix them.
  DESTINATION_CANNOT_RECEIVE_TRANSFERS_MESSAGE = /needs to have at least one of the following capabilities enabled|No such destination/
  # Stripe converts returned money at the rate of that day, so it can come back a few percent short. Below this
  # share Stripe kept part of the disputed money, and the seller is not credited in full for it.
  MIN_RETURNED_SHARE_TO_CREDIT_LOST_DISPUTE = 0.9

  MANDATE_PREFIX = "Mandate-"
  INDIA_CARD_MANDATE_RELIABILITY_FEATURE = :india_card_mandate_reliability
  # Stripe's India mandate currency list for non-IN businesses. Every currency here is also
  # offered to buyers in config/currencies.json, so this list must track the vendor doc.
  INDIA_CARD_MANDATE_CURRENCIES = %w[inr aud usd eur gbp sgd cad chf sek aed jpy nok myr hkd].freeze
  UPI_PAYMENT_METHOD_UPDATE_MESSAGE = "Your saved UPI payment method can no longer be used. Please update your payment method to continue your membership."
  # Stripe does not echo UPI mandate_options, so finalization validates this server-authored copy.
  UPI_RECURRING_MAX_AMOUNT_METADATA_KEY = "gumroad_upi_max_amount_cents"

  # Currencies Stripe charges in whole units instead of two-decimal minor units.
  # https://docs.stripe.com/currencies#zero-decimal
  ZERO_DECIMAL_CURRENCIES = %w[bif clp djf gnf jpy kmf krw mga pyg rwf ugx vnd vuv xaf xof xpf].freeze

  # Currencies Stripe counts in thousandths, not hundredths.
  # https://docs.stripe.com/currencies#three-decimal
  THREE_DECIMAL_CURRENCIES = %w[bhd jod kwd omr tnd].freeze

  # Currencies Stripe only accepts in amounts evenly divisible by 100 (e.g. NT$310.50 is
  # rejected); unrounded FX-quoted amounts cannot guarantee that.
  # https://docs.stripe.com/currencies#special-cases
  AMOUNT_DIVISIBLE_BY_100_CURRENCIES = %w[isk huf twd ugx].freeze

  REQUEST_MANUAL_3DS_PARAMS = {
    payment_method_options: {
      card: {
        request_three_d_secure: "any"
      }
    }
  }.freeze
  private_constant :REQUEST_MANUAL_3DS_PARAMS

  def self.charge_processor_id
    "stripe"
  end

  def self.mandate_matches_payment_method?(mandate, payment_method_id)
    return false if mandate.blank? || payment_method_id.blank?

    mandate_payment_method = mandate.payment_method
    mandate_payment_method = mandate_payment_method.id if mandate_payment_method.respond_to?(:id)
    mandate_payment_method == payment_method_id
  end

  def self.indian_card_mandate_reference(subscription_external_id)
    # Stripe rejects a reference that an earlier mandate attempt already used.
    "#{MANDATE_PREFIX}#{subscription_external_id}-#{SecureRandom.hex}"
  end

  def self.indian_card_mandate_reference_for_subscription?(reference, subscription_external_id)
    subscription_reference = "#{MANDATE_PREFIX}#{subscription_external_id}"
    # Accept SetupIntents created with the old format during a deploy.
    reference == subscription_reference || reference.to_s.start_with?("#{subscription_reference}-")
  end

  def self.indian_card_mandate_interval(recurrence)
    case recurrence
    when "yearly"
      ["year", 1]
    when "quarterly"
      ["month", 3]
    when "biannually"
      ["month", 6]
    when "monthly"
      ["month", 1]
    when "every_two_years"
      ["sporadic", nil]
    else
      ["sporadic", 1]
    end
  end

  def self.indian_card_mandate_currency_supported?(currency)
    INDIA_CARD_MANDATE_CURRENCIES.include?(currency.to_s.downcase)
  end

  # KRW is stored as 1/100 won for seller pricing (config/initializers/money.rb) but charged
  # in whole won, and TWD must be divisible by 100 — presentment converts or rounds first.
  def self.charge_minor_units_compatible?(currency)
    return false if currency.blank?

    currency = currency.to_s.downcase
    return true if currency == Currency::KRW || currency == Currency::TWD
    return false if AMOUNT_DIVISIBLE_BY_100_CURRENCIES.include?(currency)

    subunit_to_unit(currency) == (ZERO_DECIMAL_CURRENCIES.include?(currency) ? 1 : 100)
  end

  # Stripe's charge scale, which diverges from Gumroad's storage scale only for KRW: seller
  # prices stay 1/100 won, buyer presentment is whole won.
  def self.charge_subunit_to_unit(currency)
    currency = currency.to_s.downcase
    ZERO_DECIMAL_CURRENCIES.include?(currency) ? 1 : subunit_to_unit(currency)
  end

  # Presentment columns store Stripe charge units; MoneyFormatter and CurrencyHelper read
  # Gumroad's storage scale, so convert before either of them formats the amount.
  def self.money_subunits_from_charge_amount(amount_cents, currency)
    amount = amount_cents.to_i
    charge_sub = charge_subunit_to_unit(currency)
    return amount unless charge_sub.positive?

    gumroad_sub = subunit_to_unit(currency)
    return amount if gumroad_sub == charge_sub

    (BigDecimal(amount) * gumroad_sub / charge_sub).round
  end

  def self.format_charge_presentment_amount(amount_cents, currency, opts = {})
    MoneyFormatter.format(
      money_subunits_from_charge_amount(amount_cents, currency),
      currency.to_s.downcase.to_sym,
      { no_cents_if_whole: true, symbol: true }.merge(opts)
    )
  end

  # Listed-price cents are Gumroad storage units, so they only match what Stripe charges
  # when the two scales agree. Currencies Stripe takes only in multiples of 100 never match
  # either: this lane forwards the stored cents verbatim and Stripe rejects e.g. NT$150.50,
  # so TWD quotes on the FX lane, where align_charge_amount_cents rounds it.
  def self.listed_amount_matches_charge_units?(currency)
    return false if currency.blank?

    normalized = currency.to_s.downcase
    return false if AMOUNT_DIVISIBLE_BY_100_CURRENCIES.include?(normalized)

    charge_subunit_to_unit(normalized) == subunit_to_unit(normalized)
  end

  def self.align_charge_amount_cents(amount_cents, currency)
    amount = amount_cents.to_i
    return amount unless AMOUNT_DIVISIBLE_BY_100_CURRENCIES.include?(currency.to_s.downcase)

    aligned = (BigDecimal(amount) / 100).round * 100
    amount.positive? && aligned < 100 ? 100 : aligned
  end

  def self.presentment_cents_for(canonical_usd_cents, fx_rate, currency)
    return 0 if canonical_usd_cents.to_i.zero?
    raise ArgumentError, "FX rate must be positive" unless fx_rate.positive?

    converted = (
      BigDecimal(canonical_usd_cents.to_s) / subunit_to_unit(Currency::USD) /
        fx_rate * charge_subunit_to_unit(currency)
    ).round
    align_charge_amount_cents(converted, currency)
  end

  def merchant_migrated?(merchant_account)
    merchant_account&.is_a_stripe_connect_account?
  end

  def get_chargeable_for_params(params, _gumroad_guid)
    zip_code = string_param(params, :cc_zipcode) if params[:cc_zipcode_required]
    product_permalink = string_param(params, :product_permalink)
    stripe_token = string_param(params, :stripe_token)
    stripe_payment_method_id = string_param(params, :stripe_payment_method_id)

    if stripe_token.present?
      StripeChargeableToken.new(stripe_token, zip_code, product_permalink:)
    elsif stripe_payment_method_id.present?
      StripeChargeablePaymentMethod.new(stripe_payment_method_id, customer_id: string_param(params, :stripe_customer_id),
                                                                  stripe_setup_intent_id: string_param(params, :stripe_setup_intent_id),
                                                                  zip_code:, product_permalink:)
    end
  end

  def get_chargeable_for_data(reusable_token, payment_method_id, fingerprint,
                              stripe_setup_intent_id, stripe_payment_intent_id,
                              last4, number_length, visual, expiry_month, expiry_year,
                              card_type, country, zip_code = nil, merchant_account: nil)
    StripeChargeableCreditCard.new(merchant_account, reusable_token, payment_method_id, fingerprint,
                                   stripe_setup_intent_id, stripe_payment_intent_id,
                                   last4, number_length, visual, expiry_month, expiry_year, card_type,
                                   country, zip_code)
  end

  # Ref https://stripe.com/docs/api/charges/list
  # for details of all API parameters used in this method.
  def search_charge(purchase:)
    charges = if purchase.charged_using_stripe_connect_account?
      Stripe::Charge.list({ transfer_group: purchase.charge.present? ? purchase.charge.id_with_prefix : purchase.id },
                          { stripe_account: purchase.merchant_account.charge_processor_merchant_id })
    else
      Stripe::Charge.list(transfer_group: purchase.charge.present? ? purchase.charge.id_with_prefix : purchase.id)
    end
    if charges.present?
      charges.data[0]
    else
      search_charge_by_metadata(purchase:)
    end
  end

  def search_charge_by_metadata(purchase:, last_charge_in_page: nil)
    charges = if last_charge_in_page
      purchase.charged_using_stripe_connect_account? ?
        Stripe::Charge.list({ created: { 'gte': purchase.created_at.to_i }, starting_after: last_charge_in_page, limit: 100 },
                            { stripe_account: purchase.merchant_account.charge_processor_merchant_id }) :
        Stripe::Charge.list(created: { 'gte': purchase.created_at.to_i }, starting_after: last_charge_in_page, limit: 100)
    else
      # List all charges from the 30 second window starting purchase.created_at,
      # and then look for purchase.external_id in the metadata
      # Increase the number of objects to be returned to 100. Limit can range between 1 and 100, and the default is 10.
      purchase.charged_using_stripe_connect_account? ?
        Stripe::Charge.list({ created: { 'gte': purchase.created_at.to_i, 'lte': purchase.created_at.to_i + 30 }, limit: 100 },
                            { stripe_account: purchase.merchant_account.charge_processor_merchant_id }) :
        Stripe::Charge.list(created: { 'gte': purchase.created_at.to_i, 'lte': purchase.created_at.to_i + 30 }, limit: 100)
    end
    find_charge_or_get_next_page(charges, purchase:)
  end

  def find_charge_or_get_next_page(charges, purchase:)
    if charges.present?
      charges.data.each do |charge|
        return charge if charge[:metadata].to_s.include?(purchase.external_id)
      end
      # Stripe returns charges in sorted order, with recent charges listed first.
      # So if there are more than 100 charges in the 30 second window,
      # we would need to fetch them in batches of 100 (newest to oldest)
      # until we find the charge or we run out of charges.
      search_charge_by_metadata(purchase:, last_charge_in_page: charges.data.last) if charges.has_more
    end
  end

  def get_charge(charge_id, merchant_account: nil)
    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        begin
          charge = Stripe::Charge.retrieve({ id: charge_id, expand: %w[balance_transaction application_fee.balance_transaction] }, { stripe_account: merchant_account.charge_processor_merchant_id })
        rescue StandardError => e
          Rails.logger.error("Falling back to retrieving charge from Gumroad due to #{e.inspect}")
          charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[balance_transaction application_fee.balance_transaction])
        end
      else
        charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[balance_transaction application_fee.balance_transaction])
      end

      get_charge_object(charge)
    end
  end

  def get_charge_object(charge)
    # A destination charge (transfer_data present) only carries a `transfer` id once Stripe has
    # actually created the transfer — i.e. after the charge succeeds. Failed or still-pending
    # charges (synced via SyncStatusWithChargeProcessorService) have transfer_data but no
    # `transfer` attribute at all, and Stripe::StripeObject raises NoMethodError on access.
    if charge[:transfer_data] && charge[:transfer].present?
      destination_transfer = Stripe::Transfer.retrieve(id: charge.transfer)
      stripe_destination_payment = Stripe::Charge.retrieve({ id: destination_transfer.destination_payment, expand: %w[balance_transaction] },
                                                           { stripe_account: destination_transfer.destination })
    end
    balance_transaction = charge.balance_transaction
    merchant_account_looked_up = false
    merchant_account = nil
    if balance_transaction.is_a?(String)
      begin
        merchant_account = merchant_account_for_transfer_group(charge.transfer_group)
        merchant_account_looked_up = true
        balance_transaction = merchant_account&.is_a_stripe_connect_account? ?
                                Stripe::BalanceTransaction.retrieve({ id: balance_transaction }, { stripe_account: merchant_account.charge_processor_merchant_id }) :
                                Stripe::BalanceTransaction.retrieve({ id: balance_transaction })
      rescue Stripe::InvalidRequestError => e
        Rails.logger.error("Failed to retrieve balance transaction: #{e.message}")
        balance_transaction = nil
      end
    end

    # Only needed to label a destination payment Stripe never credited, so pay for the lookup
    # exactly then.
    destination_payment_balance_transaction = stripe_destination_payment.try(:balance_transaction)
    if stripe_destination_payment.present? && destination_payment_balance_transaction.nil? && !merchant_account_looked_up
      merchant_account = merchant_account_for_transfer_group(charge.transfer_group)
    end

    StripeCharge.new(charge, balance_transaction, charge.application_fee.try(:balance_transaction),
                     destination_payment_balance_transaction, destination_transfer,
                     stripe_destination_payment:,
                     merchant_account_currency: merchant_account&.currency)
  end

  # A combined charge's transfer_group is a Charge id carrying the "CH-" prefix, not a Purchase id,
  # so looking it up as a Purchase always raised and left the connected-account retrieve below
  # unreachable for every cart purchase. Read the Charge's own merchant account rather than a
  # constituent purchase's: the Charge is what was created against that account.
  def merchant_account_for_transfer_group(transfer_group)
    return if transfer_group.blank?

    if transfer_group.to_s.starts_with?(Charge::COMBINED_CHARGE_PREFIX)
      charge = Charge.find_by(id: Charge.parse_id(transfer_group))
      charge&.merchant_account || charge&.purchases&.first&.merchant_account
    else
      Purchase.find_by(id: transfer_group)&.merchant_account
    end
  end

  def get_charge_intent(payment_intent_id, merchant_account: nil)
    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end
        payment_intent = Stripe::PaymentIntent.retrieve(payment_intent_id, { stripe_account: merchant_account.charge_processor_merchant_id })
      else
        payment_intent = Stripe::PaymentIntent.retrieve(payment_intent_id)
      end

      StripeChargeIntent.new(payment_intent:, merchant_account:)
    end
  end

  def get_setup_intent(setup_intent_id, merchant_account: nil)
    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end
        setup_intent = Stripe::SetupIntent.retrieve(setup_intent_id, { stripe_account: merchant_account.charge_processor_merchant_id })
      else
        setup_intent = Stripe::SetupIntent.retrieve(setup_intent_id)
      end

      StripeSetupIntent.new(setup_intent, merchant_account:)
    end
  end

  def get_mandate(mandate_id, merchant_account: nil)
    with_stripe_error_handler do
      if merchant_migrated?(merchant_account)
        Stripe::Mandate.retrieve(mandate_id, { stripe_account: merchant_account.charge_processor_merchant_id })
      else
        Stripe::Mandate.retrieve(mandate_id)
      end
    end
  end

  def setup_future_charges!(merchant_account, chargeable, mandate_options: nil, seller: nil)
    params = {
      payment_method_types: ["card"],
      usage: "off_session"
    }
    params.merge!(chargeable.stripe_charge_params)
    params.merge!(mandate_options) if mandate_options.present?

    # Request 3DS manually when preparing future charges for all Indian cards. Ref: https://github.com/gumroad/web/issues/20783
    chargeable.prepare! # loads the payment method's info, including card country
    params.deep_merge!(REQUEST_MANUAL_3DS_PARAMS) if chargeable.country == Compliance::Countries::IND.alpha2
    params.deep_merge!(Checkout::ThreeDSecure::REQUEST_PARAMS) if Checkout::ThreeDSecure.request?(three_d_secure_seller(merchant_account, seller))

    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end

        setup_intent = Stripe::SetupIntent.create(params, { stripe_account: merchant_account.charge_processor_merchant_id })
      elsif merchant_account.user
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end

        setup_intent = Stripe::SetupIntent.create(params)
      else
        setup_intent = Stripe::SetupIntent.create(params)
      end

      setup_intent.confirm if setup_intent.status == StripeIntentStatus::REQUIRES_CONFIRMATION

      StripeSetupIntent.new(setup_intent, merchant_account:)
    end
  end

  def create_payment_intent_or_charge!(merchant_account, chargeable, amount_cents, amount_for_gumroad_cents, reference,
                                       description, metadata: nil, statement_description: nil,
                                       transfer_group: nil, off_session: true, setup_future_charges: false, mandate_options: nil,
                                       mandate_expected: false,
                                       processor_amount_cents: nil, processor_currency: nil,
                                       processor_gumroad_amount_cents: nil, stripe_fx_quote_id: nil, idempotency_key: nil,
                                       seller: nil, ask_buyer_when_bank_requires: false)
    should_setup_future_usage = setup_future_charges && !off_session # attempting to set up future usage during an off-session charge will result in an invalid request
    charge_amount_cents = processor_amount_cents || amount_cents
    charge_currency = processor_currency || Currency::USD
    charge_gumroad_amount_cents = processor_gumroad_amount_cents || amount_for_gumroad_cents
    upi_autopay = chargeable.is_a?(StripeChargeableUpi)
    validate_upi_autopay_charge!(chargeable, charge_amount_cents, charge_currency, off_session:) if upi_autopay

    params = {
      amount: charge_amount_cents,
      currency: charge_currency,
      description:,
      metadata: metadata || {
        purchase: reference
      },
      transfer_group:,
      payment_method_types: [upi_autopay ? Checkout::PaymentMethodResolver::UPI_PAYMENT_METHOD_TYPE : "card"],
      off_session:,
      setup_future_usage: ("off_session" if should_setup_future_usage)
    }

    params[:fx_quote] = stripe_fx_quote_id if stripe_fx_quote_id.present?
    params.merge!(confirm: true) if off_session

    # Off-session recurring charges on Indian cards use e-mandates:
    # https://stripe.com/docs/india-recurring-payments?integration=paymentIntents-setupIntents
    mandate = if off_session && chargeable.requires_mandate? && !upi_autopay
      if chargeable.respond_to?(:validated_stripe_mandate_id) && chargeable.validated_stripe_mandate_id.present?
        chargeable.validated_stripe_mandate_id
      # A PaymentMethod chargeable carries the SetupIntent submitted for this checkout. A
      # stored CreditCard carries historical intent IDs that can describe another subscription.
      elsif mandate_options.blank? || chargeable.is_a?(StripeChargeablePaymentMethod)
        resolved_mandate = get_mandate_id_from_chargeable(chargeable, merchant_account)
        # Rebills (mandate_expected) keep Stripe's rejection: their failure handling retries it.
        reject_pending_checkout_mandate!(resolved_mandate, merchant_account, reference) if resolved_mandate.present? && !mandate_expected
        resolved_mandate
      end
    end

    # Stripe does not update a mandate. Use the mandate from a completed SetupIntent instead
    # of asking the PaymentIntent to create different terms.
    # Nested `currency` is valid on SetupIntent mandate_options only. PaymentIntent
    # inherits currency from the intent; Stripe 400s the extra field.
    if mandate_options.present? && !upi_autopay && mandate.blank?
      params.merge!(mandate_options_without_nested_currency(mandate_options))
    end
    params.merge!(chargeable.stripe_charge_params)

    if off_session && chargeable.requires_mandate? && !upi_autopay
      if mandate.present?
        params.merge!(mandate:)
      elsif mandate_expected
        # The saved card has no registered mandate to reference. This happens when the original
        # purchase completed but Stripe never created a Mandate object for it. Indian issuers
        # decline mandate-less recurring charges (as "transaction_not_allowed"), so submitting
        # this charge would just burn a guaranteed decline. Report it so we can see how often
        # registration silently produces no mandate, and — when the flag is on — fail fast with
        # our own error code so the buyer is asked to re-authorize their card (which registers
        # a fresh mandate) instead of receiving an issuer decline they can't act on.
        #
        # This is gated on `mandate_expected` (subscription renewals and preorder release
        # charges) because `off_session` alone does not mean "rebill of a saved card":
        # multi-seller cart checkouts also charge off-session, and those first-time charges
        # can legitimately have no mandate to reference — failing them here would block
        # valid checkouts, and reporting them would pollute the renewal-prevalence data.
        fail_fast = Feature.active?(:fail_india_recurring_charge_without_mandate)
        ErrorNotifier.notify(
          "Off-session charge on an Indian card has no e-mandate to reference",
          reference:,
          fail_fast:
        )
        if fail_fast
          raise ChargeProcessorCardError.new(
            PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING,
            "Your card's recurring payment authorization is missing. Please re-enter your payment method to complete this payment."
          )
        end
      end
    end

    # Request 3DS manually when preparing future charges for all Indian cards. Ref: https://github.com/gumroad/web/issues/20783
    params.deep_merge!(REQUEST_MANUAL_3DS_PARAMS) if should_setup_future_usage && !upi_autopay && chargeable.country == Compliance::Countries::IND.alpha2

    # An off-session charge has no buyer to challenge, so the flag only applies to
    # customer-present intents; Stripe is left to decide on the rest. Card options are
    # legal only on an intent that offers card, which is what card_scoped? checks.
    params.deep_merge!(Checkout::ThreeDSecure::REQUEST_PARAMS) if !off_session && !upi_autopay && Checkout::ThreeDSecure.request?(three_d_secure_seller(merchant_account, seller)) && Checkout::ThreeDSecure.card_scoped?(params)

    if statement_description
      statement_description = statement_description.gsub(%r{[^A-Z0-9./\s]}i, "").to_s.strip[0...22]
      params[:statement_descriptor_suffix] = statement_description if statement_description.present?
    end

    with_stripe_error_handler do
      stripe_options = {}
      stripe_options[:stripe_version] = StripeFxQuote::API_VERSION if stripe_fx_quote_id.present?
      stripe_options[:idempotency_key] = idempotency_key if idempotency_key.present?

      if merchant_migrated? merchant_account
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end
        # Stripe caps a direct charge's application fee at the collected amount, so an exactly
        # zero seller balance is valid. It does reject an application fee above the charge, which
        # is the negative-proceeds case we must stop before submitting the PaymentIntent.
        StripeIntentChargeRouting.validate_seller_proceeds!(merchant_account:, amount_cents: charge_amount_cents, amount_for_gumroad_cents: charge_gumroad_amount_cents, currency: charge_currency, reference:)
        params[:application_fee_amount] = charge_gumroad_amount_cents
        stripe_options[:stripe_account] = merchant_account.charge_processor_merchant_id
      elsif merchant_account.user
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end
        # On very small totals our fixed fee components can meet or exceed the whole charge,
        # making this seller transfer amount zero or negative. Stripe deterministically rejects
        # that with `parameter_invalid_integer` on `transfer_data[amount]` BEFORE the card
        # attaches, which buyers saw as an unexplained "temporary problem" error. Fail fast with
        # a clear buyer-facing error instead of submitting a request we know Stripe will refuse.
        seller_transfer_amount_cents = charge_amount_cents - charge_gumroad_amount_cents
        StripeIntentChargeRouting.validate_seller_proceeds!(merchant_account:, amount_cents: charge_amount_cents, amount_for_gumroad_cents: charge_gumroad_amount_cents, currency: charge_currency, reference:)
        params[:transfer_data] = {
          destination: merchant_account.charge_processor_merchant_id,
          amount: seller_transfer_amount_cents
        }
      end

      payment_intent = create_payment_intent!(params, stripe_options, ask_buyer_when_bank_requires:)
      next payment_intent if payment_intent.is_a?(StripeChargeIntent::Unconfirmed)

      begin
        payment_intent.confirm if payment_intent.status == StripeIntentStatus::REQUIRES_CONFIRMATION
        StripeChargeIntent.new(payment_intent:, merchant_account:)
      rescue ChargeProcessorUnavailableError, Stripe::APIConnectionError, Stripe::APIError
        raise unless ask_buyer_when_bank_requires && payment_intent.id.present?

        StripeChargeIntent::Unconfirmed.new(payment_intent.id)
      end
    end
  end

  def confirm_payment_intent!(merchant_account, charge_intent_id)
    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end
        payment_intent = Stripe::PaymentIntent.retrieve(charge_intent_id, { stripe_account: merchant_account.charge_processor_merchant_id })
      else
        payment_intent = Stripe::PaymentIntent.retrieve(charge_intent_id)
      end

      payment_intent.confirm unless payment_intent.status == StripeIntentStatus::SUCCESS

      StripeChargeIntent.new(payment_intent:, merchant_account:)
    end
  end

  # If payment intent is in cancelable state, cancels the payment intent. Otherwise, raises a ChargeProcessorError.
  def cancel_payment_intent!(merchant_account, charge_intent_id)
    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end
        payment_intent = Stripe::PaymentIntent.retrieve(charge_intent_id, { stripe_account: merchant_account.charge_processor_merchant_id })
      else
        payment_intent = Stripe::PaymentIntent.retrieve(charge_intent_id)
      end

      payment_intent.cancel
    end
  end

  # If setup intent is in cancelable state, cancels the setup intent. Otherwise, raises a ChargeProcessorError.
  def cancel_setup_intent!(merchant_account, setup_intent_id)
    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        if merchant_account.charge_processor_merchant_id.blank?
          raise "Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} "\
              "but has no Charge Processor Merchant ID."
        end
        payment_intent = Stripe::SetupIntent.retrieve(setup_intent_id, { stripe_account: merchant_account.charge_processor_merchant_id })
      else
        payment_intent = Stripe::SetupIntent.retrieve(setup_intent_id)
      end

      payment_intent.cancel
    end
  end

  # The 3DS flag is scoped per seller. `merchant_account.user` is that seller only when the seller
  # has their own Stripe account: the shared Gumroad merchant account has no user, so reading the
  # flag off the account alone silently skips the request on these paths. Callers pass the seller
  # the charge belongs to; the account user stays the fallback for callers that do not.
  private def three_d_secure_seller(merchant_account, seller)
    seller || merchant_account.user
  end

  # The newest destination refund on the seller's charge belongs to this refund only when no other
  # refund landed after it, so a refund that reversed the transfer is paired through its reversal.
  private def destination_payment_refund_for(refund, destination_transfer, stripe_destination_payment, destination_payment_refund_id = nil)
    if destination_payment_refund_id.nil?
      return stripe_destination_payment.refunds.first if refund[:transfer_reversal].blank?

      reversal_id = self.class.transfer_reversal_id(refund)
      reversal = destination_transfer[:reversals]&.find { _1.id == reversal_id } ||
        Stripe::Transfer.retrieve_reversal(destination_transfer.id, reversal_id)
      destination_payment_refund_id = reversal[:destination_payment_refund]
    end
    destination_payment_refund_id = destination_payment_refund_id.id if destination_payment_refund_id.respond_to?(:id)
    return stripe_destination_payment.refunds.first if destination_payment_refund_id.blank?

    stripe_destination_payment.refunds.find { _1.id == destination_payment_refund_id } ||
      Stripe::Refund.retrieve({ id: destination_payment_refund_id, expand: %w[balance_transaction] },
                              { stripe_account: destination_transfer.destination })
  end

  def get_refund(refund_id, merchant_account: nil, destination_payment_refund_id: nil, for_external_refund: false)
    with_stripe_error_handler do
      if merchant_migrated? merchant_account
        begin
          refund = Stripe::Refund.retrieve({ id: refund_id, expand: %w[balance_transaction] }, { stripe_account: merchant_account.charge_processor_merchant_id })
          charge = Stripe::Charge.retrieve({ id: refund.charge, expand: %w[balance_transaction application_fee.refunds.data.balance_transaction] },
                                           { stripe_account: merchant_account.charge_processor_merchant_id })
        rescue StandardError => e
          Rails.logger.error("Falling back to retrieving refund from Gumroad due to #{e.inspect}")
          refund = Stripe::Refund.retrieve(id: refund_id, expand: %w[balance_transaction])
          charge = Stripe::Charge.retrieve(id: refund.charge, expand: %w[balance_transaction application_fee.refunds.data.balance_transaction])
        end
      else
        refund = Stripe::Refund.retrieve(id: refund_id, expand: %w[balance_transaction])
        charge = Stripe::Charge.retrieve(id: refund.charge, expand: %w[balance_transaction application_fee.refunds.data.balance_transaction])
      end

      destination = charge.destination
      if destination
        check_external_refund_fee!(charge) if for_external_refund
        application_fee_refund = charge.application_fee.refunds.first if charge.application_fee
        destination_transfer = Stripe::Transfer.retrieve(id: charge.transfer)
        stripe_destination_payment = Stripe::Charge.retrieve({ id: destination_transfer.destination_payment,
                                                               expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                             { stripe_account: destination_transfer.destination })
        check_external_refund_fee!(stripe_destination_payment) if for_external_refund
        destination_payment_application_fee_refund = stripe_destination_payment.application_fee.refunds.first if stripe_destination_payment.application_fee
        # Stripe does not link a fee refund to its refund. Pairing the destination refund while both
        # fee legs are used mixes the older seller amount with the newer fee credit.
        destination_payment_refund = if application_fee_refund.try(:balance_transaction) && destination_payment_application_fee_refund
          stripe_destination_payment.refunds.first
        else
          destination_payment_refund_for(refund, destination_transfer, stripe_destination_payment, destination_payment_refund_id)
        end
        if destination_payment_refund
          balance_transaction_id = destination_payment_refund.balance_transaction
          if balance_transaction_id.is_a?(String)
            destination_payment_refund_balance_transaction = Stripe::BalanceTransaction.retrieve(id: balance_transaction_id)
          else
            destination_payment_refund_balance_transaction = balance_transaction_id
          end
        end

        # Reverse the same way the charge was recorded. The account's currency is only needed for
        # that case, so pay for the lookup exactly then.
        if stripe_destination_payment.balance_transaction.nil?
          refund_merchant_account_currency = (merchant_account || merchant_account_for_transfer_group(charge.transfer_group))&.currency
          destination_payment_uncredited = StripeCharge.destination_payment_permanently_uncredited?(
            stripe_destination_payment, merchant_account_currency: refund_merchant_account_currency
          )
        end
      end
      StripeChargeRefund.new(charge, refund, destination_payment_refund,
                             refund.balance_transaction,
                             application_fee_refund.try(:balance_transaction),
                             destination_payment_refund_balance_transaction,
                             destination_payment_application_fee_refund,
                             destination_payment_uncredited: destination_payment_uncredited.present?,
                             merchant_account_currency: refund_merchant_account_currency)
    end
  end

  def refund!(charge_id, amount_cents: nil, merchant_account: nil, reverse_transfer: true, is_for_fraud: nil, cap_to_unrefunded_amount: false, **_args)
    if merchant_migrated? merchant_account
      begin
        stripe_charge = Stripe::Charge.retrieve({ id: charge_id }, { stripe_account: merchant_account.charge_processor_merchant_id })
      rescue StandardError => e
        Rails.logger.error "Falling back to retrieve from Gumroad account due to #{e.inspect}"
        stripe_charge = Stripe::Charge.retrieve(charge_id)
      end
    else
      stripe_charge = Stripe::Charge.retrieve(charge_id)
    end

    params = {
      charge: charge_id
    }
    # amount_cents is canonical USD, so only a USD charge's remaining amount is comparable.
    if amount_cents.present? && cap_to_unrefunded_amount && stripe_charge.currency.to_s.casecmp?(Currency::USD)
      # A sibling on the same combined charge may already have taken more than its local share
      # (split rounding, or a refund booked elsewhere); refund what is left rather than fail.
      unrefunded_cents = stripe_charge.amount.to_i - stripe_charge.amount_refunded.to_i
      raise ChargeProcessorAlreadyRefundedError.new("Stripe charge #{charge_id} has nothing left to refund") if unrefunded_cents <= 0
      if amount_cents > unrefunded_cents
        ErrorNotifier.notify("Combined-charge refund capped to the charge's unrefunded amount",
                             context: { charge_id:, requested_cents: amount_cents, unrefunded_cents: })
        amount_cents = unrefunded_cents
      end
    end
    params[:amount] = amount_cents if amount_cents.present?
    # Stripe adds fraudulent refunds to Radar's blocklists, including shared test cards.
    params[:reason] = REFUND_REASON_FRAUDULENT if is_for_fraud.present? && stripe_charge.livemode

    # For Stripe-Connect:
    # Charges (which have a destination):
    # 1. Reverse the transfer that put the money into the creators account
    # 2. Refund Gumroad's fee to the creator
    # We don't reverse the transfer when refunding VAT to the customer,
    # as VAT amount is held by gumroad and not credited to the creator at the time of original charge.
    if stripe_charge.destination && reverse_transfer
      params[:reverse_transfer] = true
      params[:refund_application_fee] = true
    end

    if merchant_migrated? merchant_account
      begin
        params[:refund_application_fee] = false
        stripe_refund = Stripe::Refund.create(params, stripe_account: merchant_account.charge_processor_merchant_id)
      rescue StandardError => e
        Rails.logger.error "Falling back to retrieve from Gumroad account due to #{e.inspect}"
        stripe_refund = Stripe::Refund.create(params)
      end
    else
      stripe_refund = Stripe::Refund.create(params)
    end

    get_refund(stripe_refund.id, merchant_account:)
  rescue Stripe::InvalidRequestError => e
    raise ChargeProcessorAlreadyRefundedError.new("Stripe charge was already refunded. Stripe response: #{e.message}", original_error: e) unless e.message[/already been refunded/].nil?

    # Refunds of bank-transfer payment methods (iDEAL, Bancontact, ACH) and of the Alipay
    # wallet are rejected immediately when the Stripe balance can't cover them — unlike card
    # refunds, which Stripe queues until the balance recovers. Surface that as its own error so
    # the person refunding sees an actionable message instead of a silent failure.
    raise ChargeProcessorInsufficientFundsError.new("Stripe balance has insufficient funds to refund this charge. Stripe response: #{e.message}", original_error: e) if e.code == "balance_insufficient" || e.message[/insufficient.*(funds|balance)/i]

    raise ChargeProcessorInvalidRequestError.new(original_error: e)
  rescue Stripe::APIConnectionError, Stripe::APIError => e
    raise ChargeProcessorUnavailableError.new("Stripe error while refunding a charge: #{e.message}", original_error: e)
  end

  # A refund made outside the app may not have passed reverse_transfer. The returned charge_refund is
  # paired with the reversal's destination refund, so the seller debit equals the reversal.
  def reverse_transfer_for_external_refund(charge_refund, merchant_account:)
    charge_refund, outcome = find_or_create_external_refund_reversal(charge_refund, merchant_account:)
    # get_refund pairs the destination refund by id but reads the newest application-fee refund,
    # so with more than one the seller debit could come from an unrelated fee refund.
    if %i[reversed_by_stripe reversed_by_gumroad].include?(outcome) && self.class.application_fee_refund_count(charge_refund.charge) > 1
      outcome = :reversal_unpaired
    end
    [charge_refund, outcome]
  end

  def self.application_fee_refund_count(charge)
    fee = charge[:application_fee]
    fee.is_a?(Stripe::StripeObject) ? Array(fee[:refunds]&.data).size : 0
  end

  def find_or_create_external_refund_reversal(charge_refund, merchant_account:)
    charge = charge_refund.charge
    return [charge_refund, :no_transfer] if charge[:destination].blank? || charge[:transfer].blank?

    # Stripe reversed the transfer with this refund. Re-read its destination refund: the newest refund on
    # the seller's charge may belong to a different refund.
    if charge_refund.refund[:transfer_reversal].present?
      reversal = Stripe::Transfer.retrieve_reversal(charge[:transfer], self.class.transfer_reversal_id(charge_refund.refund))
      return [charge_refund, :reversal_unpaired] if reversal[:destination_payment_refund].blank?

      return [get_refund(charge_refund.id, merchant_account:, destination_payment_refund_id: reversal[:destination_payment_refund], for_external_refund: true), :reversed_by_stripe]
    end

    refund_id = charge_refund.id
    transfer = Stripe::Transfer.retrieve(charge[:transfer])
    reversal = nil
    outcome = :reversed_by_gumroad
    self.class.each_refund_fee_reversal(Stripe::Transfer.list_reversals(transfer.id, { limit: 100 })) do |existing|
      if existing[:source_refund] == refund_id
        reversal = existing
        outcome = :reversed_by_stripe
        break
      end
      reversal ||= existing if self.class.external_refund_reversal_for?(existing, refund_id)
    end

    unless reversal
      remaining = transfer.amount - transfer.amount_reversed
      # Stripe's own reverse_transfer is proportional to the refunded share of the charge.
      amount = (charge_refund.refund[:amount] * transfer.amount / charge.amount.to_r).round
      amount = remaining if amount - remaining == 1
      return [charge_refund, :not_reversible] unless amount.positive? && amount <= remaining
      # get_refund(for_external_refund: true) already refuses a charge with an application fee; this
      # guard only keeps money from moving if that check changes.
      return [charge_refund, :fee_refund_unpaired] if self.class.application_fee_refund_count(charge) > 0

      begin
        reversal = Stripe::Transfer.create_reversal(
          transfer.id,
          { amount:, refund_application_fee: true, metadata: { EXTERNAL_REFUND_REVERSAL_METADATA_KEY => refund_id } },
          { idempotency_key: "external_refund_reversal_#{refund_id}" }
        )
      rescue Stripe::InvalidRequestError => e
        Rails.logger.error("External refund #{refund_id}: reversal of transfer #{transfer.id} refused: #{e.message}")
        return [charge_refund, :not_reversible]
      end
    end

    # The seller debit has to come from this refund's own reversal; a reversal that does not name its
    # destination refund would resolve to the newest one on the charge, so book nothing and alert.
    return [charge_refund, :reversal_unpaired] if reversal[:destination_payment_refund].blank?

    [get_refund(refund_id, merchant_account:, destination_payment_refund_id: reversal[:destination_payment_refund], for_external_refund: true), outcome]
  end

  private def check_external_refund_fee!(charge)
    # Stripe exposes no refund-to-fee-refund identity, even for a singleton fee-refund list.
    return if charge[:application_fee].blank? && charge[:application_fee_amount].to_i.zero?

    raise UnmatchedApplicationFeeRefundError, "Application fee refund requires manual reconciliation"
  end

  def self.external_refund_reversal_for?(reversal, refund_id)
    metadata = reversal[:metadata]
    return false if metadata.blank?

    (metadata[EXTERNAL_REFUND_REVERSAL_METADATA_KEY.to_sym] || metadata[EXTERNAL_REFUND_REVERSAL_METADATA_KEY]).to_s == refund_id
  end

  def self.transfer_reversal_id(refund)
    transfer_reversal = refund[:transfer_reversal]
    transfer_reversal.respond_to?(:id) ? transfer_reversal.id : transfer_reversal.to_s
  end

  def self.debit_stripe_account_for_refund_fee(credit:, collect: true)
    return unless credit.present?
    return if credit.amount_cents == 0
    return unless credit.merchant_account&.charge_processor_merchant_id.present?
    return unless credit.merchant_account.holder_of_funds == HolderOfFunds::STRIPE
    refund = credit.fee_retention_refund
    return if refund.blank?
    return if refund.fee_retention_written_off_at.present?
    return recorded_refund_fee_collection(credit:) if refund.debited_stripe_transfer.present?
    return adopt_existing_refund_fee_collection(credit:) unless collect
    # US Gumroad-managed accounts cannot reverse payout transfers; collect with the same
    # grouped account debit used when a non-US reversal is no longer supported.
    return debit_refund_fee_from_account(credit:) if credit.merchant_account.country == Compliance::Countries::USA.alpha2

    stripe_account_id = credit.merchant_account.charge_processor_merchant_id
    usd_amount_cents = credit.amount_cents.abs

    # The fee being recovered (credit.amount_cents) is always in USD cents, but Stripe
    # transfer reversals are denominated in the transfer's own currency. Internal payout
    # transfers are created in USD, while older sale transfers to these non-US
    # Gumroad-managed accounts may be in the account's local currency (see the note in
    # debit_stripe_account_for_australia_backtaxes, which handles the same situation).
    # Convert the owed USD amount into each candidate transfer's currency before comparing
    # against its remaining balance and before reversing — otherwise we would reverse the
    # raw USD figure in a foreign currency, debiting the creator the wrong amount.
    amount_to_reverse_for = ->(transfer) { usd_cents_to_currency(transfer.currency, usd_amount_cents) }

    already_pinned_id = refund.fee_retention_source_transfer
    observed_pin = already_pinned_id
    transfer_reversal = nil
    transfer = nil
    if already_pinned_id.present?
      # Fail closed on retrieve errors: a lost successful reversal must be looked
      # up on this pin, not skipped for a second collection on another transfer.
      transfer = Stripe::Transfer.retrieve(already_pinned_id)
      transfer_reversal = existing_refund_fee_reversal(transfer.id, refund.id)
      unless transfer_reversal || transfer.amount - transfer.amount_reversed > amount_to_reverse_for.call(transfer)
        grouped_debit = existing_refund_fee_grouped_debit(refund, stripe_account_id)
        return adopt_refund_fee_grouped_debit!(refund, grouped_debit) if grouped_debit

        transfer = nil
      end
    end
    lookup_error = nil
    unless transfer
      transfer, lookup_error = find_refund_fee_transfer(credit:, amount_to_reverse_for:)
    end
    unless transfer
      collected = adopt_existing_refund_fee_collection(credit:)
      return collected if collected
      raise lookup_error if lookup_error
      # A pin can belong to an in-flight collection. Leave it for reconciliation.
      return if already_pinned_id.present?

      raise NoRefundFeeTransferError, "No reversible transfer for refund fee retention"
    end

    refused_reversals = 0
    begin
      refund.with_lock do
        refund.reload
        return if refund.fee_retention_written_off_at.present?
        return recorded_refund_fee_collection(credit:) if refund.debited_stripe_transfer.present?
        current_pin = refund.fee_retention_source_transfer
        if current_pin.present? && current_pin != observed_pin
          return
        end
        if current_pin != transfer.id
          refund.fee_retention_source_transfer = transfer.id
          refund.save!
        end
      end

      transfer_reversal ||= Stripe::Transfer.create_reversal(
        transfer.id,
        { amount: amount_to_reverse_for.call(transfer), metadata: { refund_id: refund.id.to_s } },
        { idempotency_key: refund_fee_retention_reversal_key(refund, transfer.id) }
      )
    rescue Stripe::InvalidRequestError => error
      return debit_refund_fee_from_account(credit:) if error.message.match?(/no longer supported/i)
      raise unless error.message.match?(REFUND_FEE_REVERSAL_CAPACITY_ERROR)

      refused_reversals += 1
      raise error if refused_reversals >= MAX_REFUND_FEE_REVERSAL_TRANSFERS

      # The pin only moves once Stripe shows no reversal of this refund on it; a failed lookup raises.
      observed_pin = transfer.id
      transfer_reversal = existing_refund_fee_reversal(transfer.id, refund.id)
      unless transfer_reversal
        # A refused transfer stays out: its refreshed remaining capacity no longer fits the fee.
        transfer, = find_refund_fee_transfer(credit:, amount_to_reverse_for:)
        raise error unless transfer

        retry
      end
    end
    refund.debited_stripe_transfer = transfer_reversal.id
    refund.save!
    record_reversal_collected_cents!(refund, transfer_reversal, stripe_account_id)
  end

  # Returns [transfer, lookup_error]; lookup_error is the last failed internal-transfer retrieve.
  def self.find_refund_fee_transfer(credit:, amount_to_reverse_for:)
    stripe_account_id = credit.merchant_account.charge_processor_merchant_id
    reversible = ->(tr) { tr.amount - tr.amount_reversed > amount_to_reverse_for.call(tr) }

    # First, try and reverse an internal transfer made from gumroad platform account
    # to the connect account, if possible.
    transfer_ids = credit.user.payments.completed
                         .where(stripe_connect_account_id: stripe_account_id)
                         .order(:created_at)
                         .pluck(:stripe_internal_transfer_id)
    lookup_error = nil
    transfers = transfer_ids.compact_blank.lazy.filter_map do |tr_id|
      Stripe::Transfer.retrieve(tr_id)
    rescue StandardError => error
      lookup_error = error
      nil
    end
    transfer = transfers.find(&reversible)
    unless transfer
      # Recent sale transfers must remain available for buyer refunds.
      params = { destination: stripe_account_id, created: { lt: 120.days.ago.to_i }, limit: 100 }
      loop do
        # Stripe list pages are ListObjects: the rows are on #data, and Enumerable has no #last.
        page = Stripe::Transfer.list(**params)
        transfer = page.find(&reversible)
        break if transfer || page.count < params[:limit]

        params[:starting_after] = page.data.last.id
      end
    end
    [transfer, lookup_error]
  end

  def self.debit_refund_fee_from_account(credit:)
    refund = credit.fee_retention_refund
    return recorded_refund_fee_collection(credit:) if refund.debited_stripe_transfer.present?

    merchant_account = credit.merchant_account
    stripe_account_id = merchant_account.charge_processor_merchant_id
    transfer_group = refund_fee_retention_transfer_group(refund)
    # The lookup survives Stripe's idempotency-key expiry if the debit was never recorded locally.
    transfer = Stripe::Transfer.list({ transfer_group:, limit: 1 }, { stripe_account: stripe_account_id }).first
    transfer ||= Stripe::Transfer.create({ amount: usd_cents_to_currency(merchant_account.currency, credit.amount_cents.abs),
                                           currency: merchant_account.currency,
                                           destination: STRIPE_PLATFORM_ACCOUNT_ID,
                                           transfer_group:, metadata: { refund_id: refund.id } },
                                         { stripe_account: stripe_account_id, idempotency_key: transfer_group })
    refund.debited_stripe_transfer = transfer.id
    refund.fee_retention_collected_cents = transfer.amount
    refund.save!
    transfer.amount
  end

  def self.refund_fee_retention_transfer_group(refund)
    "refund_fee_retention_#{refund.id}"
  end

  def self.refund_fee_retention_reversal_key(refund, transfer_id)
    "refund_fee_retention_reversal_#{refund.id}_#{transfer_id}"
  end

  def self.adopt_existing_refund_fee_collection(credit:)
    refund = credit.fee_retention_refund
    return recorded_refund_fee_collection(credit:) if refund.debited_stripe_transfer.present?

    stripe_account_id = credit.merchant_account.charge_processor_merchant_id
    grouped_debit = existing_refund_fee_grouped_debit(refund, stripe_account_id)
    return adopt_refund_fee_grouped_debit!(refund, grouped_debit) if grouped_debit

    pin = refund.fee_retention_source_transfer
    return if pin.blank?

    # Fail closed on retrieve errors: a lost successful reversal on this pin
    # must be looked up, not treated as "no collection".
    transfer = Stripe::Transfer.retrieve(pin)
    transfer_reversal = existing_refund_fee_reversal(transfer.id, refund.id)
    return if transfer_reversal.blank?

    refund.debited_stripe_transfer = transfer_reversal.id
    refund.save!
    record_reversal_collected_cents!(refund, transfer_reversal, stripe_account_id)
  end

  def self.existing_refund_fee_grouped_debit(refund, stripe_account_id)
    Stripe::Transfer.list(
      { transfer_group: refund_fee_retention_transfer_group(refund), limit: 1 },
      { stripe_account: stripe_account_id }
    ).first
  end

  def self.adopt_refund_fee_grouped_debit!(refund, transfer)
    refund.debited_stripe_transfer = transfer.id
    refund.fee_retention_collected_cents = transfer.amount
    refund.save!
    transfer.amount
  end

  def self.existing_refund_fee_reversal(transfer_id, refund_id)
    return unless transfer_id.present? && refund_id.present?

    expected = refund_id.to_s
    reversals = Stripe::Transfer.list_reversals(transfer_id, { limit: 100 })
    each_refund_fee_reversal(reversals) do |reversal|
      metadata = reversal.try(:metadata)
      next if metadata.blank?
      next unless metadata[:refund_id].to_s == expected || metadata["refund_id"].to_s == expected

      return reversal
    end
    nil
  end

  def self.each_refund_fee_reversal(reversals, &block)
    if reversals.respond_to?(:auto_paging_each)
      reversals.auto_paging_each(&block)
    else
      Array(reversals).each(&block)
    end
  end

  def self.recorded_refund_fee_collection(credit:)
    refund = credit.fee_retention_refund
    return refund.fee_retention_collected_cents if refund.fee_retention_collected_cents.present?

    stripe_account_id = credit.merchant_account.charge_processor_merchant_id
    if refund.fee_retention_source_transfer.present?
      transfer_reversal = Stripe::Transfer.retrieve_reversal(refund.fee_retention_source_transfer, refund.debited_stripe_transfer)
      record_reversal_collected_cents!(refund, transfer_reversal, stripe_account_id)
    else
      transfer = Stripe::Transfer.retrieve(refund.debited_stripe_transfer, { stripe_account: stripe_account_id })
      refund.fee_retention_collected_cents = transfer.amount
      refund.save!
      transfer.amount
    end
  end

  def self.record_reversal_collected_cents!(refund, transfer_reversal, stripe_account_id)
    destination_refund = Stripe::Refund.retrieve(transfer_reversal.destination_payment_refund,
                                                 stripe_account: stripe_account_id)
    destination_balance_transaction = Stripe::BalanceTransaction.retrieve(destination_refund.balance_transaction,
                                                                          stripe_account: stripe_account_id)
    refund.fee_retention_collected_cents = destination_balance_transaction.net.abs
    refund.save!
    refund.fee_retention_collected_cents
  end

  def self.debit_stripe_account_for_australia_backtaxes(credit:)
    return unless credit.present?
    return if credit.amount_cents == 0
    return unless credit.backtax_agreement&.jurisdiction == BacktaxAgreement::Jurisdictions::AUSTRALIA
    backtax_agreement = credit.backtax_agreement
    return if backtax_agreement.collected?

    owed_amount_cents_usd = credit.amount_cents.abs
    # Adjust the amount owed if only a partial amount of reversals completed (due to some Stripe failure)
    owed_amount_cents_usd -= backtax_agreement.backtax_collections.sum(:amount_cents_usd) if backtax_agreement.backtax_collections.size > 0

    unless owed_amount_cents_usd > 0
      backtax_agreement.update!(collected: true)
      return
    end

    if credit.merchant_account.holder_of_funds == HolderOfFunds::GUMROAD
      # No Stripe transfer needed. Record the backtax collection and return.
      ActiveRecord::Base.transaction do
        BacktaxCollection.create!(
          user: credit.user,
          backtax_agreement:,
          amount_cents: owed_amount_cents_usd,
          amount_cents_usd: owed_amount_cents_usd,
          currency: "usd",
          stripe_transfer_id: nil
        )
        backtax_agreement.update!(collected: true)
      end

      return
    end

    return unless credit.merchant_account.holder_of_funds == HolderOfFunds::STRIPE
    return unless credit.merchant_account&.charge_processor_merchant_id.present?

    stripe_currency = credit.merchant_account.currency
    stripe_account_id = credit.merchant_account.charge_processor_merchant_id
    stripe_balance = Stripe::Balance.retrieve({ stripe_account: stripe_account_id })
    stripe_available_object = stripe_balance.available.find { |stripe_object| stripe_object.currency == stripe_currency }
    stripe_pending_object = stripe_balance.pending.find { |stripe_object| stripe_object.currency == stripe_currency }

    stripe_balance_amount = stripe_available_object.amount + stripe_pending_object.amount

    # NOTE on currencies: stripe_balance_amount is denominated in the merchant account's own
    # currency (stripe_currency), while owed_amount_cents_usd is USD. The US branch below
    # compares them directly WITHOUT conversion, which is only correct because a US account's
    # currency here is guaranteed to be "usd":
    #   * Only Gumroad-controlled custom Stripe accounts reach this point — the
    #     holder_of_funds == HolderOfFunds::STRIPE guard above excludes creator-owned Stripe
    #     Connect accounts (see StripeChargeProcessor.holder_of_funds).
    #   * Those accounts get their currency at creation from Country#payout_currency, which
    #     for the US resolves (via Country#default_currency) to USD
    #     (StripeMerchantAccountManager.create_account).
    #   * Afterwards, currency is only ever rewritten together with country from the same
    #     Stripe account object (StripeMerchantAccountManager's account.updated handling),
    #     and Stripe only pays out US accounts in USD, so country == "US" implies
    #     default_currency == "usd".
    # If any of that stops holding, the US branch must convert the owed amount like the
    # else branch does (usd_cents_to_currency) before comparing — otherwise it would compare
    # cents across two different currencies and could debit the wrong amount.
    if credit.merchant_account.country == Compliance::Countries::USA.alpha2
      # Avoid debiting the customer's bank account if they haven't accumulated enough balance in their Gumroad-controlled Stripe account.
      return unless stripe_balance_amount > owed_amount_cents_usd

      # For US Gumroad-controlled Stripe accounts, we can make new debit transfers.
      # So we transfer the taxes owed amount from the creator's Gumroad-controlled Stripe account to Gumroad's Stripe account.
      transfer = Stripe::Transfer.create({ amount: owed_amount_cents_usd, currency: "usd", destination: STRIPE_PLATFORM_ACCOUNT_ID, },
                                         { stripe_account: stripe_account_id })

      ActiveRecord::Base.transaction do
        BacktaxCollection.create!(
          user: credit.user,
          backtax_agreement:,
          amount_cents: owed_amount_cents_usd,
          amount_cents_usd: owed_amount_cents_usd,
          currency: "usd",
          stripe_transfer_id: transfer.id
        )
        backtax_agreement.update!(collected: true)
      end
    else
      # For non-US Gumroad-controlled Stripe accounts, we cannot make new debit transfers.
      # So we look to reverse historical transfers made from Gumroad's Stripe account to the creator's Gumroad-controlled Stripe account.
      # We look to reverse enough transfers to cover the total amount owed.
      #
      # The historical transfers could have been executed in usd, or the Stripe account's currency, depending on when they were executed.
      # The below algorithm will accumulate transfers of the same currency type — enough to cover the amount owed — and reverse them at the end.
      # All transfers to be reversed will have the same currency type, to avoid inaccuracies due to currency conversion.

      # Determine the owed amount in the Stripe account's currency.
      # Then, avoid debiting the customer's bank account if they haven't accumulated enough balance in their Gumroad-controlled Stripe account.
      owed_amount_in_currency = usd_cents_to_currency(stripe_currency, owed_amount_cents_usd)
      return unless stripe_balance_amount > owed_amount_in_currency

      # Determine the stripe balance amount in usd.
      # stripe_balance_amount was summed from the balance entries whose currency is the
      # merchant account's own currency (stripe_currency) a few lines above, so it has to be
      # converted from that currency — passing "usd" here would return the local-currency
      # figure unchanged and treat, say, 84,000 rupees as 84,000 US cents.
      # Reduce that amount by 5%, as a buffer for possible currency conversion inaccuracies.
      # Then, avoid debiting the customer's bank account if they haven't accumulated enough balance in their Gumroad-controlled Stripe account.
      stripe_balance_amount_cents_usd = get_usd_cents(stripe_currency, stripe_balance_amount)
      stripe_balance_amount_cents_usd_reduced_by_five_percent = (stripe_balance_amount_cents_usd - (5.0 / 100) * stripe_balance_amount_cents_usd).round
      return unless stripe_balance_amount_cents_usd_reduced_by_five_percent > owed_amount_cents_usd

      # Each of the `transfers` values below will be an Array of two-element Arrays, like: [["tr_123", 100], ["tr_456", 200], ...]
      # These two-element Arrays represent the transfer ID, and the amount to reverse.
      data = {
        usd: {
          owed: owed_amount_cents_usd,
          transfers: [],
          sum_of_transfer_amounts: 0,
        },
        stripe_currency.to_sym => {
          owed: owed_amount_in_currency,
          transfers: [],
          sum_of_transfer_amounts: 0,
        }
      }

      # First, look for internal transfers made from Gumroad's Stripe account
      # to the creator's Gumroad-controlled Stripe account.
      transfer_ids = credit.user.payments.completed
                           .where(stripe_connect_account_id: stripe_account_id)
                           .order(:created_at)
                           .pluck(:stripe_internal_transfer_id)
      transfer_ids.compact_blank.each do |transfer_id|
        break if data.values.any? { |value| value[:sum_of_transfer_amounts] >= value[:owed] }

        transfer = Stripe::Transfer.retrieve(transfer_id) rescue nil
        calculate_transfer_reversal(transfer, data)
      end

      starting_after = nil
      until data.values.any? { |value| value[:sum_of_transfer_amounts] >= value[:owed] }
        # Next, look for transfers associated with an old purchase.
        # Look for transfers older than 120 days.
        # Disputes and refunds are not allowed after 120 days, so it's safe to reverse such transfers.
        transfers = Stripe::Transfer.list(destination: stripe_account_id, created: { 'lt': 120.days.ago.to_i }, limit: 100, starting_after:)
        break unless transfers.count > 0

        transfers.each do |transfer|
          break if data.values.any? { |value| value[:sum_of_transfer_amounts] >= value[:owed] }

          starting_after = transfer.id
          calculate_transfer_reversal(transfer, data)
        end
      end

      reversal_currency, reversal_data = data.find { |_, value| value[:sum_of_transfer_amounts] >= value[:owed] }
      # Only perform transfers if we can transfer the total amount owed, in full.
      # Avoid making a batch of transfers that would only cover the partial amount owed.
      return unless reversal_currency.present? && reversal_data.present?

      reversal_currency = reversal_currency.to_s

      reversal_data[:transfers].each do |transfer_id, amount_to_reverse|
        transfer_reversal = Stripe::Transfer.create_reversal(transfer_id, { amount: amount_to_reverse })

        BacktaxCollection.create!(
          user: credit.user,
          backtax_agreement:,
          amount_cents: amount_to_reverse,
          amount_cents_usd: get_usd_cents(reversal_currency, amount_to_reverse),
          currency: reversal_currency,
          stripe_transfer_id: transfer_reversal.id
        )
      end

      backtax_agreement.update!(collected: true)
    end
  end

  # Returns the evidence fields left out of the submission (see customer_communication_stripe_file).
  def fight_chargeback(stripe_charge_id, dispute_evidence, merchant_account: nil)
    # Connect charges are direct charges on the seller's account: the dispute, its evidence and
    # every evidence file live there, so each call has to carry that account's context or Stripe
    # answers "no such charge".
    request_options = merchant_migrated?(merchant_account) ? { stripe_account: merchant_account.charge_processor_merchant_id } : {}

    omitted_fields = []
    with_stripe_error_handler do
      charge = request_options.empty? ? Stripe::Charge.retrieve(stripe_charge_id) : Stripe::Charge.retrieve(stripe_charge_id, request_options)
      customer_communication = customer_communication_stripe_file(dispute_evidence, omitted_fields, request_options:)

      evidence = {
        billing_address: dispute_evidence.billing_address,
        customer_email_address: dispute_evidence.customer_email,
        customer_name: dispute_evidence.customer_name,
        customer_purchase_ip: dispute_evidence.customer_purchase_ip,
        product_description: dispute_evidence.product_description,
        receipt: create_dispute_evidence_stripe_file(dispute_evidence.receipt_image, request_options:),
        service_date: dispute_evidence.purchased_at.to_fs(:formatted_date_full_month),
        shipping_address: dispute_evidence.shipping_address,
        shipping_carrier: dispute_evidence.shipping_carrier,
        shipping_date: dispute_evidence.shipped_at&.to_fs(:formatted_date_full_month),
        shipping_tracking_number: dispute_evidence.shipping_tracking_number,
        uncategorized_text: [
          ("The merchant should win the dispute because:\n#{dispute_evidence.reason_for_winning}" if dispute_evidence.reason_for_winning.present?),
          dispute_evidence.uncategorized_text.presence
        ].compact.join("\n\n"),
        access_activity_log: dispute_evidence.access_activity_log,
        cancellation_policy: create_dispute_evidence_stripe_file(dispute_evidence.cancellation_policy_image, request_options:),
        cancellation_policy_disclosure: dispute_evidence.cancellation_policy_disclosure,
        refund_policy: create_dispute_evidence_stripe_file(dispute_evidence.refund_policy_image, request_options:),
        refund_policy_disclosure: dispute_evidence.refund_policy_disclosure,
        cancellation_rebuttal: dispute_evidence.cancellation_rebuttal,
        refund_refusal_explanation: dispute_evidence.refund_refusal_explanation,
        customer_communication:,
      }.compact_blank
      # An empty string CLEARS a field on Stripe (it does not leave it alone), so a seller field left
      # blank would wipe what Stripe drafted, e.g. the refund line on a dispute filed after a refund.

      # Every attempt re-uploads the files and gets fresh Stripe file ids (Stripe does not dedupe
      # file uploads by idempotency key), so the key must cover them: a fixed key with new ids is
      # rejected as reused with different parameters. Stripe itself refuses a second submission,
      # which FightDisputeJob treats as already submitted.
      file_ids = evidence.values_at(:receipt, :cancellation_policy, :refund_policy, :customer_communication).compact
      idempotency_key = "dispute_evidence_#{dispute_evidence.external_id}"
      idempotency_key += "_#{Digest::SHA256.hexdigest(file_ids.join(","))[0, 32]}" if file_ids.any?

      Stripe::Dispute.update(charge.dispute, { evidence: }, request_options.merge(idempotency_key:))
      omitted_fields
    end
  rescue ChargeProcessorInvalidRequestError => e
    # A retry whose earlier submission landed gets "maximum number of evidence submissions";
    # the oversized file fails the same way on every attempt, so this attempt's omissions are
    # what was sent, and FightDisputeJob still has to tell the seller.
    e.omitted_evidence_fields = omitted_fields
    raise
  end

  def holder_of_funds(merchant_account)
    return HolderOfFunds::CREATOR if merchant_account.is_a_stripe_connect_account?
    return HolderOfFunds::STRIPE if merchant_account.user

    HolderOfFunds::GUMROAD
  end

  def self.handle_stripe_event(stripe_event)
    if stripe_event["type"].start_with?("charge.", "payment_intent.payment_failed", "payment_intent.processing", "payment_intent.succeeded") || HANDLED_REFUND_EVENTS.include?(stripe_event["type"])
      handle_stripe_charge_event(stripe_event)
    elsif stripe_event["type"].start_with?("capital.")
      handle_stripe_capital_loan_event(stripe_event)
    elsif stripe_event["type"].start_with?("radar.")
      handle_stripe_radar_event(stripe_event)
    end
  end

  def self.handle_stripe_radar_event(stripe_event)
    StripeChargeRadarProcessor.handle_event(stripe_event)
  end

  def self.handle_stripe_capital_loan_event(stripe_event)
    return unless stripe_event["type"] == "capital.financing_transaction.created"

    data = stripe_event["data"]["object"]
    return unless data["type"].in?(%w(payment reversal))

    currency = data["details"]["currency"]
    merchant_account = MerchantAccount.find_by(charge_processor_merchant_id: data["account"])
    return unless merchant_account&.currency == currency
    return if merchant_account.is_a_stripe_connect_account?
    return if merchant_account.is_managed_by_gumroad?
    return handle_stripe_capital_repayment_return(stripe_event, data, merchant_account) if data["type"] == "reversal"

    stripe_loan_paydown_id = data["id"]
    amount_cents = -data["details"]["total_amount"].to_i
    existing_credit = ApplicationRecord.connected_to(role: :writing) do
      merchant_account.user.credits.find_by("json_data->'$.stripe_loan_paydown_id' = ?", stripe_loan_paydown_id)
    end
    if existing_credit
      # Manual repayments are recorded once; a redelivery only finishes one that never reached the balance.
      return existing_credit.finish_manual_capital_paydown! unless existing_credit.automatic_capital_deduction?

      return existing_credit.apply_financing_paydown!(merchant_account:, amount_cents: capital_withholding_amount_cents(data), currency:,
                                                      reason: data["details"]["reason"])
    end

    if data["details"]["reason"] == "collection" && data["user_facing_description"] == "Forced debit from Stripe Payments"
      Credit.create_for_manual_paydown_on_stripe_loan!(amount_cents:, merchant_account:, stripe_loan_paydown_id:)
    elsif data["details"]["reason"] == Credit::AUTOMATIC_CAPITAL_WITHHOLDING
      deduction = { amount_cents: capital_withholding_amount_cents(data), merchant_account:, stripe_loan_paydown_id:,
                    deducted_at: capital_deduction_time(stripe_event, data) }
      linked_payment_id = (data["details"]["transaction"] || {})["charge"].presence || data["details"]["linked_payment"].presence
      if linked_payment_id
        linked_payment = Stripe::Charge.retrieve(linked_payment_id, { stripe_account: merchant_account.charge_processor_merchant_id })
        linked_transfer_id = linked_payment.source_transfer.presence
        # A blank source must never reach the lookup: it matches unrelated sales with no charge id.
        source_transaction = Stripe::Transfer.retrieve(linked_transfer_id).source_transaction.presence if linked_transfer_id
      end

      if source_transaction
        purchase = capital_withholding_sale(merchant_account.user, source_transaction)
        Credit.create_for_financing_paydown!(purchase:, **deduction, linked_payment_id:, linked_transfer_id:)
      else
        Credit.create_for_account_capital_withholding!(**deduction, linked_payment_id:, linked_transfer_id:)
      end
    elsif data["details"]["reason"].in?(MANUAL_CAPITAL_REPAYMENT_REASONS)
      amount_cents = capital_withholding_amount_cents(data)
      deducted_at = capital_deduction_time(stripe_event, data)
      return unless capital_repayment_paid_from_stripe_balance?(data, amount_cents:, paid_at: deducted_at)

      Credit.create_for_manual_paydown_on_stripe_loan!(amount_cents:, merchant_account:, stripe_loan_paydown_id:, deducted_at:)
    end
  end

  # Stripe returns a repayment when it undoes one, or when a bank debit it had counted as paid fails.
  # Only the first puts money back into the Stripe balance.
  def self.handle_stripe_capital_repayment_return(stripe_event, data, merchant_account)
    amount_cents = -capital_withholding_amount_cents(data)
    returned_at = capital_deduction_time(stripe_event, data)
    return unless capital_return_paid_to_stripe_balance?(data, amount_cents:, returned_at:)

    Credit.create_for_returned_capital_repayment!(amount_cents:, merchant_account:, stripe_loan_paydown_id: data["id"],
                                                  returned_paydown_id: data["details"]["reversed_transaction"], returned_at:)
  end
  private_class_method :handle_stripe_capital_repayment_return

  # A failed bank debit also has a balance transaction for the full amount, cancelled by a "Minimum
  # payment reversal" for the same amount. When the pair and the reason disagree, raise so the event retries.
  def self.capital_return_paid_to_stripe_balance?(data, amount_cents:, returned_at:)
    source = data["legacy_balance_transaction_source"].presence
    balance_transactions = capital_balance_transactions(data, type: "financing_paydown_reversal", around: returned_at)
    cancelling, returned = balance_transactions.partition { _1.description.to_s.start_with?("Minimum payment reversal of ") }
    returned.select! { _1.source.presence == source }
    # Newer loans may name no source on either record, so the amount identifies the return.
    returned.select! { _1.net == amount_cents } unless source

    raise "Capital return #{data["id"]} has no balance transaction yet" if returned.empty?
    raise "Capital return #{data["id"]} matches several balance transactions" if returned.many?
    raise "Capital return #{data["id"]} does not match its balance transaction amount" if returned.first.net != amount_cents

    cancelled = cancelling.any? { _1.net == -amount_cents }
    case data["details"]["reason"]
    when "collection_failure"
      raise "Capital return #{data["id"]} is a failed debit with no cancelling balance transaction yet" unless cancelled
      false
    when "requested_by_user"
      raise "Capital return #{data["id"]} has a cancelling balance transaction" if cancelled
      true
    else raise "Capital return #{data["id"]} has an unknown reason"
    end
  end
  private_class_method :capital_return_paid_to_stripe_balance?

  # Stripe returns nothing when a legacy source is used as a list filter, so search around the time.
  def self.capital_balance_transactions(data, type:, around:)
    created = { gte: around - CAPITAL_REPAYMENT_SEARCH_WINDOW.to_i, lte: around + CAPITAL_REPAYMENT_SEARCH_WINDOW.to_i }
    Stripe::BalanceTransaction.list({ type:, created:, limit: 100 }, { stripe_account: data["account"] }).auto_paging_each
  end
  private_class_method :capital_balance_transactions

  # A seller can repay from her bank or from her Stripe balance, and the event does not say which.
  # Only the balance transaction does. Anything unrecognised raises, so the event retries and is seen.
  def self.capital_repayment_paid_from_stripe_balance?(data, amount_cents:, paid_at:)
    source = data["legacy_balance_transaction_source"].presence
    balance_transactions = capital_balance_transactions(data, type: "financing_paydown", around: paid_at)
                           .select { _1.source.presence == source }
    # Newer loans name no source on either record. The amount identifies the repayment, once withholdings from sales are left out.
    balance_transactions.select! { _1.net == amount_cents && !_1.description.to_s.start_with?("Withheld funds from py_") } unless source
    raise "Capital repayment #{data["id"]} has no balance transaction yet" if balance_transactions.empty?
    raise "Capital repayment #{data["id"]} does not match its balance transaction amount" if balance_transactions.any? { _1.net != amount_cents }

    paid_from_stripe_balance = balance_transactions.map do |balance_transaction|
      case balance_transaction.description
      when /\AWithheld funds from pndngpd_/ then false # an external transfer brought this money in
      when /\AFund withheld to pay down / then true
      else raise "Capital repayment #{data["id"]} has an unknown funding source"
      end
    end.uniq
    raise "Capital repayment #{data["id"]} matches balance transactions with different funding" if paid_from_stripe_balance.many?

    paid_from_stripe_balance.first
  end
  private_class_method :capital_repayment_paid_from_stripe_balance?

  # Only a positive integer total is a withholding; anything else would book no debit or add funds.
  def self.capital_withholding_amount_cents(data)
    total_amount = data["details"]["total_amount"]
    raise ArgumentError, "Capital withholding total_amount must be a positive integer" unless total_amount.is_a?(Integer) && total_amount.positive?

    -total_amount
  end
  private_class_method :capital_withholding_amount_cents

  # The financing transaction's own timestamp, else the event's; never when this delivery is processed.
  def self.capital_deduction_time(stripe_event, data)
    timestamp = data["created_at"].nil? ? stripe_event["created"] : data["created_at"]
    timestamp = Integer(timestamp, 10) if timestamp.is_a?(String) && timestamp.match?(/\A\d+\z/)
    raise ArgumentError, "Capital withholding has no valid deduction time" unless timestamp.is_a?(Integer) && timestamp.positive?

    timestamp
  end
  private_class_method :capital_deduction_time

  # The sale link only chooses the balance date, so siblings of one charge are interchangeable
  # when they all succeeded that day. Anything else is left for review rather than guessed.
  def self.capital_withholding_sale(seller, source_transaction)
    sales = seller.sales.where(stripe_transaction_id: source_transaction).order(:id).to_a
    raise "Capital withholding names charge #{source_transaction}, which has no sale for seller #{seller.id}" if sales.empty?
    return sales.first if sales.one?

    succeeded_on = sales.map { _1.succeeded_at&.to_date }
    return sales.first if succeeded_on.all? && succeeded_on.uniq.one?

    raise "Capital withholding charge #{source_transaction} has sales that did not all succeed on one date"
  end
  private_class_method :capital_withholding_sale

  def self.handle_stripe_charge_event(stripe_event)
    event = nil

    if stripe_event["type"] == "charge.failed"
      # Charge events are only useful if we can lookup the original purchase. If a charge fails we do not store the
      # charge id on the purchase and therefore the event cannot be looked up. We catch it here and ignore because of this.
      return
    elsif stripe_event["type"].start_with?("charge.dispute.")
      raise "Stripe Event #{stripe_event['id']} does not contain a 'dispute' object." if stripe_event["data"]["object"]["object"] != "dispute"
      raise "Stripe Event #{stripe_event['id']} has no charge id." if stripe_event["data"]["object"]["charge"].nil?
      raise "Stripe Event #{stripe_event['id']} has no created date." if stripe_event["created"].nil?

      # Ignore events telling us a dispute is closed because the charge was refunded.
      # It is no longer possible for these events to access the Dispute, and in any case the funds were refunded and there's
      # nothing useful for us to communicate upstream about the dispute.
      return if stripe_event["type"] == "charge.dispute.closed" && stripe_event["data"]["object"]["status"] == "charge_refunded"

      stripe_dispute_id = stripe_event["data"]["object"]["id"]
      stripe_connect_account_id = stripe_event["user_id"].present? ? stripe_event["user_id"] : stripe_event["account"]
      stripe_dispute = if stripe_connect_account_id.present? && stripe_connect_account_id != Stripe::Account.retrieve.id
        Stripe::Dispute.retrieve({ id: stripe_dispute_id, expand: %w[balance_transactions] }, { stripe_account: stripe_connect_account_id })
      else
        Stripe::Dispute.retrieve(id: stripe_dispute_id, expand: %w[balance_transactions])
      end

      event = ChargeEvent.new
      event.charge_processor_id = charge_processor_id
      event.charge_event_id = stripe_event["id"]
      event.charge_id = stripe_dispute["charge"]
      event.created_at = DateTime.strptime(stripe_event["created"].to_s, "%s")
      event.comment = stripe_event["type"]
      event.extras = {
        charge_processor_dispute_id: stripe_dispute["id"],
        reason: stripe_dispute["reason"].presence,
        # Carried so the missing-chargeable alert in Purchase::ChargeEventsHandler can tell a
        # dispute on a connected account's own (non-Gumroad) charge apart from a dispute on a
        # Gumroad charge. The refund event builder below has set this since #5420; disputes
        # were left out, which kept Sentry GUMROAD-2 firing ~58/day for sellers' own disputes.
        # The helper filters out Gumroad's own platform account id — storing it here would
        # make the handler treat a genuine platform dispute miss as seller-owned and stay
        # quiet (same reasoning as the refund builder below).
        stripe_connect_account_id: connected_account_id_for_event(stripe_event)
      }

      stripe_charge = if stripe_connect_account_id.present? && stripe_connect_account_id != Stripe::Account.retrieve.id
        Stripe::Charge.retrieve(
          { id: event.charge_id,
            expand: %w[balance_transaction transfer.reversals.data.balance_transaction application_fee.refunds.data.balance_transaction] },
          { stripe_account: stripe_connect_account_id }
        )
      else
        Stripe::Charge.retrieve(
          id: event.charge_id,
          expand: %w[balance_transaction transfer.reversals.data.balance_transaction application_fee.refunds.data.balance_transaction]
        )
      end

      event.charge_reference = get_charge_reference(stripe_charge)

      if stripe_charge.destination
        case stripe_event["type"]
        when "charge.dispute.funds_withdrawn"
          handle_stripe_event_charge_dispute_for_charge_with_destination_funds_widthdrawn(stripe_dispute, stripe_charge, event)
        when "charge.dispute.funds_reinstated"
          handle_stripe_event_charge_dispute_for_charge_with_destination_funds_reinstated(stripe_dispute, stripe_charge, event)
        when "charge.dispute.closed"
          event.type = stripe_dispute.status == "lost" ? ChargeEvent::TYPE_DISPUTE_LOST : ChargeEvent::TYPE_INFORMATIONAL
        else
          event.type = ChargeEvent::TYPE_INFORMATIONAL
        end
      else
        case stripe_event["type"]
        when "charge.dispute.created"
          event.type = ChargeEvent::TYPE_DISPUTE_FORMALIZED
          event.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(stripe_dispute.currency, -1 * stripe_dispute.amount)
        when "charge.dispute.closed"
          case stripe_dispute.status
          when "won", "warning_closed"
            event.type = ChargeEvent::TYPE_DISPUTE_WON
            event.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(stripe_dispute.currency, stripe_dispute.amount)
          when "lost"
            event.type = ChargeEvent::TYPE_DISPUTE_LOST
            book_returned_money_of_lost_dispute(stripe_dispute, stripe_charge, event)
          end
        when "charge.dispute.funds_reinstated"
          event.type = ChargeEvent::TYPE_INFORMATIONAL
          # charge.dispute.closed books a dispute that Stripe decided in the seller's favour.
          book_returned_money_of_lost_dispute(stripe_dispute, stripe_charge, event) if stripe_dispute.status == "lost"
        when "charge.dispute.funds_withdrawn"
          event.type = ChargeEvent::TYPE_INFORMATIONAL
          disputes = Dispute.where(charge_processor_id:, charge_processor_dispute_id: stripe_dispute.id)
          notify_credited_dispute_money_withdrawn(stripe_dispute, stripe_charge, event) if credited_without_returned_money?(stripe_dispute, disputes)
        else
          event.type = ChargeEvent::TYPE_INFORMATIONAL
        end
      end
    elsif stripe_event["type"] == "charge.refund.updated" || HANDLED_REFUND_EVENTS.include?(stripe_event["type"])
      # Stripe deprecated charge.refund.updated in favor of the refund.* family. Both event
      # shapes carry a Refund object as data.object, so one builder covers old and new
      # subscriptions. The webhook endpoint should subscribe to refund.updated +
      # refund.failed only (see HANDLED_REFUND_EVENTS for why refund.created must stay out);
      # charge.refund.updated is kept for endpoints that still deliver it.
      event = ChargeEvent.new
      event.charge_processor_id = charge_processor_id
      event.charge_event_id = stripe_event["id"]
      event.charge_id = stripe_event["data"]["object"]["charge"]
      event.refund_id = stripe_event["data"]["object"]["id"]
      event.processor_payment_intent_id = stripe_event["data"]["object"]["payment_intent"]
      event.created_at = DateTime.strptime(stripe_event["created"].to_s, "%s")
      event.comment = stripe_event["type"]
      event.extras = {
        refund_status: stripe_event["data"]["object"]["status"],
        refunded_amount_cents: stripe_event["data"]["object"]["amount"],
        refund_reason: stripe_event["data"]["object"]["reason"],
        refund_failure_reason: stripe_event["data"]["object"]["failure_reason"],
        # Present only on events delivered via the Connect webhook endpoint: the connected
        # account the refund belongs to ("user_id" is the same field on older API versions).
        # Connected accounts send refund events for all of the seller's Stripe activity,
        # including non-Gumroad sales, so the event handler uses this to silently ignore —
        # rather than alert on — refunds that match no Gumroad charge. Gumroad's own platform
        # account id must not be stored here: StripeEventHandler routes events whose account
        # IS the platform through the Gumroad path, where every refund belongs to a Gumroad
        # charge and a miss must alert. Storing the platform id would make the handler treat
        # such a miss as seller-owned activity and suppress the alert.
        stripe_connect_account_id: connected_account_id_for_event(stripe_event),
      }
      # A refund that fails after Stripe accepted it (asynchronous bank-transfer refunds —
      # iDEAL, Bancontact, ACH — can be returned by the buyer's bank days later) needs its
      # own handling: the money came back to our Stripe balance and the buyer was NOT made
      # whole, so the canonical refund/balance records must be unwound. The same applies
      # to a "canceled" refund — Stripe documents canceling a pending refund as a terminal
      # outcome that returns the money to the platform balance, and it arrives only as a
      # refund.updated carrying that status (there is no refund.canceled event type).
      # refund.updated can also carry the failed status (e.g. when the failure and a
      # metadata update coalesce), so route on the status, not only on the event name.
      event.type = if stripe_event["type"] == "refund.failed" ||
                      Refund::TERMINAL_FAILURE_STATUSES.include?(stripe_event["data"]["object"]["status"])
        ChargeEvent::TYPE_REFUND_FAILED
      else
        ChargeEvent::TYPE_CHARGE_REFUND_UPDATED
      end
    elsif stripe_event["type"].start_with?("charge.")
      raise "Stripe Event #{stripe_event['id']} does not contain a 'charge' object." if stripe_event["data"]["object"]["object"] != "charge"

      # Charge events that have the twitter_username field set have been created on stripe by Twitter, and we do not
      # know about the purchase when the initial success event (charge.succeeded) is communicated to us about them.
      # Ignore them because of this. Note: We will receive a charge.captured event when the charge is captured and
      # we will know about the purchase at that point.
      return if stripe_event["type"] == "charge.succeeded" && stripe_event["data"]["object"]["metadata"]["twitter_username"].present?

      raise "Stripe Event #{stripe_event['id']} has no charge id." if stripe_event["data"]["object"]["id"].nil?
      raise "Stripe Event #{stripe_event['id']} has no created date." if stripe_event["created"].nil?

      event = ChargeEvent.new
      event.charge_processor_id = charge_processor_id
      event.charge_event_id = stripe_event["id"]
      event.charge_id = stripe_event["data"]["object"]["id"]
      event.processor_payment_intent_id = stripe_event["data"]["object"]["payment_intent"]
      event.charge_reference = get_charge_reference(stripe_event["data"]["object"])
      event.created_at = DateTime.strptime(stripe_event["created"].to_s, "%s")
      event.comment = stripe_event["type"]
      # Recurring charges on Indian cards go into processing state for 26 hours as per RBI guidelines.
      # We keep the corresponding purchase in progress on our end for that duration, and transition it
      # to success/fail when we receive the respective webhook.
      event.type = if stripe_event["type"] == "charge.succeeded"
        ChargeEvent::TYPE_CHARGE_SUCCEEDED
      else
        ChargeEvent::TYPE_INFORMATIONAL
      end
    elsif stripe_event["type"].starts_with?("payment_intent.payment_failed")
      raise "Stripe Event #{stripe_event['id']} does not contain a 'payment_intent' object." if stripe_event["data"]["object"]["object"] != "payment_intent"

      event = ChargeEvent.new
      event.charge_processor_id = charge_processor_id
      event.charge_event_id = stripe_event["id"]
      event.processor_payment_intent_id = stripe_event["data"]["object"]["id"]
      event.charge_reference = get_charge_reference(stripe_event["data"]["object"])
      event.created_at = DateTime.strptime(stripe_event["created"].to_s, "%s")
      event.comment = stripe_event["type"]
      event.type = ChargeEvent::TYPE_PAYMENT_INTENT_FAILED
      # Payment methods that fail asynchronously (Cash App Pay, Link, ACH Direct Debit) never raise
      # a Stripe::CardError at confirm time — the only place their decline reason exists is this
      # webhook's last_payment_error. Carry it on the event so the purchase-failure transition can
      # persist it to purchases.stripe_error_code the same way the synchronous confirm path does.
      # Without this, failed async purchases have no error code in the database, which blinds
      # failure monitoring and support tooling even though the money flow is correct.
      last_payment_error = stripe_event["data"]["object"]["last_payment_error"]
      if last_payment_error.present?
        error_code = error_code_from_last_payment_error(last_payment_error)
        # Merge rather than assign so any extras set earlier for this event (none today, but
        # handle_event_informational! reads other keys like fee_cents) are never silently dropped,
        # and skip entirely when Stripe sent an error object with no usable code.
        event.extras = (event.extras || {}).merge("stripe_error_code" => error_code) if error_code.present?
      end
    elsif PAYMENT_INTENT_LIFECYCLE_EVENTS.include?(stripe_event["type"])
      raise "Stripe Event #{stripe_event['id']} does not contain a 'payment_intent' object." if stripe_event["data"]["object"]["object"] != "payment_intent"

      payment_intent = stripe_event["data"]["object"]
      event = ChargeEvent.new
      event.charge_processor_id = charge_processor_id
      event.charge_event_id = stripe_event["id"]
      event.charge_id = payment_intent["latest_charge"]
      event.processor_payment_intent_id = payment_intent["id"]
      event.charge_reference = get_charge_reference(payment_intent)
      event.created_at = DateTime.strptime(stripe_event["created"].to_s, "%s")
      event.comment = stripe_event["type"]
      event.type = stripe_event["type"] == "payment_intent.succeeded" ? ChargeEvent::TYPE_PAYMENT_INTENT_SUCCEEDED : ChargeEvent::TYPE_PAYMENT_INTENT_PROCESSING

      chargeable = Charge::Chargeable.find_by_stripe_event(event)
      membership_approval = event.type == ChargeEvent::TYPE_PAYMENT_INTENT_SUCCEEDED &&
        chargeable.is_a?(Purchase) && chargeable.in_progress? && chargeable.membership_card_action &&
        event.processor_payment_intent_id.present? && event.processor_payment_intent_id == chargeable.processor_payment_intent_id
      return unless membership_approval || (chargeable.is_a?(Charge) && chargeable.client_confirmed?)
      return if ProcessedStripeEvent.processed?(stripe_event["id"])
    end

    ChargeProcessor.handle_event(event) unless event.nil?

    ProcessedStripeEvent.record!(stripe_event["id"], event_type: stripe_event["type"]) if event && PAYMENT_INTENT_LIFECYCLE_EVENTS.include?(stripe_event["type"])
  end

  # Builds a Gumroad error code from a failed PaymentIntent's `last_payment_error`, mirroring the
  # shape the synchronous confirm path produces (see StripeErrorHandler#get_card_error_details):
  # Stripe's error `code`, with the more specific `decline_code` appended when one is present.
  # Examples:
  # | Stripe's error code             | Stripe's decline code | Gumroad's error code                              |
  # | :------------------------------ | :-------------------- | :------------------------------------------------ |
  # | card_declined                   | generic_decline       | card_declined_generic_decline                      |
  # | payment_method_provider_decline | insufficient_funds    | payment_method_provider_decline_insufficient_funds |
  # | incorrect_cvc                   |                       | incorrect_cvc                                      |
  # Falls back to the error `type` (e.g. "card_error") when Stripe sends no code at all.
  def self.error_code_from_last_payment_error(last_payment_error)
    error_code = last_payment_error["code"].presence || last_payment_error["type"]
    return if error_code.blank?

    decline_code = last_payment_error["decline_code"]
    error_code += "_#{decline_code}" if decline_code.present? && decline_code != error_code
    error_code
  end

  # Returns the connected Stripe account id a webhook event was delivered for, or nil when the
  # event actually belongs to Gumroad's own platform account. StripeEventHandler treats an
  # account id equal to STRIPE_PLATFORM_ACCOUNT_ID the same as no account id at all (both are
  # routed through the Gumroad path), so the event's extras must mirror that: only a
  # genuinely connected account id means "this refund or dispute could be the seller's own
  # non-Gumroad Stripe activity". Storing the platform id here would make the
  # missing-chargeable alert in Purchase::ChargeEventsHandler wrongly suppress platform
  # refund/dispute failures.
  def self.connected_account_id_for_event(stripe_event)
    account_id = stripe_event["user_id"].presence || stripe_event["account"].presence
    return if account_id.blank? || account_id == STRIPE_PLATFORM_ACCOUNT_ID

    account_id
  end

  def self.handle_stripe_event_charge_dispute_for_charge_with_destination_funds_widthdrawn(stripe_dispute, stripe_charge, event)
    event.type = ChargeEvent::TYPE_DISPUTE_FORMALIZED
    stripe_transfer_reversals = stripe_charge.transfer.reversals
    stripe_transfer_reversals.create(refund_application_fee: true) if stripe_transfer_reversals.data.empty?
    stripe_charge.refresh
    issued_amount = FlowOfFunds::Amount.new(
      currency: stripe_dispute.currency,
      cents: -1 * stripe_dispute.amount
    )
    chargeback_withdrawal_balance_transaction = stripe_dispute.balance_transactions.find do |balance_transaction|
      balance_transaction.description[/^Chargeback withdrawal/].present?
    end
    settled_amount = FlowOfFunds::Amount.new(
      currency: chargeback_withdrawal_balance_transaction.currency,
      cents: chargeback_withdrawal_balance_transaction.amount
    )
    destination_transfer = Stripe::Transfer.retrieve(id: stripe_charge.transfer.id)
    stripe_destination_payment = Stripe::Charge.retrieve({ id: destination_transfer.destination_payment,
                                                           expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                         { stripe_account: destination_transfer.destination })

    if stripe_charge.application_fee.present?
      # For old charges with `application_fee_amount` parameter, we get the gumroad amount from the
      # application_fee object attached to the charge.
      gumroad_amount_currency = stripe_charge.application_fee.refunds.first.balance_transaction.currency
      gumroad_amount_cents = stripe_charge.application_fee.refunds.first.balance_transaction.amount
    else
      # For new charges with `transfer_data[amount]` parameter instead of `application_fee_amoount`, there's
      # no application_fee object attached to the charge so we calculate the gumroad amount as difference between
      # the total charge amount and the amount transferred to the connect account.
      gumroad_amount_currency = stripe_charge.currency
      gumroad_amount_cents = -1 * (stripe_charge.amount - destination_transfer.amount)
    end
    gumroad_amount = FlowOfFunds::Amount.new(currency: gumroad_amount_currency, cents: gumroad_amount_cents)

    merchant_account_gross_amount = FlowOfFunds::Amount.new(
      currency: stripe_destination_payment.refunds.first.balance_transaction.currency,
      cents: stripe_destination_payment.refunds.first.balance_transaction.amount
    )
    merchant_account_net_amount = FlowOfFunds::Amount.new(
      currency: stripe_destination_payment.refunds.first.balance_transaction.currency,
      cents: stripe_destination_payment.application_fee.present? ?
               stripe_destination_payment.refunds.first.balance_transaction.amount + stripe_destination_payment.application_fee.refunds.first.amount :
               stripe_destination_payment.refunds.first.balance_transaction.net
    )
    event.flow_of_funds = FlowOfFunds.new(
      issued_amount:,
      settled_amount:,
      gumroad_amount:,
      merchant_account_gross_amount:,
      merchant_account_net_amount:
    )
  end

  def self.handle_stripe_event_charge_dispute_for_charge_with_destination_funds_reinstated(stripe_dispute, stripe_charge, event)
    # A fee refund can emit funds_reinstated without returning the disputed principal.
    chargeback_reversal_balance_transaction = Array(stripe_dispute.balance_transactions).find do |balance_transaction|
      balance_transaction.description.to_s[/^Chargeback reversal/].present?
    end
    if chargeback_reversal_balance_transaction.nil?
      fee_refund = dispute_reinstatement_fee_refund(stripe_dispute)
      if fee_refund
        # A refunded fee doesn't explain a nonzero gross credit; surface it for reconciliation.
        notify_unrecognized_dispute_reinstatement(stripe_dispute, stripe_charge, event) unless fee_refund.amount.zero?
        event.type = ChargeEvent::TYPE_INFORMATIONAL
        return
      end

      raise notify_unrecognized_dispute_reinstatement(stripe_dispute, stripe_charge, event)
    end

    # Stripe can deliver this event again after the win is booked. Sending the money then would pay the
    # creator a second time when the first run left their share with Gumroad (see below).
    if Dispute.exists?(state: "won", charge_processor_id:, charge_processor_dispute_id: stripe_dispute.id)
      event.type = ChargeEvent::TYPE_INFORMATIONAL
      return
    end

    event.type = ChargeEvent::TYPE_DISPUTE_WON
    # NOTE: The application fee billed is the same application fee that was refunded to us when the chargeback occurred.
    # If for some reason the chargeback reversal returned to us a different amount than was originally chargedback (e.g. due to currency changes)
    # we will still bill them the same amount we were refunded originally.

    # Fetch the purchase for the chargeback. We want to always refund the user in USD
    # There is no such information available in USD for us on non-USD purchases
    # or Stripe Accounts with a different currency. Instead we just reverse and transfer back payment_cents
    # which are in USD amount.

    chargeable = Charge::Chargeable.find_by_processor_transaction_id!(stripe_charge.id)
    amount_cents = chargeable.charged_amount_cents - chargeable.charged_gumroad_amount_cents

    # Resolve Gumroad's share BEFORE moving any money: `presentment_gumroad_amount_for`
    # deliberately raises rather than book a mixed-currency figure, and a raise after the
    # transfer left the creator paid with no disbursement recorded against the dispute.
    gumroad_amount = if stripe_charge.application_fee.present?
      FlowOfFunds::Amount.new(
        currency: stripe_charge.application_fee.currency,
        cents: stripe_charge.application_fee.amount_refunded
      )
    else
      presentment_gumroad_amount_for(chargeable, stripe_charge, amount_cents)
    end

    # The idempotency key below only holds while Stripe remembers it (it may drop keys after 24 hours),
    # but this event can run again days later. Look for the transfer itself before sending.
    stripe_transfer = existing_dispute_won_transfer(stripe_dispute, stripe_charge, sent_after: chargeback_reversal_balance_transaction.try(:created))
    stripe_transfer ||= transfer_dispute_won_share_to_creator(
      stripe_dispute,
      stripe_charge,
      # Transfer Amount- Fees to Creator account. In future, we won't need to do this as we would have not sent fees at all before
      amount_cents:
    )
    issued_amount = FlowOfFunds::Amount.new(
      currency: stripe_dispute.currency,
      cents: stripe_dispute.amount
    )
    settled_amount = FlowOfFunds::Amount.new(
      currency: chargeback_reversal_balance_transaction.currency,
      cents: chargeback_reversal_balance_transaction.amount
    )

    # The account cannot receive the transfer, so the money stays with Gumroad. The missing
    # merchant account amounts make the credit land on the balance that Gumroad holds for the creator.
    if stripe_transfer.nil?
      event.flow_of_funds = FlowOfFunds.new(issued_amount:, settled_amount:, gumroad_amount:)
      return
    end

    destination_payment = Stripe::Charge.retrieve(
      {
        id: stripe_transfer.destination_payment,
        expand: %w[balance_transaction]
      },
      { stripe_account: stripe_transfer.destination }
    )

    merchant_account_gross_amount = FlowOfFunds::Amount.new(
      currency: destination_payment.balance_transaction.currency,
      cents: destination_payment.balance_transaction.amount
    )
    merchant_account_net_amount = FlowOfFunds::Amount.new(
      currency: destination_payment.balance_transaction.currency,
      cents: destination_payment.balance_transaction.net
    )
    event.flow_of_funds = FlowOfFunds.new(
      issued_amount:,
      settled_amount:,
      gumroad_amount:,
      merchant_account_gross_amount:,
      merchant_account_net_amount:
    )
  end

  # Returns nil when Stripe refuses the transfer because the creator's account is closed or may not receive
  # transfers. Retrying cannot fix that, so the caller books the money on the balance Gumroad holds.
  def self.transfer_dispute_won_share_to_creator(stripe_dispute, stripe_charge, amount_cents:)
    StripeTransferInternallyToCreator.transfer_funds_to_account(
      message_why: "Dispute #{stripe_dispute.id} won",
      stripe_account_id: stripe_charge.destination,
      currency: Currency::USD,
      amount_cents:,
      related_charge_id: stripe_charge.id,
      # HandleStripeEventWorker retries (`retry: 10`); without a key a retry after a lost response
      # re-sends the whole creator share.
      idempotency_key: "dispute_funds_reinstated_transfer_#{stripe_dispute.id}"
    )
  rescue Stripe::InvalidRequestError => e
    raise unless e.message.to_s.match?(DESTINATION_CANNOT_RECEIVE_TRANSFERS_MESSAGE)

    Rails.logger.info("Dispute #{stripe_dispute.id}: #{stripe_charge.destination} cannot receive the transfer (#{e.message})")
    nil
  end
  private_class_method :transfer_dispute_won_share_to_creator

  # Returns the transfer an earlier run already sent for this won dispute, matched on the description
  # StripeTransferInternallyToCreator writes. Raises when that transfer was reversed since: neither
  # booking it nor sending it again would match what the creator's Stripe account holds.
  def self.existing_dispute_won_transfer(stripe_dispute, stripe_charge, sent_after:)
    params = { destination: stripe_charge.destination, limit: 100 }
    params[:created] = { gte: sent_after } if sent_after.present?
    transfer = Stripe::Transfer.list(params).auto_paging_each.find do |candidate|
      candidate.description.to_s.start_with?("Dispute #{stripe_dispute.id} won")
    end
    return if transfer.nil?
    return transfer unless transfer.amount_reversed.to_i.positive?

    raise "Dispute #{stripe_dispute.id}: transfer #{transfer.id} to #{stripe_charge.destination} was already sent and " \
          "then reversed (#{transfer.amount_reversed} of #{transfer.amount} cents), so it was neither booked nor sent again"
  end
  private_class_method :existing_dispute_won_transfer

  # Stripe can return the money of a dispute and still show it as lost, in the same minute or months after
  # the close. The seller then gets their share back as for a won dispute. The caller has already set the
  # event type for the case where no money came back.
  def self.book_returned_money_of_lost_dispute(stripe_dispute, stripe_charge, event)
    disputes = Dispute.where(charge_processor_id:, charge_processor_dispute_id: stripe_dispute.id)
    return if disputes.none?

    returned_share = returned_share_of_dispute(stripe_dispute)
    if returned_share.nil? || returned_share < MIN_RETURNED_SHARE_TO_CREDIT_LOST_DISPUTE
      if credited_without_returned_money?(stripe_dispute, disputes)
        notify_credited_dispute_money_withdrawn(stripe_dispute, stripe_charge, event)
        return
      end

      # Nothing for us to follow up on a connected account's own charge: Gumroad does not hold that money.
      return if event.comment != "charge.dispute.funds_reinstated" || event.extras[:stripe_connect_account_id].present?

      notify_uncredited_dispute_reinstatement(stripe_dispute, stripe_charge, event) unless returned_share&.zero?
      return
    end

    # The close and the return are separate events, and Stripe can deliver each more than once.
    if disputes.exists?(state: "won") || Credit.exists?(dispute_id: disputes.select(:id))
      event.type = ChargeEvent::TYPE_INFORMATIONAL
      return
    end

    event.type = ChargeEvent::TYPE_DISPUTE_WON
    event.extras[:returned_after_loss] = true
    event.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(stripe_dispute.currency, stripe_dispute.amount)
  end
  private_class_method :book_returned_money_of_lost_dispute

  # Stripe can take returned money back after the seller was credited for it. The credit stays until a person
  # decides, because the seller may already have been paid.
  def self.credited_without_returned_money?(stripe_dispute, disputes)
    returned_share = returned_share_of_dispute(stripe_dispute)
    return false if returned_share.present? && returned_share >= MIN_RETURNED_SHARE_TO_CREDIT_LOST_DISPUTE

    Credit.exists?(dispute_id: disputes.select(:id))
  end
  private_class_method :credited_without_returned_money?

  # How much of the withdrawn money Stripe has given back, from 0 (nothing) to 1 (all of it). Adds up every
  # movement, because Stripe can withdraw returned money again. Returns nil when the amounts cannot be read.
  def self.returned_share_of_dispute(stripe_dispute)
    balance_transactions = Array(stripe_dispute.balance_transactions)
    return unless balance_transactions.all? { _1.amount.is_a?(Integer) }
    return unless balance_transactions.map(&:currency).uniq.one?

    withdrawn_cents = -balance_transactions.map(&:amount).min
    return unless withdrawn_cents.positive?

    kept_cents = -balance_transactions.sum(&:amount)
    (1 - kept_cents.to_r / withdrawn_cents).clamp(0, 1)
  end
  private_class_method :returned_share_of_dispute

  def self.dispute_reinstatement_fee_refund(stripe_dispute)
    return unless stripe_dispute.status == "lost"

    balance_transactions = Array(stripe_dispute.balance_transactions)
    return unless balance_transactions.size == 2

    withdrawal = balance_transactions.find do |transaction|
      transaction.amount.is_a?(Integer) && transaction.amount.negative? &&
        transaction.description.to_s.match?(/\AChargeback(?: withdrawal.*)?\z/)
    end
    return unless withdrawal && withdrawal.currency.present?

    # Compare settlement amounts: Dispute#amount can be in a different currency.
    balance_transactions.find do |transaction|
      transaction.description.blank? && transaction.currency == withdrawal.currency &&
        transaction[:fee].is_a?(Integer) && transaction[:fee].negative? &&
        transaction.amount.is_a?(Integer) && transaction.amount >= 0 && transaction.amount < -withdrawal.amount
    end
  end

  # Sidekiq failures aren't reported to Sentry here; notify explicitly before propagating the error.
  def self.notify_unrecognized_dispute_reinstatement(stripe_dispute, stripe_charge, event)
    message = "Dispute #{stripe_dispute.id} (#{stripe_dispute.status}) on charge #{stripe_charge.id} fired funds_reinstated " \
              "without a recognized Chargeback reversal balance transaction; the creator's share was not transferred."
    notify_dispute_reinstatement(message, stripe_dispute, event)
  end

  def self.notify_uncredited_dispute_reinstatement(stripe_dispute, stripe_charge, event)
    message = "Dispute #{stripe_dispute.id} (#{stripe_dispute.status}) on charge #{stripe_charge.id} fired funds_reinstated, " \
              "but Stripe did not return most of the disputed money; the seller was not credited."
    notify_dispute_reinstatement(message, stripe_dispute, event)
  end
  private_class_method :notify_uncredited_dispute_reinstatement

  def self.notify_credited_dispute_money_withdrawn(stripe_dispute, stripe_charge, event)
    message = "Dispute #{stripe_dispute.id} (#{stripe_dispute.status}) on charge #{stripe_charge.id}: the seller was credited, " \
              "but Stripe does not show the money as returned any more; the credit was not taken back."
    notify_dispute_reinstatement(message, stripe_dispute, event)
  end
  private_class_method :notify_credited_dispute_money_withdrawn

  def self.notify_dispute_reinstatement(message, stripe_dispute, event)
    balance_transactions = Array(stripe_dispute.balance_transactions).map do |balance_transaction|
      {
        id: balance_transaction.id,
        amount: balance_transaction.amount,
        currency: balance_transaction.currency,
        description: balance_transaction.description,
        fee: balance_transaction[:fee]
      }
    end
    ErrorNotifier.notify(message, stripe_event_id: event.charge_event_id, dispute_status: stripe_dispute.status, balance_transactions:)
    message
  end
  private_class_method :notify_dispute_reinstatement

  # Gumroad's share of a disputed charge, expressed in the charge's own currency.
  #
  # For a buyer-currency presentment charge the snapshot already recorded this amount in the
  # currency Stripe charged, so read it from there. For a canonical USD charge there is no
  # snapshot and the historical subtraction is correct, because both sides really are USD.
  #
  # Failing closed matters here: this number becomes a balance-transaction amount on a
  # dispute-won event, so a non-USD charge whose snapshot is missing must raise rather than
  # silently book a mixed-currency figure (gumroad-private#1328 A2).
  #
  # Note the asymmetry between the two branches, which is the whole point of the helper:
  # `canonical_seller_cents` is the SELLER's share (`charged_amount_cents -
  # charged_gumroad_amount_cents`), so the USD branch has to subtract it from the total to
  # arrive at Gumroad's cut. The presentment snapshot already stores Gumroad's cut directly
  # (`PurchasePresentment#presentment_gumroad_amount_cents`, validated never to exceed the
  # presentment total), so that branch must use it AS-IS. Subtracting it would yield the
  # seller's share under a `gumroad_amount` label.
  def self.presentment_gumroad_amount_for(chargeable, stripe_charge, canonical_seller_cents)
    presentment_currency = chargeable.presentment_currency

    if presentment_currency.blank?
      # A non-USD charge with no presentment snapshot is the exact mixed-currency case A2
      # exists to eliminate: `stripe_charge.amount` would be in the buyer's currency while
      # `canonical_seller_cents` is USD, and the result would be labelled as the charge's
      # currency. There is no correct number to book, so refuse.
      unless stripe_charge.currency.to_s.casecmp?(Currency::USD)
        raise "Charge #{stripe_charge.id} is in #{stripe_charge.currency} but has no presentment snapshot; " \
              "cannot compute Gumroad's share without mixing currencies"
      end

      return FlowOfFunds::Amount.new(
        currency: stripe_charge.currency,
        cents: stripe_charge.amount - canonical_seller_cents
      )
    end

    presentment_cents = chargeable.presentment_gumroad_amount_cents
    raise "Presentment charge #{stripe_charge.id} has a presentment currency but no presentment Gumroad amount" if presentment_cents.nil?

    FlowOfFunds::Amount.new(currency: presentment_currency, cents: presentment_cents)
  end

  def transaction_url(charge_id)
    Rails.env.production? ? "https://manage.stripe.com/payments/#{charge_id}" : "https://manage.stripe.com/test/payments/#{charge_id}"
  end

  def self.fingerprint_search_url(fingerprint)
    Rails.env.production? ? "https://manage.stripe.com/search?query=fingerprint:#{fingerprint}" : "https://manage.stripe.com/test/search?query=fingerprint:#{fingerprint}"
  end

  private_class_method
  def self.calculate_transfer_reversal(transfer, data)
    return unless transfer.present?

    transfer_amount_available_to_reverse = transfer.amount - transfer.amount_reversed
    return unless transfer_amount_available_to_reverse > 0

    transfer_currency = transfer.currency.to_sym
    return unless data.key?(transfer_currency)

    amount_left = data[transfer_currency][:owed] - data[transfer_currency][:sum_of_transfer_amounts]
    amount_to_reverse = [transfer_amount_available_to_reverse, amount_left].min

    data[transfer_currency][:transfers] << [transfer.id, amount_to_reverse]

    data[transfer_currency][:sum_of_transfer_amounts] += amount_to_reverse
  end

  private
    # Some banks refuse a charge made without the buyer, and ask for the buyer instead. When the buyer
    # is on the page, confirm the same intent again with them present, so Stripe returns the bank's
    # question (`requires_action`) and the browser can show it. No second intent can be charged.
    def create_payment_intent!(params, stripe_options, ask_buyer_when_bank_requires:)
      stripe_options.present? ? Stripe::PaymentIntent.create(params, stripe_options) : Stripe::PaymentIntent.create(params)
    rescue Stripe::CardError => e
      raise unless ask_buyer_when_bank_requires && params[:off_session] && e.code == PurchaseErrorCode::AUTHENTICATION_REQUIRED

      payment_intent_id = e.json_body.dig(:error, :payment_intent, :id)
      payment_method_id = params[:payment_method] || e.json_body.dig(:error, :payment_method, :id)
      raise if payment_intent_id.blank? || payment_method_id.blank?

      begin
        # `setup_future_usage` makes the buyer's approval also cover the charges to come, such as renewals.
        Stripe::PaymentIntent.confirm(payment_intent_id,
                                      { payment_method: payment_method_id, off_session: false, setup_future_usage: "off_session" },
                                      stripe_options.except(:idempotency_key))
      rescue Stripe::APIConnectionError, Stripe::APIError
        # Stripe may already have charged the card. Keep the intent for the webhook and status sync.
        StripeChargeIntent::Unconfirmed.new(payment_intent_id)
      end
    end

    # Request params are user-controlled: a nested or repeated param (`stripe_token[]=x`,
    # `product_permalink[a]=b`) arrives as an Array or Parameters, where Stripe's client and
    # `Link.find_by` raise TypeError. Only a String carries a token, id or permalink, so
    # anything else is treated as absent.
    def string_param(params, key)
      value = params[key]
      value if value.is_a?(String)
    end

    def mandate_options_without_nested_currency(mandate_options)
      inner = mandate_options.dig(:payment_method_options, :card, :mandate_options) ||
        mandate_options.dig("payment_method_options", "card", "mandate_options")
      return mandate_options if inner.blank?
      return mandate_options unless inner.key?(:currency) || inner.key?("currency")

      cleaned = mandate_options.deep_dup
      target = cleaned.dig(:payment_method_options, :card, :mandate_options) ||
        cleaned.dig("payment_method_options", "card", "mandate_options")
      target.delete(:currency)
      target.delete("currency")
      cleaned
    end

    # https://stripe.com/docs/api/files/object#file_object-purpose
    STRIPE_FILE_PURPOSE_DISPUTE_EVIDENCE = "dispute_evidence"

    def create_dispute_evidence_stripe_file(blob, request_options: {})
      return unless blob.attached?

      file = Tempfile.new(["#file", File.extname(blob.filename.to_s)], binmode: true)
      begin
        file.write(blob.download)
        file.rewind
        Stripe::File.create({ file:, purpose: STRIPE_FILE_PURPOSE_DISPUTE_EVIDENCE }, request_options).id
      rescue ActiveStorage::FileNotFoundError => e
        ErrorNotifier.notify("Dispute evidence file missing from storage (blob_id=#{blob.id}): #{e.message}")
        nil
      ensure
        file.close!
      end
    end

    STRIPE_FILE_PAGE_LIMIT_ERROR = /fewer than \d+ pages/

    # A seller file over Stripe's page limit fails its upload with a 400 that no retry can fix, and
    # one failed field must not throw away the receipt and access log we generated ourselves.
    def customer_communication_stripe_file(dispute_evidence, omitted_fields, request_options: {})
      create_dispute_evidence_stripe_file(dispute_evidence.customer_communication_file, request_options:)
    rescue Stripe::InvalidRequestError => e
      raise unless e.param == "file" && e.message.match?(STRIPE_FILE_PAGE_LIMIT_ERROR)

      ErrorNotifier.notify("Dispute evidence submitted without customer_communication (dispute_evidence_id=#{dispute_evidence.id}): #{e.message}")
      omitted_fields << :customer_communication
      nil
    end

    # UPI exposes no reusable Mandate id; Stripe selects it from the Customer + PaymentMethod.
    # Validate the stored authorization before submit so renewals cannot drift or exceed its cap.
    def validate_upi_autopay_charge!(chargeable, amount_cents, currency, off_session:)
      reason =
        if !off_session
          "charge was not off-session"
        elsif currency.to_s.downcase != Currency::INR
          "charge currency was #{currency.inspect}"
        elsif !chargeable.recurring_authorization_verified?
          "authorization was not verified"
        elsif chargeable.recurring_authorization_currency.to_s.downcase != Currency::INR
          "stored authorization currency was #{chargeable.recurring_authorization_currency.inspect}"
        elsif chargeable.recurring_authorization_max_amount_cents.to_i <= 0
          "stored authorization maximum was missing"
        elsif amount_cents > chargeable.recurring_authorization_max_amount_cents.to_i
          "charge amount #{amount_cents} exceeded stored maximum #{chargeable.recurring_authorization_max_amount_cents}"
        elsif amount_cents > Checkout::PaymentMethodResolver::UPI_RECURRING_MAX_INR_CENTS
          "charge amount #{amount_cents} exceeded Stripe's UPI recurring limit"
        end
      return if reason.nil?

      ErrorNotifier.notify("UPI Autopay renewal rejected before Stripe submit", reason:)
      raise ChargeProcessorCardError.new(PurchaseErrorCode::UPI_RECURRING_AUTHORIZATION_REQUIRED, UPI_PAYMENT_METHOD_UPDATE_MESSAGE)
    end

    # Stripe rejects a PaymentIntent that references a mandate that is not active yet
    # (`payment_intent_mandate_invalid`), and a new India mandate stays pending for minutes.
    def reject_pending_checkout_mandate!(mandate_id, merchant_account, reference)
      status = begin
        get_mandate(mandate_id, merchant_account:).status
      rescue ChargeProcessorError => e
        ErrorNotifier.notify(e, reference:, mandate_id:)
        return
      end
      return unless status == "pending"

      ErrorNotifier.notify("Off-session checkout charge on an Indian card references a pending mandate", reference:, mandate_id:)
      raise ChargeProcessorCardError.new(
        PurchaseErrorCode::INDIA_CARD_MANDATE_PENDING,
        "Your bank is still confirming your card for recurring payments. Please try again in a few minutes, or buy from one creator at a time."
      )
    end

    def get_mandate_id_from_chargeable(chargeable, merchant_account)
      if chargeable.stripe_setup_intent_id
        setup_intent = if merchant_migrated?(merchant_account)
          Stripe::SetupIntent.retrieve(chargeable.stripe_setup_intent_id, { stripe_account: merchant_account.charge_processor_merchant_id })
        else
          Stripe::SetupIntent.retrieve(chargeable.stripe_setup_intent_id)
        end
        setup_intent.mandate
      elsif chargeable.stripe_payment_intent_id
        original_payment_intent = if merchant_migrated?(merchant_account)
          Stripe::PaymentIntent.retrieve(chargeable.stripe_payment_intent_id, { stripe_account: merchant_account.charge_processor_merchant_id })
        else
          Stripe::PaymentIntent.retrieve(chargeable.stripe_payment_intent_id)
        end
        original_charge = if merchant_migrated?(merchant_account)
          Stripe::Charge.retrieve(original_payment_intent.latest_charge, { stripe_account: merchant_account.charge_processor_merchant_id })
        else
          Stripe::Charge.retrieve(original_payment_intent.latest_charge)
        end
        original_charge.payment_method_details.card.mandate
      end
    end

    def self.get_charge_reference(stripe_charge)
      if stripe_charge["transfer_group"].to_s.starts_with?(Charge::COMBINED_CHARGE_PREFIX)
        stripe_charge["transfer_group"]
      else
        stripe_charge["metadata"]["purchase"]
      end
    end
end
