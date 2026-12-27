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
# starts from the events that can move one side without the other. Only these accounts are read:
# - a Stripe payout that came back as returned while the seller is still skipped below the minimum,
#   has a bank account and is not paused. The below-minimum note alone is far too common;
# - money Stripe collected from Gumroad because the account stayed below zero;
# - a Stripe Capital deduction, a won dispute, a refund for fraud, or a credit made by hand
#   (gumroad-private#6883). Suspended and paused sellers count here: the extra money can be Gumroad's.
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

  # How far back the other events are read.
  EVENT_LOOKBACK = 1.year

  # Credits have no index on created_at alone, so they are read from the newest id down in batches.
  CREDITS_BATCH_SIZE = 5_000

  REASON_RETURNED_PAYOUT = "returned payout"
  REASON_COLLECTED = "Stripe collected a negative balance from Gumroad"
  REASON_CAPITAL = "Stripe Capital deduction"
  REASON_DISPUTE_WON = "won dispute"
  REASON_FRAUD_REFUND = "refund for fraud"
  REASON_MANUAL_CREDIT = "credit made by hand"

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
      reasons = candidate_reasons
      user_ids = user_ids_for_this_run(reasons)
      surpluses = []
      errors = 0
      checked = 0

      User.where(id: user_ids).find_each do |user|
        next unless eligible?(user, reasons[user.id])

        managed_accounts(user).each do |merchant_account|
          checked += 1
          surpluses.concat(surpluses_for(user, merchant_account).map { |entry| entry.merge(reasons: reasons[user.id]) })
        rescue Stripe::StripeError => e
          errors += 1
          Rails.logger.warn("[#{self.class.name}] Stripe balance read failed for #{merchant_account.charge_processor_merchant_id}: #{e.class}: #{e.message}")
        end
      end

      { surpluses: surpluses.sort_by { |entry| -entry[:gap_usd_cents] }, checked:, errors:, truncated: reasons.size > MAX_SELLERS_CHECKED }
    end

    # Seller id => why the seller is checked. The reads are lag-tolerant, so they stay on the replica.
    def candidate_reasons
      collected_accounts = accounts_collected_from_gumroad

      with_replica_database do
        reasons = Hash.new { |hash, user_id| hash[user_id] = [] }
        {
          REASON_RETURNED_PAYOUT => returned_payout_user_ids,
          REASON_COLLECTED => MerchantAccount.where(charge_processor_merchant_id: collected_accounts).distinct.pluck(:user_id),
          **credit_user_ids_by_reason,
          REASON_DISPUTE_WON => Dispute.where(charge_processor_id: StripeChargeProcessor.charge_processor_id)
                                       .where("won_at >= ?", EVENT_LOOKBACK.ago).distinct.pluck(:seller_id),
          REASON_FRAUD_REFUND => fraud_refund_user_ids,
        }.each { |reason, user_ids| user_ids.compact.uniq.each { |user_id| reasons[user_id] << reason } }

        with_account = reasons.keys.each_slice(NOTE_LOOKUP_BATCH_SIZE).flat_map do |user_ids|
          MerchantAccount.alive.charge_processor_alive.stripe.where(user_id: user_ids).distinct.pluck(:user_id)
        end
        reasons.slice(*with_account)
      end
    end

    # Returned payouts and collections come first in every run. When the rest does not fit, each
    # week starts where the last one stopped, so every seller is reached within a few weeks.
    def user_ids_for_this_run(reasons)
      first, rest = reasons.keys.sort.reverse.partition { |user_id| (reasons[user_id] & [REASON_RETURNED_PAYOUT, REASON_COLLECTED]).any? }
      slots = MAX_SELLERS_CHECKED - first.size
      return first.first(MAX_SELLERS_CHECKED) if slots <= 0

      rest = rest.rotate((Date.current.beginning_of_week.jd / 7) * slots) if rest.size > slots
      first + rest.first(slots)
    end

    # Sellers with a returned Stripe payout in RETURNED_LOOKBACK and a below-minimum skip note in RECENT.
    def returned_payout_user_ids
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
      end
    end

    # Stripe names the connected account only in the description of the platform balance transaction.
    def accounts_collected_from_gumroad
      Stripe::BalanceTransaction.list(type: "connect_collection_transfer", created: { gte: EVENT_LOOKBACK.ago.to_i }, limit: 100)
                                .auto_paging_each
                                .filter_map { |transaction| transaction.description.to_s[/acct_\w+/] }
                                .uniq
    end

    def credit_user_ids_by_reason
      cutoff = EVENT_LOOKBACK.ago
      found = { REASON_CAPITAL => Set.new, REASON_MANUAL_CREDIT => Set.new }

      Credit.in_batches(of: CREDITS_BATCH_SIZE, order: :desc) do |batch|
        rows = batch.pluck(:user_id, :crediting_user_id, :created_at, Arel.sql("json_data LIKE '%stripe_loan_paydown_id%'"))
        rows.each do |user_id, crediting_user_id, created_at, capital|
          next if created_at < cutoff

          found[REASON_CAPITAL] << user_id if capital == 1
          found[REASON_MANUAL_CREDIT] << user_id if crediting_user_id.present?
        end
        break if rows.all? { |_, _, created_at, _| created_at < cutoff }
      end

      found.transform_values(&:to_a)
    end

    # One week at a time: a year of refunds is too much for one query.
    def fraud_refund_user_ids
      EVENT_LOOKBACK.ago.to_date.step(Date.current, 7).flat_map do |week|
        Refund.is_for_fraud.where(created_at: week...(week + 7)).distinct.pluck(:seller_id)
      end
    end

    # A seller with balances mid-payout has money in flight between the ledger and Stripe, which reads
    # as a gap. When a returned payout is the only reason, the point is a payout that keeps skipping: a
    # paused seller or one without a bank account would not be paid anyway.
    def eligible?(user, reasons)
      return false if user.balances.where(state: "processing").exists?
      return true if reasons != [REASON_RETURNED_PAYOUT]
      return false if user.suspended?
      return false if user.payouts_paused?

      user.active_bank_account.present?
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
        "Checked #{scan[:checked]} account#{"s" if scan[:checked] != 1} of sellers with a recent event that can move Stripe or our ledger without the other.",
        (scan[:truncated] ? "The scan stopped at #{MAX_SELLERS_CHECKED} sellers. The next weekly runs check the others." : nil),
        (scan[:errors].positive? ? "#{scan[:errors]} Stripe balance read#{"s" if scan[:errors] != 1} failed; those accounts are not in this report." : nil),
        "",
        *lines,
        (omitted.positive? ? "…and #{omitted} more." : nil),
        "",
        "Find the cause of a gap before any repair: it can be the seller's money (a returned payout " \
          "that was never booked, see gumroad-private#5903) or Gumroad's (a transfer sent twice, or a " \
          "negative balance Stripe collected from us, see gumroad-private#6639).",
      ].compact.join("\n")
    end

    def line_for(entry)
      user = entry[:user]
      last_payout = user.payments.completed.order(:created_at).last&.created_at&.to_date
      "• #{user.email} (user #{user.id}) — #{entry[:merchant_account].charge_processor_merchant_id} holds " \
        "#{entry[:stripe_cents]} #{entry[:currency]} minor units, ledger #{entry[:ledger_cents]}: " \
        "gap #{entry[:gap_cents]} (~#{entry[:gap_usd_cents]} USD cents). " \
        "Unpaid #{user.unpaid_balance_cents} USD cents against a #{user.minimum_payout_amount_cents} minimum, " \
        "last payout #{last_payout || "never"}. Checked because: #{entry[:reasons].join(", ")}"
    end

    def headline(count)
      return "No checked account holds more than the ledger." if count.zero?

      "#{count} Gumroad-managed Stripe account balance#{"s" if count != 1} " \
        "#{count == 1 ? "holds" : "hold"} more than the ledger records."
    end
end
