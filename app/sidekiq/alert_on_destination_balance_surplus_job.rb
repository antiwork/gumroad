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
# Checking every managed account against Stripe would be too many API calls for one run, and the
# below-minimum note alone is far too common to narrow it. So the scan starts from the cause: sellers
# with a Stripe payout that came back as returned, who are still being skipped below the minimum,
# have a bank account and are not paused. Only those accounts are read on Stripe.
#
# Reports only; correcting a gap moves real money and stays a human decision.
class AlertOnDestinationBalanceSurplusJob
  include Sidekiq::Job
  include CurrencyHelper
  include DatabaseRoleRouting
  sidekiq_options retry: 1, queue: :low

  # A seller qualifies with a returned Stripe payout inside RETURNED_LOOKBACK and a below-minimum skip
  # note inside RECENT (still skipping, not a seller who has since been paid). An unledgered return
  # can sit for many months behind weekly skip notes, so the lookback is long.
  RETURNED_LOOKBACK = 2.years
  RECENT = 14.days

  # Seller ids per notes query.
  NOTE_LOOKUP_BATCH_SIZE = 1_000

  # Accounts that had a payout returned routinely keep a few dollars of FX residue; those are not
  # worth a repair each. Above this the gap is a seller's money worth booking.
  MIN_GAP_USD_CENTS = 20_00

  # Stripe counts these in thousandths, not hundredths, so their figures convert to USD at a tenth.
  # https://docs.stripe.com/currencies#three-decimal
  STRIPE_THREE_DECIMAL_CURRENCIES = %w[bhd jod kwd omr tnd].freeze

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

    # Sellers with a returned Stripe payout in RETURNED_LOOKBACK and a below-minimum skip note in
    # RECENT, newest sellers first. Both reads are lag-tolerant, so they stay on the replica.
    def candidate_user_ids
      with_replica_database do
        returned = Payment.where(state: "returned", processor: PayoutProcessorType::STRIPE)
                          .where("created_at >= ?", RETURNED_LOOKBACK.ago)
                          .distinct
                          .pluck(:user_id)

        returned.each_slice(NOTE_LOOKUP_BATCH_SIZE).flat_map do |user_ids|
          Comment.alive
                 .with_type_payout_note
                 .where(commentable_type: "User", commentable_id: user_ids, author_id: GUMROAD_ADMIN_ID)
                 .where("created_at >= ?", RECENT.ago)
                 .where("content LIKE ?", Payouts::BELOW_MINIMUM_NOTE_LIKE)
                 .distinct
                 .pluck(:commentable_id)
        end.sort.reverse
      end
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
        gap_usd_cents /= 10 if STRIPE_THREE_DECIMAL_CURRENCIES.include?(currency)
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
        "Checked #{scan[:checked]} account#{"s" if scan[:checked] != 1} of sellers with a returned Stripe payout who are still skipped below the payout minimum.",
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
        "#{entry[:stripe_cents]} #{entry[:currency]} minor units, ledger #{entry[:ledger_cents]}: " \
        "gap #{entry[:gap_cents]} (~#{entry[:gap_usd_cents]} USD cents). " \
        "Unpaid #{user.unpaid_balance_cents} USD cents against a #{user.minimum_payout_amount_cents} minimum, " \
        "last payout #{last_payout || "never"}"
    end

    def headline(count)
      return "No checked account holds more than the ledger." if count.zero?

      "#{count} Gumroad-managed Stripe account balance#{"s" if count != 1} " \
        "#{count == 1 ? "holds" : "hold"} more than the ledger records."
    end
end
