# frozen_string_literal: true

class Credit < ApplicationRecord
  include CurrencyHelper, JsonData

  belongs_to :user, optional: true
  belongs_to :merchant_account, optional: true
  belongs_to :crediting_user, class_name: "User", optional: true
  belongs_to :balance, optional: true
  belongs_to :chargebacked_purchase, class_name: "Purchase", optional: true
  belongs_to :dispute, optional: true
  belongs_to :returned_payment, class_name: "Payment", optional: true
  belongs_to :refund, optional: true
  belongs_to :financing_paydown_purchase, class_name: "Purchase", optional: true
  belongs_to :fee_retention_refund, class_name: "Refund", optional: true
  # Set on a credit that gives back a previously retained refund fee because the refund
  # itself later FAILED (the buyer's bank returned an async bank-transfer refund after
  # Stripe had accepted it). Distinguishes these give-backs from the original retention
  # debits — payout exports and finance reports must not present them as new refund
  # debits or unexplained credits. Such a credit carries BOTH associations: the
  # fee_retention_refund it pairs with and this marker of why it exists.
  belongs_to :failed_refund, class_name: "Refund", optional: true
  belongs_to :backtax_agreement, optional: true

  has_one :balance_transaction

  after_create :add_comment

  validates :user, :merchant_account, presence: true

  validate :validate_associated_entity

  attr_json_data_accessor :stripe_loan_paydown_id
  # Written once when an automatic Capital deduction is created, so retries book the same money.
  attr_json_data_accessor :stripe_loan_paydown_reason
  attr_json_data_accessor :stripe_loan_paydown_deducted_at
  attr_json_data_accessor :stripe_loan_paydown_currency
  attr_json_data_accessor :stripe_loan_paydown_usd_rate
  attr_json_data_accessor :stripe_loan_paydown_usd_cents
  # Where Stripe took the money from; not a claim about which sale it repays.
  attr_json_data_accessor :stripe_loan_paydown_linked_payment_id
  attr_json_data_accessor :stripe_loan_paydown_linked_transfer_id
  # Set on a credit that gives back a returned Capital repayment: the paydown id of that repayment.
  attr_json_data_accessor :stripe_loan_returned_paydown_id

  # Set on the two credits that move a returned payout into the currency Stripe gave it back in.
  attr_json_data_accessor :returned_payout_currency

  AUTOMATIC_CAPITAL_WITHHOLDING = "automatic_withholding"

  scope :failed_refund_fee_reversals, -> { where.not(failed_refund_id: nil) }
  # A returned payout's currency move also names the payment, and is not its exchange difference.
  scope :returned_payment_differences, -> { where("credits.json_data->>'$.returned_payout_currency' IS NULL") }

  def self.create_for_credit!(user:, amount_cents:, crediting_user:, reason: nil, notify: true)
    credit = new
    credit.user = user
    credit.merchant_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)
    credit.amount_cents = amount_cents
    credit.crediting_user = crediting_user
    credit.reason = reason
    credit.save!

    balance_transaction_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: credit.amount_cents,
      net_cents: credit.amount_cents
    )
    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_amount,
      holding_amount: balance_transaction_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    # Notify here so console callers do not need a separate mailer call.
    credit.notify_user if notify && credit.amount_cents.positive?
    credit
  end

  def self.create_for_dispute_won!(user:, merchant_account:, dispute:, chargedback_purchase:, balance_transaction_issued_amount:, balance_transaction_holding_amount:)
    credit = new
    credit.user = user
    credit.merchant_account = merchant_account
    credit.amount_cents = balance_transaction_issued_amount.net_cents
    credit.chargebacked_purchase = chargedback_purchase
    credit.dispute = dispute
    credit.save!

    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_issued_amount,
      holding_amount: balance_transaction_holding_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  def self.create_for_returned_payment_difference!(user:, merchant_account:, returned_payment:, difference_amount_cents:)
    credit = new
    credit.user = user
    credit.merchant_account = merchant_account
    credit.amount_cents = 0
    credit.returned_payment = returned_payment
    credit.save!

    balance_transaction_issued_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: 0,
      net_cents: 0
    )
    balance_transaction_holding_amount = BalanceTransaction::Amount.new(
      currency: returned_payment.currency,
      gross_cents: difference_amount_cents,
      net_cents: difference_amount_cents
    )
    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_issued_amount,
      holding_amount: balance_transaction_holding_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  # Stripe took `debited_cents` in the payment's currency and gave back `returned_cents` in another one.
  # The dollars move with the money, so the seller's total stays the same and each currency can be paid out.
  def self.create_for_payout_returned_in_other_currency!(returned_payment:, merchant_account:, usd_cents:, debited_cents:, returned_currency:, returned_cents:)
    [[-usd_cents, returned_payment.currency, -debited_cents], [usd_cents, returned_currency, returned_cents]].map do |amount_cents, holding_currency, holding_cents|
      credit = create!(user: returned_payment.user, merchant_account:, returned_payment:, amount_cents:, returned_payout_currency: returned_currency)
      balance_transaction = BalanceTransaction.create!(
        user: credit.user,
        merchant_account:,
        credit:,
        issued_amount: BalanceTransaction::Amount.new(currency: Currency::USD, gross_cents: amount_cents, net_cents: amount_cents),
        holding_amount: BalanceTransaction::Amount.new(currency: holding_currency, gross_cents: holding_cents, net_cents: holding_cents)
      )
      credit.update!(balance: balance_transaction.balance)
      credit
    end
  end

  def self.create_for_vat_refund!(refund:)
    total_refunded_vat_amount = refund.total_transaction_cents
    purchase_amount = refund.purchase.total_transaction_cents
    gumroad_amount = refund.purchase.total_transaction_amount_for_gumroad_cents
    refunded_gumroad_amount = gumroad_amount * (total_refunded_vat_amount.to_f / purchase_amount)
    credit_amount = total_refunded_vat_amount - refunded_gumroad_amount.to_i

    credit = new
    credit.user = refund.purchase.seller
    credit.merchant_account = refund.purchase.stripe_charge_processor? ?
                                  MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) :
                                  MerchantAccount.gumroad(BraintreeChargeProcessor.charge_processor_id)
    credit.amount_cents = credit_amount
    credit.refund = refund
    credit.save!

    balance_transaction_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: credit.amount_cents,
      net_cents: credit.amount_cents
    )
    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_amount,
      holding_amount: balance_transaction_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  # When we refund VAT for a purchase paid via PayPal Native, we create a positive credit for the creator
  # (`Credit.create_for_vat_refund!`) to compensate for the portion of the VAT that was refunded
  # from their PayPal/Stripe Connect balance (since there's no way to specify that the refund should be taken out entirely
  # from the Gumroad's portion of the purchase, see https://github.com/gumroad/web/issues/20820#issuecomment-1021042784).
  #
  # When a purchase with VAT refund is further partially or fully refunded, we need to apply proportional negative credit
  # to the creator's balance because these refunds will be partially taken out from the Gumroad's portion
  # (for which we have already given the creator credit during the VAT refund).
  #
  # If during VAT refund we apply $X credit for the user, and afterwards the purchase is fully refunded, we should apply -$X
  # credit to even things out.
  def self.create_for_vat_exclusive_refund!(refund:)
    # Only create negative credit if:
    # - VAT was charged initially
    # - the refund does not include any VAT (meaning that VAT was refunded separately from the body of the purchase
    #   and there's no more VAT to refund left)
    return if refund.gumroad_tax_cents > 0 || refund.purchase.gumroad_tax_cents == 0

    total_refunded_amount = refund.total_transaction_cents

    purchase_gumroad_amount = refund.purchase.total_transaction_amount_for_gumroad_cents
    purchase_gumroad_tax_amount = refund.purchase.gumroad_tax_cents
    purchase_gumroad_amount_sans_vat = purchase_gumroad_amount - purchase_gumroad_tax_amount

    purchase_total_amount = refund.purchase.total_transaction_cents
    purchase_amount_sans_vat = refund.purchase.price_cents

    refunded_gumroad_amount = purchase_gumroad_amount * (total_refunded_amount.to_f / purchase_total_amount)
    expected_refunded_gumroad_amount = purchase_gumroad_amount_sans_vat * (total_refunded_amount.to_f / purchase_amount_sans_vat)

    # Negative credit amount
    amount_to_credit = (expected_refunded_gumroad_amount - refunded_gumroad_amount).round

    credit = new
    credit.user = refund.purchase.seller
    credit.merchant_account = refund.purchase.stripe_charge_processor? ?
                                  MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) :
                                  MerchantAccount.gumroad(BraintreeChargeProcessor.charge_processor_id)
    credit.amount_cents = amount_to_credit
    credit.refund = refund
    credit.save!

    balance_transaction_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: credit.amount_cents,
      net_cents: credit.amount_cents
    )
    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_amount,
      holding_amount: balance_transaction_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  def self.create_for_financing_paydown!(purchase:, **deduction)
    raise ArgumentError, "A sale-linked Capital deduction needs its purchase" if purchase.nil?

    create_for_automatic_capital_deduction!(purchase:, **deduction)
  end

  # A withholding with no provable sale is an account-level debit: earliest unpaid balance,
  # else a new one dated to the deduction (BalanceTransaction#find_or_create_balance).
  def self.create_for_account_capital_withholding!(**deduction)
    create_for_automatic_capital_deduction!(purchase: nil, **deduction)
  end

  def self.create_for_automatic_capital_deduction!(purchase:, amount_cents:, merchant_account:, stripe_loan_paydown_id:,
                                                   deducted_at: nil, linked_payment_id: nil, linked_transfer_id: nil)
    return unless stripe_loan_paydown_id.present?
    raise ArgumentError, "A Capital withholding must be a negative integer amount" unless amount_cents.is_a?(Integer) && amount_cents.negative?

    currency = merchant_account.currency
    credit = new(user: merchant_account.user, amount_cents:, merchant_account:, financing_paydown_purchase: purchase,
                 stripe_loan_paydown_id:, stripe_loan_paydown_reason: AUTOMATIC_CAPITAL_WITHHOLDING,
                 stripe_loan_paydown_deducted_at: deducted_at, stripe_loan_paydown_currency: currency,
                 stripe_loan_paydown_linked_payment_id: linked_payment_id, stripe_loan_paydown_linked_transfer_id: linked_transfer_id)
    # Rated before the lock and stored, so a retry never re-rates the deduction.
    credit.stripe_loan_paydown_usd_rate = credit.get_rate(currency)
    credit.stripe_loan_paydown_usd_cents = credit.get_usd_cents(currency, amount_cents, rate: credit.stripe_loan_paydown_usd_rate)

    ApplicationRecord.connected_to(role: :writing) do
      credit = merchant_account.with_lock do
        merchant_account.user.credits.find_by("json_data->'$.stripe_loan_paydown_id' = ?", stripe_loan_paydown_id) || credit.tap(&:save!)
      end

      credit.apply_financing_paydown!(merchant_account:, amount_cents:, currency:, reason: AUTOMATIC_CAPITAL_WITHHOLDING,
                                      financing_paydown_purchase_id: purchase&.id)
    end
  end
  private_class_method :create_for_automatic_capital_deduction!

  # Legacy automatic deductions are identified by their sale link, which only the automatic path
  # ever set. A bare paydown id is not enough: manual repayments carry one too.
  def automatic_capital_deduction?
    stripe_loan_paydown_id.present? &&
      (financing_paydown_purchase_id.present? || stripe_loan_paydown_reason == AUTOMATIC_CAPITAL_WITHHOLDING)
  end

  def capital_deduction_date
    Time.zone.at(stripe_loan_paydown_deducted_at).to_date if stripe_loan_paydown_deducted_at.present?
  end

  # `expected` is the event's view of the deduction (see capital_deduction_matches?).
  def apply_financing_paydown!(**expected)
    ApplicationRecord.connected_to(role: :writing) do
      transaction = with_lock do
        raise ArgumentError, "Credit is not an automatic Capital deduction" unless automatic_capital_deduction?
        raise ArgumentError, "Capital deduction does not match the existing credit" unless capital_deduction_matches?(**expected)
        return self if balance_id.present?
        raise ArgumentError, "Capital deduction must be negative" unless amount_cents.negative?

        # Stripe can deliver the withholding before the purchase finishes. Let the event retry.
        if financing_paydown_purchase_id.present?
          raise "Capital purchase has not succeeded yet" unless financing_paydown_purchase.reload.succeeded_at.present?
        end

        if balance_transaction
          verify_capital_balance_transaction!(balance_transaction)
        else
          # Legacy deductions have no stored rate and keep today's behaviour.
          issued_cents = stripe_loan_paydown_usd_cents.nil? ? get_usd_cents(capital_holding_currency, amount_cents) : stripe_loan_paydown_usd_cents
          BalanceTransaction.create!(
            user:,
            merchant_account:,
            credit: self,
            issued_amount: BalanceTransaction::Amount.new(currency: Currency::USD, gross_cents: issued_cents, net_cents: issued_cents),
            holding_amount: BalanceTransaction::Amount.new(currency: capital_holding_currency, gross_cents: amount_cents, net_cents: amount_cents),
            update_user_balance: false
          )
        end
      end

      # Release the Credit lock before selecting and locking a Balance.
      transaction.update_balance!
      update!(balance: transaction.balance)
      self
    end
  end

  def self.create_for_bank_debit_on_stripe_account!(amount_cents:, merchant_account:)
    create_for_balance_change_on_stripe_account!(amount_cents_holding_currency: amount_cents, merchant_account:)
  end

  # Stripe redelivers events, so the paydown id is saved with the credit and its transaction, under a lock.
  def self.create_for_manual_paydown_on_stripe_loan!(amount_cents:, merchant_account:, stripe_loan_paydown_id:, deducted_at: nil)
    raise ArgumentError, "A Capital repayment needs its Stripe id" if stripe_loan_paydown_id.blank?

    credit = new(user: merchant_account.user, merchant_account:, crediting_user: User.find(GUMROAD_ADMIN_ID),
                 stripe_loan_paydown_id:, stripe_loan_paydown_deducted_at: deducted_at)
    credit.amount_cents = credit.get_usd_cents(merchant_account.currency, amount_cents)

    ApplicationRecord.connected_to(role: :writing) do
      credit = merchant_account.with_lock do
        existing_credit = merchant_account.user.credits.find_by("json_data->'$.stripe_loan_paydown_id' = ?", stripe_loan_paydown_id)
        next existing_credit if existing_credit

        credit.save!
        BalanceTransaction.create!(
          user: credit.user,
          merchant_account:,
          credit:,
          issued_amount: BalanceTransaction::Amount.new(currency: Currency::USD, gross_cents: credit.amount_cents, net_cents: credit.amount_cents),
          holding_amount: BalanceTransaction::Amount.new(currency: merchant_account.currency, gross_cents: amount_cents, net_cents: amount_cents),
          update_user_balance: false
        )
        credit
      end

      credit.finish_manual_capital_paydown!
    end
  end

  # Gives back what we deducted for a repayment that Stripe later returned to the Stripe balance.
  def self.create_for_returned_capital_repayment!(amount_cents:, merchant_account:, stripe_loan_paydown_id:, returned_paydown_id:, returned_at:)
    raise ArgumentError, "A Capital return needs its Stripe id" if stripe_loan_paydown_id.blank?
    raise ArgumentError, "A Capital return needs the id of its repayment" if returned_paydown_id.blank?
    raise ArgumentError, "A Capital return must be positive" unless amount_cents.positive?

    ApplicationRecord.connected_to(role: :writing) do
      credit = merchant_account.with_lock do
        credits = merchant_account.user.credits
        existing_credit = credits.find_by("json_data->'$.stripe_loan_paydown_id' = ?", stripe_loan_paydown_id)
        next existing_credit if existing_credit

        # Stripe can deliver the return before its repayment. Let the event retry.
        repayment = credits.find_by("json_data->'$.stripe_loan_paydown_id' = ?", returned_paydown_id)
        raise "Capital repayment #{returned_paydown_id} is not deducted yet, so its return cannot be credited" if repayment&.balance_id.blank?

        # Rate the return as its repayment was, so that a full return cancels it to the cent.
        deducted = repayment.balance_transaction
        already_returned = BalanceTransaction.where(credit: credits.where("json_data->'$.stripe_loan_returned_paydown_id' = ?", returned_paydown_id))
        returned_cents = already_returned.sum(:holding_amount_net_cents) + amount_cents
        unless deducted.merchant_account_id == merchant_account.id && deducted.holding_amount_currency == merchant_account.currency &&
               returned_cents <= -deducted.holding_amount_net_cents
          raise "Capital return #{stripe_loan_paydown_id} does not fit the repayment we deducted"
        end
        returned_usd_cents = (deducted.issued_amount_net_cents * Rational(returned_cents, deducted.holding_amount_net_cents)).round
        usd_cents = returned_usd_cents - already_returned.sum(:issued_amount_net_cents)

        credit = create!(user: merchant_account.user, merchant_account:, crediting_user: User.find(GUMROAD_ADMIN_ID), amount_cents: usd_cents,
                         stripe_loan_paydown_id:, stripe_loan_paydown_deducted_at: returned_at, stripe_loan_returned_paydown_id: returned_paydown_id)
        BalanceTransaction.create!(
          user: credit.user,
          merchant_account:,
          credit:,
          issued_amount: BalanceTransaction::Amount.new(currency: Currency::USD, gross_cents: usd_cents, net_cents: usd_cents),
          holding_amount: BalanceTransaction::Amount.new(currency: merchant_account.currency, gross_cents: amount_cents, net_cents: amount_cents),
          update_user_balance: false
        )
        credit
      end

      credit.finish_manual_capital_paydown!
    end
  end

  # Applies a saved repayment whose first delivery stopped before the balance changed. No-op once applied.
  def finish_manual_capital_paydown!
    ApplicationRecord.connected_to(role: :writing) do
      reload
      return self if automatic_capital_deduction? || balance_id.present? || balance_transaction.nil?

      # Runs outside any other lock: it selects and locks a Balance.
      balance_transaction.update_balance!
      update!(balance: balance_transaction.balance)
      self
    end
  end

  def self.create_for_balance_change_on_stripe_account!(amount_cents_holding_currency:, merchant_account:, amount_cents_usd: nil)
    credit = new
    credit.user = merchant_account.user
    credit_amount_cents_usd = amount_cents_usd.presence || credit.get_usd_cents(merchant_account.currency, amount_cents_holding_currency)
    credit.amount_cents = credit_amount_cents_usd
    credit.merchant_account = merchant_account
    credit.crediting_user = User.find(GUMROAD_ADMIN_ID)
    credit.save!

    balance_transaction_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: credit_amount_cents_usd,
      net_cents: credit_amount_cents_usd
    )

    balance_transaction_holding_amount = BalanceTransaction::Amount.new(
      currency: credit.merchant_account.currency,
      gross_cents: amount_cents_holding_currency,
      net_cents: amount_cents_holding_currency
    )

    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_amount,
      holding_amount: balance_transaction_holding_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  def self.create_for_refund_fee_retention!(refund:)
    # We retain the payment processor fee (2.9% + 30c) and the Gumroad fee (10% + any discover fee) in case of refunds.
    # For Stripe Connect sales, the application fee includes the Gumroad fee, the VAT/sales tax,
    # and the affiliate credit. We debit connected accounts for the full application fee, so we add a positive credit
    # to the seller's balance. We have to do it this way because we don't have the seller's balance in our control,
    # so adding a negative credit to their account for Gumroad's fee wouldn't work because there likely wouldn't be a
    # balance to collect from.
    unless refund.purchase.charged_using_gumroad_merchant_account?
      purchase = refund.purchase
      application_fee_refundable_portion = purchase.gumroad_tax_cents + purchase.affiliate_credit_cents
      return if application_fee_refundable_portion.zero?

      credit = new
      credit.user = purchase.seller
      credit.amount_cents = (application_fee_refundable_portion * (refund.amount_cents.to_f / purchase.price_cents)).round
      credit.merchant_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)
      credit.fee_retention_refund = refund
      credit.save!

      balance_transaction_amount = BalanceTransaction::Amount.new(
        currency: Currency::USD,
        gross_cents: credit.amount_cents,
        net_cents: credit.amount_cents
      )
      balance_transaction = BalanceTransaction.create!(
        user: credit.user,
        merchant_account: credit.merchant_account,
        credit:,
        issued_amount: balance_transaction_amount,
        holding_amount: balance_transaction_amount
      )

      credit.balance = balance_transaction.balance
      credit.save!

      return credit
    end

    credit = new
    credit.user = refund.purchase.seller
    # If purchase.processor_fee_cents is present (most cases), we use it to calculate the fee to be retained.
    # We also check that purchase.processor_fee_cents_currency is 'usd' here, although that should always be the case,
    # as we are only doing this calculation for sales via gumroad-controlled Stripe accounts and Braintree,
    # and in both those cases transactions are always in USD.
    # If purchase.processor_fee_cents is not present for some reason (rare case), we calculate the fee amount,
    # that is to be retained, using the fee percentage used in Purchase#calculate_fees.
    credit.amount_cents = if refund.purchase.processor_fee_cents.present? && refund.purchase.processor_fee_cents_currency == "usd"
      -(refund.purchase.processor_fee_cents * (refund.amount_cents.to_f / refund.purchase.price_cents)).round
    else
      -(refund.amount_cents * Purchase::PROCESSOR_FEE_PER_THOUSAND / 1000.0 + (Purchase::PROCESSOR_FIXED_FEE_CENTS * refund.amount_cents.to_f / refund.purchase.price_cents)).round
    end
    # Lulu does not take back a printed book. LuluPrintJob returns the cost of one that it did not print.
    credit.amount_cents -= (refund.purchase.lulu_cost_cents * (refund.amount_cents.to_f / refund.purchase.price_cents)).round
    credit.merchant_account = refund.purchase.merchant_account
    credit.fee_retention_refund = refund
    credit.save!

    refund.retained_fee_cents = credit.amount_cents.abs
    refund.save!

    reversed_amount_cents_in_usd = credit.amount_cents
    reversed_amount_cents_in_holding_currency = credit.usd_cents_to_currency(credit.merchant_account.currency, credit.amount_cents)

    if credit.merchant_account.holder_of_funds == HolderOfFunds::STRIPE
      # No Stripe call here: the caller's transaction commits first. The holding amount below
      # is the FX estimate; Refund#recover_pending_fee_retention! books the delta to what
      # Stripe collected.
      refund.fee_retention_pending = credit.amount_cents != 0
      refund.save!
    end

    balance_transaction_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: reversed_amount_cents_in_usd,
      net_cents: reversed_amount_cents_in_usd
    )

    balance_transaction_holding_amount = BalanceTransaction::Amount.new(
      currency: credit.merchant_account.currency,
      gross_cents: reversed_amount_cents_in_holding_currency,
      net_cents: reversed_amount_cents_in_holding_currency
    )

    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_amount,
      holding_amount: balance_transaction_holding_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  # Give back the fee that create_for_refund_fee_retention! retained, because the
  # refund it was retained for later FAILED (async bank-transfer refunds can be
  # returned by the buyer's bank after Stripe accepted them). Only used on the
  # auto-reversal path, which is restricted to Gumroad-held funds — so unlike the
  # retention above there is never a Stripe transfer to unwind here; the retention
  # for Gumroad-held funds was a pure ledger debit.
  #
  # The give-back links to the same fee_retention_refund as the original retention (so
  # payout exports can pair the two rows) and sets failed_refund to record why it
  # exists, so consumers can tell the give-back from the original retention without
  # relying on its sign.
  def self.create_for_failed_refund_fee_reversal!(refund:, retention_credit:)
    credit = new
    credit.user = retention_credit.user
    credit.amount_cents = -retention_credit.amount_cents
    credit.merchant_account = retention_credit.merchant_account
    credit.fee_retention_refund = refund
    credit.failed_refund = refund
    credit.save!

    balance_transaction_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: credit.amount_cents,
      net_cents: credit.amount_cents
    )
    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_amount,
      holding_amount: balance_transaction_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  def self.create_for_partial_refund_transfer_reversal!(amount_cents_usd:, amount_cents_holding_currency:, merchant_account:)
    credit = new
    credit.user = merchant_account.user
    credit.amount_cents = amount_cents_usd
    credit.merchant_account = merchant_account
    credit.crediting_user = User.find(GUMROAD_ADMIN_ID)
    credit.save!

    balance_transaction_amount = BalanceTransaction::Amount.new(
      currency: Currency::USD,
      gross_cents: amount_cents_usd,
      net_cents: amount_cents_usd
    )

    balance_transaction_holding_amount = BalanceTransaction::Amount.new(
      currency: credit.merchant_account.currency,
      gross_cents: amount_cents_holding_currency,
      net_cents: amount_cents_holding_currency
    )

    balance_transaction = BalanceTransaction.create!(
      user: credit.user,
      merchant_account: credit.merchant_account,
      credit:,
      issued_amount: balance_transaction_amount,
      holding_amount: balance_transaction_holding_amount
    )

    credit.balance = balance_transaction.balance
    credit.save!
    credit
  end

  def notify_user
    ContactingCreatorMailer.credit_notification(user.id, amount_cents, reason).deliver_later(queue: "critical")
  end

  def add_comment
    return if fee_retention_refund.present?

    comment_attrs = {
      content: "issued #{formatted_dollar_amount(amount_cents)} credit#{" — #{reason}" if reason.present?}.",
      comment_type: :credit
    }
    if crediting_user
      comment_attrs[:author_id] = crediting_user_id
    elsif chargebacked_purchase
      comment_attrs[:author_name] = "AutoCredit Chargeback Won (#{chargebacked_purchase.id})"
    elsif returned_payment
      comment_attrs[:author_name] = "AutoCredit Returned Payment (#{returned_payment.id})"
      comment_attrs[:content] = if returned_payout_currency.present?
        "issued #{formatted_dollar_amount(amount_cents)} adjustment because payment #{returned_payment.id} was sent in #{returned_payment.currency.upcase} and came back in #{returned_payout_currency.upcase}."
      else
        "issued adjustment due to currency conversion differences when payment #{returned_payment.id} returned."
      end
    elsif refund
      comment_attrs[:author_name] = "AutoCredit PayPal Connect VAT refund (#{refund.purchase.id})"
    end
    user.comments.create(comment_attrs)
  end

  private
    def capital_holding_currency
      stripe_loan_paydown_currency.presence || merchant_account.currency
    end

    # Only omitted keys go unchecked, so a nil from the event fails rather than matching anything.
    # A redelivery doesn't re-resolve the sale, so the handler leaves the purchase unchecked.
    def capital_deduction_matches?(merchant_account: :unchecked, amount_cents: :unchecked, currency: :unchecked, reason: :unchecked,
                                   financing_paydown_purchase_id: :unchecked)
      (merchant_account == :unchecked || [merchant_account_id, user_id] == [merchant_account&.id, merchant_account&.user_id]) &&
        (amount_cents == :unchecked || self.amount_cents == amount_cents) &&
        (currency == :unchecked || capital_holding_currency == currency) &&
        (reason == :unchecked || reason == AUTOMATIC_CAPITAL_WITHHOLDING) &&
        (financing_paydown_purchase_id == :unchecked || self.financing_paydown_purchase_id == financing_paydown_purchase_id)
    end

    def verify_capital_balance_transaction!(transaction)
      issued_cents = transaction.issued_amount_net_cents
      matches = [transaction.user_id, transaction.merchant_account_id] == [user_id, merchant_account_id] &&
        [transaction.purchase_id, transaction.refund_id, transaction.dispute_id].all?(&:nil?) &&
        transaction.holding_amount_currency == capital_holding_currency &&
        [transaction.holding_amount_gross_cents, transaction.holding_amount_net_cents].all?(amount_cents) &&
        transaction.issued_amount_currency == Currency::USD &&
        transaction.issued_amount_gross_cents == issued_cents &&
        # Legacy deductions were rated when their transaction was written; only the sign is checkable.
        (stripe_loan_paydown_usd_cents.nil? ? issued_cents * amount_cents >= 0 : issued_cents == stripe_loan_paydown_usd_cents)
      raise ArgumentError, "Capital deduction balance transaction does not match its credit" unless matches

      transaction
    end

    def validate_associated_entity
      return if crediting_user || chargebacked_purchase || returned_payment || refund || financing_paydown_purchase || fee_retention_refund || backtax_agreement
      return if automatic_capital_deduction?

      errors.add(:base, "A crediting user, chargebacked purchase, returned payment, refund, financing_paydown_purchase, fee_retention_refund or backtax_agreement must be provided.")
    end
end
