# frozen_string_literal: true

# Pays out a settled balance that is under the seller's payout minimum, when they ask, for a fee.
# Everything else about the payout is the same as a scheduled one.
#
# Only covers money Gumroad holds in USD. The fee is kept back when that money is sent on, and there is
# no such step for a balance that already sits on the seller's own Stripe account.
class EarlyPayoutsService
  class UnavailableError < StandardError; end

  FEATURE = :early_payouts
  FEE_PERCENT = 3
  # A bank payout costs about $2.25 however small it is (see Country::PayoutMinimum), so 3% alone
  # would lose money on every balance under $75.
  MINIMUM_BANK_FEE_CENTS = 2_25
  MINIMUM_RECEIVED_CENTS = 1_00
  COOLDOWN = 7.days
  # Stripe refuses a payout under its minimum in the local currency, after the money has moved and been
  # converted. Our exchange rate is not Stripe's, so stay clear of the line.
  LOCAL_MINIMUM_BUFFER = 1.1

  UNAVAILABLE_MESSAGE = "An early payout isn't available for your account right now."
  AMOUNT_CHANGED_MESSAGE = "Your balance has changed. Please check the new amount and try again."
  FAILED_MESSAGE = "We couldn't send your early payout. Your money is still in your balance. Please try again."
  OUR_PROBLEM_MESSAGE = "We couldn't send your early payout because of a problem on our side. Your money is still in your balance. Please try again in a few days."

  Quote = Data.define(:amount_cents, :fee_cents, :processor_type) do
    def received_cents = amount_cents - fee_cents
  end

  attr_reader :seller

  def self.enabled_for?(seller)
    Feature.active?(FEATURE, seller)
  rescue *REDIS_TRANSPORT_ERRORS
    false
  end

  def self.fee_cents(amount_cents, processor_type)
    fee = (amount_cents * FEE_PERCENT / 100.0).ceil
    processor_type == PayoutProcessorType::STRIPE ? [fee, MINIMUM_BANK_FEE_CENTS].max : fee
  end

  # Runs on the balances a payout has claimed, in the same transaction, so raising releases them.
  def self.verify_claim!(user, processor_type, balances)
    quote = new(user).quote_for(balances, processor_type)
    raise UnavailableError, "user #{user.id} has no early payout for the claimed balances" if quote.nil?
  end

  def initialize(seller)
    @seller = seller
  end

  # What the seller would be paid now, or nil when they can't ask for an early payout.
  def quote
    return unless self.class.enabled_for?(seller)
    return if StripePayoutProcessor.pays_user_via_stripe_connect?(seller)

    # The total includes sales still in the holding period. Once it reaches the minimum the money goes out
    # without a fee, and a seller held back only by a threshold they chose can lower it.
    unpaid_cents = seller.unpaid_balance_cents
    return if unpaid_cents <= 0
    return if unpaid_cents >= seller.minimum_payout_amount_cents || unpaid_cents >= seller.minimum_payout_threshold_cents
    return if paid_recently?

    balances = seller.unpaid_balances_up_to_date(period_end_date).includes(:merchant_account).to_a
    # Less in total than is settled means newer refunds or chargebacks that this payout would skip.
    return if unpaid_cents < balances.sum(&:amount_cents)

    processor_type = seller.current_payout_processor
    # A shortage affects the shared PayPal account. Scheduled payouts still run.
    return if processor_type == PayoutProcessorType::PAYPAL && PaypalPayoutBalance.early_payouts_blocked?

    early_quote = quote_for(balances, processor_type)
    return if early_quote.nil?
    return unless Payouts.is_user_payable(seller, period_end_date, processor_type:, payout_type: Payouts::PAYOUT_TYPE_EARLY)

    early_quote
  end

  def quote_for(balances, processor_type)
    return if balances.empty?
    return unless balances.all? { held_by_gumroad_in_usd?(_1) }

    amount_cents = balances.sum(&:amount_cents)
    early_quote = Quote.new(amount_cents:, fee_cents: self.class.fee_cents(amount_cents, processor_type), processor_type:)
    early_quote if early_quote.received_cents >= minimum_received_cents(processor_type)
  end

  # `expected_amount_cents` is the balance the seller saw when they confirmed.
  def perform(expected_amount_cents:)
    current_quote = quote
    return failure(UNAVAILABLE_MESSAGE) if current_quote.nil?
    return failure(AMOUNT_CHANGED_MESSAGE) if current_quote.amount_cents != expected_amount_cents

    payment = create_and_send(current_quote)
    return failure(OUR_PROBLEM_MESSAGE) if payment&.failure_reason == Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT
    return failure(FAILED_MESSAGE) if payment.nil? || payment.failed?

    { success: true }
  end

  private
    def period_end_date
      Date.current - User::PayoutSchedule::PAYOUT_DELAY_DAYS
    end

    def create_and_send(current_quote)
      last_payment_id = seller.payments.maximum(:id).to_i
      begin
        PayoutUsersService.new(
          date_string: period_end_date.to_s,
          processor_type: current_quote.processor_type,
          user_ids: seller.id,
          payout_type: Payouts::PAYOUT_TYPE_EARLY
        ).process
      rescue => error
        # The payout may already be on its way, so its own state below decides what the seller is told.
        ErrorNotifier.notify(error, user_id: seller.id)
      end
      seller.payments.where("id > ?", last_payment_id).order(:id).detect { _1.payout_type == Payouts::PAYOUT_TYPE_EARLY }
    end

    def paid_recently?
      seller.payments
        .where(state: [Payment::CREATING, Payment::PROCESSING, Payment::UNCLAIMED, Payment::COMPLETED])
        .where("created_at > ?", COOLDOWN.ago)
        .exists?
    end

    def held_by_gumroad_in_usd?(balance)
      balance.merchant_account.holder_of_funds == HolderOfFunds::GUMROAD &&
        balance.holding_currency.to_s == Currency::USD &&
        balance.holding_amount_cents == balance.amount_cents
    end

    def minimum_received_cents(processor_type)
      return MINIMUM_RECEIVED_CENTS unless processor_type == PayoutProcessorType::STRIPE

      local_minimum_cents = seller.payout_minimum_country&.min_cross_border_payout_amount_usd_cents.to_i
      [MINIMUM_RECEIVED_CENTS, (local_minimum_cents * LOCAL_MINIMUM_BUFFER).ceil].max
    end

    def failure(error)
      { success: false, error: }
    end
end
