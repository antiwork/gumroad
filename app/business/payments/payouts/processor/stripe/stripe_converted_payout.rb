# frozen_string_literal: true

# A payout that Stripe converted on the way out, because the seller's bank is registered there in another
# currency (IbanBankAccount): the account is debited in the Payment's currency and `payout.currency` is the
# bank's. When it does not arrive, Stripe credits the account in the bank's currency and never converts it
# back, so putting the balances back to `unpaid` claims money the account no longer holds in that currency.
class StripeConvertedPayout
  Return = Struct.new(:currency, :debited_cents, :returned_cents)

  def self.converted?(payment, stripe_payout)
    payment.currency.to_s != stripe_payout["currency"].to_s
  end

  # True when a payout in another currency was taken from the account in the Payment's own currency.
  def self.debited_in_payment_currency?(payment, stripe_payout)
    return false if stripe_payout["metadata"]["payment"] != payment.external_id

    debit = retrieve(payment, stripe_payout["id"])["balance_transaction"]
    debit.present? && debit["currency"].to_s == payment.currency.to_s
  end

  # What Stripe took and gave back for each converted payout that did not arrive. Read this before the
  # Payment changes state: it raises when Stripe does not show both sides, and the caller then retries with
  # the balances still held. `reversing_payout` is the payout that reversed this one, if that is how it ended.
  def self.returns(payment, stripe_payouts, reversing_payout: nil)
    stripe_payouts.select { converted?(payment, _1) }.map do |stripe_payout|
      payout = retrieve(payment, stripe_payout["id"])
      debit = payout["balance_transaction"]
      credit = reversing_payout ? reversing_payout["balance_transaction"] : payout["failure_balance_transaction"]
      if debit.blank? || credit.blank? || debit["currency"].to_s != payment.currency.to_s || !debit["net"].negative? || !credit["net"].positive?
        raise "Payout #{payment.id}: Stripe does not show what #{payout["id"]} took and gave back, so its return cannot be booked."
      end

      Return.new(credit["currency"].to_s, -debit["net"], credit["net"])
    end
  end

  # Call this in the transaction that puts the Payment's balances back to `unpaid`, so that no payout can
  # claim them in between and a retry cannot book the return twice.
  def self.book_returns!(payment, returns)
    return if returns.empty?

    usd_cents = payment.balances.sum(:amount_cents)
    # Stripe has no smaller unit than the won; Gumroad stores hundredths of it.
    paid_cents = payment.currency == Currency::KRW ? payment.amount_cents / 100 : payment.amount_cents
    merchant_account = payment.balances.map(&:merchant_account).find { _1.charge_processor_merchant_id == payment.stripe_connect_account_id }
    merchant_account ||= payment.user.merchant_accounts.find_by!(charge_processor_merchant_id: payment.stripe_connect_account_id)

    returns.group_by(&:currency).each do |currency, group|
      debited_cents = group.sum(&:debited_cents)
      Credit.create_for_payout_returned_in_other_currency!(
        returned_payment: payment,
        merchant_account:,
        usd_cents: (usd_cents * Rational(debited_cents, paid_cents)).round,
        debited_cents:,
        returned_currency: currency,
        returned_cents: group.sum(&:returned_cents)
      )
    end
  end

  def self.retrieve(payment, stripe_payout_id)
    Stripe::Payout.retrieve(
      { id: stripe_payout_id, expand: %w[balance_transaction failure_balance_transaction] },
      { stripe_account: payment.stripe_connect_account_id }
    )
  end
  private_class_method :retrieve
end
