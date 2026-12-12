# frozen_string_literal: true

# Reports Gumroad-managed Stripe Connect accounts that hold MORE money than our ledger says they
# should (gumroad-private#5904).
#
# The payout guards only look the other way: `StripePayoutProcessor.destination_balance_drift_error`
# fires when the ledger expects more than Stripe has, and AlertOnNegativeDestinationBalancesJob scans
# negative ledger sums. When a returned payout lands back on the account but the ledger never records
# it, the seller's own money sits on Stripe while their Gumroad balance reads below the payout
# minimum. Nothing fails; the only sign is a weekly "below the minimum" note (gumroad-private#5903).
#
# Checking every managed account against Stripe would be too many API calls for one run, so the scan
# starts from that sign: sellers who keep getting the below-minimum skip note, still have a bank
# account and are not paused. Only those accounts are read on Stripe.
#
# Reports only; correcting a gap moves real money and stays a human decision.
class AlertOnDestinationBalanceSurplusJob
  include Sidekiq::Job
  include CurrencyHelper
  sidekiq_options retry: 1, queue: :low

  # A seller qualifies after this many below-minimum skip notes inside LOOKBACK, the newest of them
  # inside RECENT (still skipping, not a seller who has since been paid).
  LOOKBACK = 84.days
  MIN_SKIP_NOTES = 8
  RECENT = 14.days

  # FX rounding leaves a few cents on accounts routinely; those are not news.
  MIN_GAP_USD_CENTS = 5_00

  # The bound on Stripe calls per run. Sellers past it are not checked and the report says so.
  MAX_SELLERS_CHECKED = 3_000

  # Report at most this many lines. The alert exists to be read.
  MAX_REPORTED = 25

  def perform
    scan = self.class.scan
    return if scan[:surpluses].empty? && !scan[:truncated] && scan[:errors].zero?

    InternalNotificationWorker.perform_async("payouts", "Destination balances above the ledger", message_for(scan))
  end

  def self.scan
    new.send(:scan_for_surpluses)
  end

  private
    def scan_for_surpluses
      user_ids = candidate_user_ids
      truncated = user_ids.size > MAX_SELLERS_CHECKED
      surpluses = []
      errors = 0
      checked = 0

      User.where(id: user_ids.first(MAX_SELLERS_CHECKED)).find_each do |user|
        next unless eligible?(user)

        managed_accounts(user).each do |merchant_account|
          checked += 1
          surpluses.concat(surpluses_for(user, merchant_account))
        rescue Stripe::StripeError => e
          errors += 1
          Rails.logger.warn("[#{self.class.name}] Stripe balance read failed for #{merchant_account.charge_processor_merchant_id}: #{e.class}: #{e.message}")
        end
      end

      { surpluses: surpluses.sort_by { |entry| -entry[:gap_usd_cents] }, checked:, errors:, truncated: }
    end

    # Sellers with MIN_SKIP_NOTES or more below-minimum notes in LOOKBACK, newest inside RECENT.
    # Ordered by note count so the longest-stuck sellers are checked first when the cap cuts in.
    def candidate_user_ids
      Comment.alive
             .with_type_payout_note
             .where(commentable_type: "User", author_id: GUMROAD_ADMIN_ID)
             .where("created_at >= ?", LOOKBACK.ago)
             .where("content LIKE ?", Payouts::BELOW_MINIMUM_NOTE_LIKE)
             .group(:commentable_id)
             .having("COUNT(*) >= ? AND MAX(created_at) >= ?", MIN_SKIP_NOTES, RECENT.ago)
             .order(Arel.sql("COUNT(*) DESC"), :commentable_id)
             .pluck(:commentable_id)
    end

    # A payout to a paused seller or one without a bank account would not go out anyway, and a seller
    # with balances mid-payout has money in flight between the ledger and Stripe, which reads as a gap.
    def eligible?(user)
      return false if user.suspended?
      return false if user.payouts_paused?
      return false if user.active_bank_account.nil?
      return false if user.balances.where(state: "processing").exists?

      true
    end

    def managed_accounts(user)
      user.merchant_accounts.alive.charge_processor_alive.stripe.select(&:is_a_gumroad_managed_stripe_account?)
    end

    # One entry per currency in which Stripe holds more than the ledger, by more than the threshold.
    # Stripe's `available + pending` is compared raw: a negative pending (a refund or dispute on its
    # way out) is money that is leaving, so counting it keeps an outflow from reading as surplus.
    def surpluses_for(user, merchant_account)
      ledger = Balance.unpaid.where(merchant_account_id: merchant_account.id)
                      .group(:holding_currency).sum(:holding_amount_cents)
      stripe_balance = Stripe::Balance.retrieve({}, { stripe_account: merchant_account.charge_processor_merchant_id })

      stripe_totals = Hash.new(0)
      [*Array(stripe_balance.available), *Array(stripe_balance.pending)].each do |entry|
        stripe_totals[entry.currency.to_s] += entry.amount.to_i
      end

      stripe_totals.filter_map do |currency, stripe_cents|
        # Gumroad stores KRW in 100 subunits while Stripe reports single units, so the raw figures
        # are not comparable (the same skip as the payout guard).
        next if currency == Currency::KRW

        ledger_cents = ledger[currency].to_i
        gap_cents = stripe_cents - ledger_cents
        next unless gap_cents.positive?

        gap_usd_cents = get_usd_cents(currency, gap_cents)
        next if gap_usd_cents < MIN_GAP_USD_CENTS

        { user:, merchant_account:, currency:, stripe_cents:, ledger_cents:, gap_cents:, gap_usd_cents: }
      end
    end

    def message_for(scan)
      surpluses = scan[:surpluses]
      lines = surpluses.first(MAX_REPORTED).map { |entry| line_for(entry) }
      omitted = surpluses.size - lines.size

      [
        headline(surpluses.size),
        "Checked #{scan[:checked]} account#{"s" if scan[:checked] != 1} of sellers skipped below the payout minimum at least #{MIN_SKIP_NOTES} times in #{LOOKBACK.in_days.to_i} days.",
        (scan[:truncated] ? "The scan stopped at #{MAX_SELLERS_CHECKED} sellers, so others are not checked here." : nil),
        (scan[:errors].positive? ? "#{scan[:errors]} Stripe balance read#{"s" if scan[:errors] != 1} failed; those accounts are not in this report." : nil),
        "",
        *lines,
        (omitted.positive? ? "…and #{omitted} more." : nil),
        "",
        "Each gap is seller money on their Connect account that our ledger does not know about, so " \
          "their payouts keep skipping as below the minimum. The repair is a balance-change credit " \
          "on that Stripe account for the gap, then a payout. See gumroad-private#5903 for a worked case.",
      ].compact.join("\n")
    end

    def line_for(entry)
      user = entry[:user]
      last_payout = user.payments.completed.order(:created_at).last&.created_at&.to_date
      "• #{user.email} (user #{user.id}) — #{entry[:merchant_account].charge_processor_merchant_id} holds " \
        "#{entry[:stripe_cents]} #{entry[:currency]} cents, ledger #{entry[:ledger_cents]}: " \
        "gap #{entry[:gap_cents]} #{entry[:currency]} cents (~#{entry[:gap_usd_cents]} USD cents). " \
        "Unpaid #{user.unpaid_balance_cents} USD cents against a #{user.minimum_payout_amount_cents} minimum, " \
        "last payout #{last_payout || "never"}"
    end

    def headline(count)
      return "No checked account holds more than the ledger." if count.zero?

      "#{count} Gumroad-managed Stripe account balance#{"s" if count != 1} " \
        "#{count == 1 ? "holds" : "hold"} more than the ledger records."
    end
end
