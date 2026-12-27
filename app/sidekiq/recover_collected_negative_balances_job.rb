# frozen_string_literal: true

# When a seller's Stripe account stays below zero, Stripe takes the missing money from Gumroad
# (`connect_collection_transfer`) and sets the account back to zero. The seller's debt stays in our
# ledger and later sales pay it off there, but at Stripe the money of those sales stays in the
# seller's account (gumroad-private#6881). This job moves that money to Gumroad. It writes no
# ledger entry, because the ledger already counted the debt.
#
# Stripe is the only record of what was collected and what was recovered, so there is no copy of
# ours that can go stale. With the flag off the job only reports what it would move.
class RecoverCollectedNegativeBalancesJob
  include Sidekiq::Job
  include DatabaseRoleRouting
  sidekiq_options retry: 1, queue: :low, lock: :until_executed

  # Weekly cron: a stranded lock digest must not mute the next run.
  include RecurringLockTtl
  recurring_lock_ttl max_attempt: 6.hours

  FLAG = :recover_collected_negative_balances

  # The cap on accounts one run takes money from. The rest waits for the next run.
  MAX_RECOVERIES_PER_RUN = 25

  # Not worth a transfer below this.
  MIN_RECOVERY_CENTS = 1_00

  MAX_REPORTED = 25

  def perform
    live = Feature.active?(FLAG)
    entries, errors = recoverable_accounts

    if live
      entries = entries.first(MAX_RECOVERIES_PER_RUN).filter_map do |entry|
        recover!(entry)
      rescue Stripe::StripeError => e
        errors += 1
        ErrorNotifier.notify(e, context: { stripe_account_id: entry[:merchant_account].charge_processor_merchant_id })
        nil
      end
    end
    return if entries.empty? && errors.zero?

    InternalNotificationWorker.perform_async("payouts", "Negative balances Stripe collected from Gumroad", message_for(entries, errors, live:))
  end

  private
    # Accounts that hold more than our ledger says, largest first, with what can be recovered.
    def recoverable_accounts
      entries = []
      errors = 0
      collected = collected_cents_by_account

      collected.keys.each_slice(500) do |stripe_account_ids|
        # Only US accounts can send a transfer to Gumroad's account.
        MerchantAccount.alive.charge_processor_alive.stripe
                       .where(charge_processor_merchant_id: stripe_account_ids, currency: Currency::USD, country: Compliance::Countries::USA.alpha2)
                       .includes(:user).each do |merchant_account|
          entry = entry_for(merchant_account, collected.fetch(merchant_account.charge_processor_merchant_id))
          entries << entry if entry
        rescue Stripe::StripeError => e
          errors += 1
          Rails.logger.warn("[#{self.class.name}] Stripe read failed for #{merchant_account.charge_processor_merchant_id}: #{e.class}: #{e.message}")
        end
      end

      [entries.sort_by { |entry| -entry[:amount] }, errors]
    end

    # Stripe names the connected account only in the description.
    def collected_cents_by_account
      Stripe::BalanceTransaction.list({ type: "connect_collection_transfer", limit: 100 }).auto_paging_each
                                .select { |transaction| transaction.currency == Currency::USD }
                                .group_by { |transaction| transaction.description.to_s[/acct_\w+/] }
                                .except(nil)
                                .transform_values { |transactions| -transactions.sum(&:amount) }
    end

    def entry_for(merchant_account, collected)
      surplus = surplus_cents(merchant_account)
      return if surplus < MIN_RECOVERY_CENTS

      recovered = recovered_cents(merchant_account)
      amount = [surplus, collected - recovered].min
      { merchant_account:, collected:, recovered:, amount: } if amount >= MIN_RECOVERY_CENTS
    end

    # Zero when the ledger cannot be compared with Stripe today: a payout is under way, or an unpaid
    # row is still negative. A negative row means the debt is not paid off yet, or that we topped the
    # Stripe account up and the ledger correction has not followed (AutoTopUpNegativeDestinationBalancesJob).
    def surplus_cents(merchant_account)
      return 0 unless comparable?(merchant_account)

      # Stripe first, ledger second: a sale booked in between can only make the surplus smaller.
      stripe_balance = Stripe::Balance.retrieve({}, { stripe_account: merchant_account.charge_processor_merchant_id })
      available = usd_cents(stripe_balance.available)
      total = available + usd_cents(stripe_balance.pending)
      return 0 unless comparable?(merchant_account)

      ledger = with_primary_database do
        Balance.unpaid.where(merchant_account_id: merchant_account.id).sum(:holding_amount_cents)
      end
      [total - ledger, available].min
    end

    def comparable?(merchant_account)
      with_primary_database do
        balances = Balance.where(merchant_account_id: merchant_account.id)
        balances.where(state: "processing").none? && balances.unpaid.where("holding_amount_cents < 0").none?
      end
    end

    def recovered_cents(merchant_account)
      Stripe::Transfer.list({ transfer_group: transfer_group(merchant_account), limit: 100 },
                            { stripe_account: merchant_account.charge_processor_merchant_id })
                      .auto_paging_each.sum { |transfer| transfer.amount - transfer.amount_reversed.to_i }
    end

    # Reads the account again, because a payout can have started since the scan. The key holds what
    # was recovered before, so a repeat of the same step cannot move money twice.
    def recover!(entry)
      merchant_account = entry[:merchant_account]
      entry = entry_for(merchant_account, entry[:collected])
      return unless entry

      Stripe::Transfer.create(
        { amount: entry[:amount], currency: Currency::USD, destination: STRIPE_PLATFORM_ACCOUNT_ID,
          transfer_group: transfer_group(merchant_account),
          description: "Recovery of a negative balance Stripe collected from Gumroad" },
        { stripe_account: merchant_account.charge_processor_merchant_id,
          idempotency_key: "#{transfer_group(merchant_account)}_after_#{entry[:recovered]}" }
      )
      entry
    end

    def transfer_group(merchant_account)
      "negative_balance_recovery_#{merchant_account.charge_processor_merchant_id}"
    end

    def usd_cents(amounts)
      amounts.select { |amount| amount.currency == Currency::USD }.sum(&:amount)
    end

    def message_for(entries, errors, live:)
      lines = entries.first(MAX_REPORTED).map do |entry|
        user = entry[:merchant_account].user
        "• #{user.email} (user #{user.id}), #{entry[:merchant_account].charge_processor_merchant_id}: #{entry[:amount]} USD cents"
      end

      [
        "#{live ? "Moved" : "Would move"} #{entries.sum { |entry| entry[:amount] }} USD cents from #{entries.size} seller Stripe account#{"s" if entries.size != 1} to Gumroad.",
        "These accounts hold more than our ledger shows, after Stripe collected their negative balance from Gumroad. No ledger entry is needed.",
        (live ? nil : "Nothing was moved: the flag #{FLAG} is off."),
        (errors.positive? ? "#{errors} account#{"s" if errors != 1} failed at Stripe and are not in this report." : nil),
        "",
        *lines,
        (entries.size > lines.size ? "…and #{entries.size - lines.size} more." : nil),
      ].compact.join("\n")
    end
end
