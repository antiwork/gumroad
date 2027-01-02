# frozen_string_literal: true

class StripePayoutProcessor
  extend CurrencyHelper

  # Part of the hold comment hold_payouts_for_unaccounted_money! writes. LiftPlatformStripePauseJob reads it to
  # tell that hold apart from a repeated-failed-payouts hold, since both use the same comment author.
  UNACCOUNTED_MONEY_HOLD_MARKER = "could not be accounted for"

  # Stripe's answer when the connected account's `transfers` capability is off. A platform pause causes it,
  # and so do outstanding requirements. LiftPlatformStripePauseJob uses it to tell those failures from other
  # `cannot_pay` ones (a refused bank payout, for instance).
  MISSING_CAPABILITY_MESSAGE = /needs to have at least one of the following capabilities enabled/

  DEBIT_CARD_PAYOUT_MAX = 300_000
  INSTANT_PAYOUT_FEE_PERCENT = 3
  # Instant (and daily) payouts can be any settled amount at or above Stripe's
  # practical floor. Weekly/monthly/quarterly still use Payouts::MIN_AMOUNT_CENTS ($100).
  # Stripe Instant Payouts reject amounts below ~$0.50; $1 matches GUMROAD_HELD_USD_MIN_TRANSFER_CENTS.
  MINIMUM_INSTANT_PAYOUT_AMOUNT_CENTS = 1_00
  MAXIMUM_INSTANT_PAYOUT_AMOUNT_CENTS = 9_999_00

  # USD amounts below Stripe's destination-currency minimum get accepted by `Stripe::Transfer.create`
  # (debiting the platform) but never settle a `balance_transaction` on the destination — funds get
  # stranded with no error path. Stripe's per-currency minimums top out near $0.55 USD equivalent
  # for major currencies, so this source-side floor clears them with margin. Source balances under
  # the floor stay `unpaid` and roll forward to the next cycle.
  GUMROAD_HELD_USD_MIN_TRANSFER_CENTS = 1_00

  # Money transferred into a cross-border-payouts Stripe Connect account becomes payable ~24h later
  # (the funds land in the destination's `pending` balance and settle on the account's schedule).
  # Attempting the bank payout before then fails with `balance_insufficient` and reverses the
  # transfer, losing the FX spread. So those payouts are scheduled this far out instead of run
  # immediately.
  CROSS_BORDER_PAYOUT_DELAY = 25.hours
  # A failed payout's reversal waits this long past a sibling's deferred bank payout, and stops
  # waiting on a sibling older than the delay plus this, so a lost job cannot hold it forever.
  DEFERRED_REVERSAL_GRACE = 2.hours

  # How long a connected account's payable-currency set (see `pay_out_currencies`) is reused before
  # asking Stripe again. Long enough that one payout run pays one API round-trip per account, short
  # enough that a balance drained by an earlier payout in the same run isn't still called payable.
  PAY_OUT_CURRENCIES_CACHE_TTL = 10.minutes

  # Onetime::TriageUnlinkedStripeBankAccounts matches notes on this wording.
  UNLINKED_BANK_ACCOUNT_SKIP_REASON = "was skipped because the payout bank account was not correctly set up."

  def self.is_user_payable(user, amount_payable_usd_cents, add_comment: false, from_admin: false, payout_type: Payouts::PAYOUT_TYPE_STANDARD)
    payout_date = Time.current.to_fs(:formatted_date_full_month)

    # If a user's previous payment is still processing (and not stuck, see
    # Payment::STUCK_PROCESSING_AGE), don't allow for new payments.
    processing_payment_ids = user.payments.blocking_next_payout.ids
    if processing_payment_ids.any?
      user.add_payout_note(content: "Payout on #{payout_date} was skipped because there was already a payout in processing.") if add_comment
      return false
    end

    # Return true if user has a Stripe account connected
    return true if pays_user_via_stripe_connect?(user)

    # Don't payout users who don't have a bank account
    if user.active_bank_account.nil?
      user.add_payout_note(content: "Payout on #{payout_date} was skipped because a bank account wasn't added at the time.") if add_comment
      return false
    end

    # Rows saved before the settings form refused these numbers still hold them.
    if user.active_bank_account.third_party_account_number?
      user.add_payout_note(content: "Payout on #{payout_date} was skipped because the IBAN saved at the time belongs to someone else, such as a bank or company. We can send your payouts once the IBAN of a bank account in your name is saved in your payment settings.") if add_comment
      return false
    end

    # Don't payout users whose bank account is not linked to a bank account at Stripe
    if user.active_bank_account.stripe_bank_account_id.blank? || user.stripe_account.nil?
      user.add_payout_note(content: "Payout on #{payout_date} #{UNLINKED_BANK_ACCOUNT_SKIP_REASON}") if add_comment
      return false
    end

    if payout_type == Payouts::PAYOUT_TYPE_INSTANT
      if amount_payable_usd_cents < StripePayoutProcessor::MINIMUM_INSTANT_PAYOUT_AMOUNT_CENTS
        user.add_payout_note(content: "Instant Payout on #{payout_date} was skipped because the account balance was less than the minimum instant payout amount of $1.") if add_comment
        return false
      end

      if amount_payable_usd_cents > StripePayoutProcessor::MAXIMUM_INSTANT_PAYOUT_AMOUNT_CENTS
        user.add_payout_note(content: "Instant Payout on #{payout_date} was skipped because the account balance was greater than the maximum instant payout amount of $9999.") if add_comment
        return false
      end
    end

    true
  end

  # Whether this seller is paid through a Stripe account they connected themselves.
  #
  # Such a seller is paid by Stripe directly, with no bank account on file with us at all, which is
  # why is_user_payable returns true for them before it looks for one. Brazilian connected accounts
  # are the exception: Stripe cannot pay them out, so they fall through to the PayPal processor.
  #
  # Kept here as one predicate because PaypalPayoutProcessor.terminal_failure_blocking_payouts?
  # has to agree with this gate exactly — it decides whether to tell a seller their payouts have
  # stopped, and a second copy of the condition would drift from the gate and start saying that to
  # sellers Stripe is paying every week.
  def self.pays_user_via_stripe_connect?(user)
    user.has_stripe_account_connected? && !user.stripe_connect_account.is_a_brazilian_stripe_connect_account?
  end

  def self.has_valid_payout_info?(user)
    # Same carve-out as is_user_payable above: a Brazilian connected account is paid by Stripe
    # directly and has no rail for Gumroad-held balances, so it must still satisfy the bank checks.
    return true if user.has_stripe_account_connected? && !user.has_brazilian_stripe_connect_account?
    # Don't payout users who don't have a bank account
    return false if user.active_bank_account.nil?
    # Don't payout users whose saved account is known to belong to someone else
    return false if user.active_bank_account.third_party_account_number?
    # Don't payout users whose bank account is not linked to a bank account at Stripe
    return false if user.active_bank_account.stripe_bank_account_id.blank?
    # Don't payout users who don't have an active Stripe merchant account
    return false if user.stripe_account.nil?

    true
  end

  # Public: Determines if the processor can payout the balance. Since
  # balances can be being held either by Gumroad or by specific processors
  # a balance may not be payable by a processor if the balance is not
  # being held by Gumroad.
  #
  # This payout processor can payout any balance that's held by Stripe,
  # where the purchase was charged on a creator's own Stripe account.
  def self.is_balance_payable(balance)
    case balance.merchant_account.holder_of_funds
    when HolderOfFunds::STRIPE
      # A debt in a currency this account cannot pay out is not claimed: it would form a group of its
      # own and hold every payable one. `Payouts.create_payments` still counts it against the seller
      # through `unpayable_currency_group?`, reading the whole unpaid ledger.
      pay_out_currency?(balance.merchant_account, balance.holding_currency)
    when HolderOfFunds::GUMROAD
      true
    else
      false
    end
  end

  # Public: True for a `payout_groups` group none of whose balances this processor would claim, so
  # it can never form a payout of its own.
  def self.unpayable_currency_group?(group_balances)
    group_balances.present? &&
      group_balances.none? { |balance| is_balance_payable(balance) || pay_out_currencies_unknown?(balance.merchant_account) }
  end

  # Unsupported currencies stay unpaid rather than creating a payout Stripe will reject.
  def self.pay_out_currency?(merchant_account, currency)
    currency = currency.to_s
    return false if currency.blank?
    return true if currency == merchant_account.currency.to_s

    pay_out_currencies(merchant_account).include?(currency)
  end

  # Currencies a connected account can pay out right now: it holds a positive Stripe balance in
  # them AND has a bank account there to receive them. Memoised for PAY_OUT_CURRENCIES_CACHE_TTL so
  # one payout run asks Stripe once per account, not once per balance.
  def self.pay_out_currencies(merchant_account)
    stripe_account_id = merchant_account.charge_processor_merchant_id
    return [] if stripe_account_id.blank?

    cached = pay_out_currencies_cache[stripe_account_id]
    unless cached.present? && cached[:fetched_at] > PAY_OUT_CURRENCIES_CACHE_TTL.ago
      probe_failed = false
      external_accounts, held = begin
        [
          Stripe::Account.list_external_accounts(stripe_account_id, { limit: 100 })
            .map { |external_account| [external_account.id, external_account.currency.to_s] },
          Stripe::Balance.retrieve({}, { stripe_account: stripe_account_id }).available
            .filter_map { |balance| balance.currency.to_s if balance.amount.positive? }
        ]
      rescue Stripe::StripeError
        # A currency we cannot prove is payable stays unpaid and rolls into the next run, rather than
        # producing a payout Stripe will reject and a failure email for the seller.
        probe_failed = true
        [[], []]
      rescue StandardError => e
        # Anything else reaching the client (bad credentials, an unmocked HTTP layer in specs, a bug in
        # the probe itself) must not fail the whole payout run for the seller: same safe direction as
        # above, but logged loudly because this class of error is not expected.
        Rails.logger.warn("StripePayoutProcessor: payable-currency probe failed for #{stripe_account_id}: #{e.class}: #{e.message}")
        probe_failed = true
        [[], []]
      end
      cached = pay_out_currencies_cache[stripe_account_id] = { external_accounts:, held:, fetched_at: Time.current, probe_failed: }
    end

    external_accounts = cached[:external_accounts]
    # A foreign-currency payout names no destination, so Stripe pays the account's default bank for
    # that currency. Replacing a payout method leaves a bank in another currency attached at Stripe,
    # so on the seller's live account only their active bank counts. A retired account's drain keeps
    # paying the bank that account kept. Filtered on every read, since the bank can change mid-cache.
    if merchant_account.active? && merchant_account.is_a_gumroad_managed_stripe_account?
      active_bank_account = merchant_account.user.active_bank_account
      active_bank_id = active_bank_account.stripe_external_account_id if active_bank_account&.stripe_connect_account_id == stripe_account_id
      external_accounts = external_accounts.select { |id, _currency| id == active_bank_id }
    end
    external_accounts.map(&:last) & cached[:held]
  end

  # Public: True when the last probe for this account failed, so an empty `pay_out_currencies` does
  # not prove the account holds none of a currency.
  def self.pay_out_currencies_unknown?(merchant_account)
    pay_out_currencies(merchant_account)
    pay_out_currencies_cache.dig(merchant_account.charge_processor_merchant_id, :probe_failed) == true
  end

  def self.pay_out_currencies_cache
    @pay_out_currencies_cache ||= {}
  end

  # Public: Aggregate-level filter run after `is_balance_payable`. Drops Gumroad-held USD balances
  # whose summed amount would force a cross-border internal transfer below Stripe's destination
  # minimum (see `GUMROAD_HELD_USD_MIN_TRANSFER_CENTS`). Skipped balances stay `unpaid` and roll
  # forward to the next payout. Returns the surviving balances.
  def self.filter_aggregate_payable_balances(user, balances)
    return balances if balances.empty?

    merchant_account, balances_held_by_gumroad, _ = get_payout_details(user, balances)
    return balances if merchant_account.nil?
    return balances if merchant_account.currency.to_s == Currency::USD
    return balances if balances_held_by_gumroad.empty?

    total_usd_cents = balances_held_by_gumroad.sum(&:holding_amount_cents)
    return balances if total_usd_cents >= GUMROAD_HELD_USD_MIN_TRANSFER_CENTS

    balances - balances_held_by_gumroad
  end

  # Public: Get the payout destination and categorized balances for a user
  def self.get_payout_details(user, balances)
    balances_by_holder_of_funds = balances.group_by { |balance| balance.merchant_account.holder_of_funds }
    balances_held_by_gumroad = balances_by_holder_of_funds[HolderOfFunds::GUMROAD] || []
    balances_held_by_stripe = balances_by_holder_of_funds[HolderOfFunds::STRIPE] || []

    merchant_account = destination_merchant_account(user, balances_held_by_stripe)

    return merchant_account, balances_held_by_gumroad, balances_held_by_stripe
  end

  # Public: The merchant account a payout for this user is created on. Extracted so eligibility
  # (User#stripe_accounts_seasoned_for_instant_payouts?) asks the same question instead of a second
  # copy of the rule.
  def self.destination_merchant_account(user, balances_held_by_stripe)
    # Prefer the connected Stripe standard account once there's nothing left on the custom
    # connect account; balances_held_by_stripe drains to zero over time as new sales route
    # directly to the standard account.
    if user.has_stripe_account_connected? && balances_held_by_stripe.blank?
      user.stripe_connect_account
    else
      user.stripe_account || balances_held_by_stripe[0]&.merchant_account
    end
  end

  # Never sum cents held in different currencies or on different Stripe accounts.
  def self.payout_groups(user, balances)
    drained_groups, balances = split_retired_account_groups(balances)
    merchant_account, balances_held_by_gumroad, balances_held_by_stripe = get_payout_details(user, balances)
    groups = drained_groups

    # Every Stripe-held group pays out through the account the user-level lookup picked; a balance
    # still parked on a replaced account keeps its own group so preparation fails it as a mismatch
    # instead of paying through an account Gumroad considers closed.
    balances_held_by_stripe
      .group_by { |balance| [balance.merchant_account_id, balance.holding_currency.to_s] }
      .each do |(merchant_account_id, currency), stripe_balances|
        # A takeover-retired account is refused as retired, so its held money never counts against the new rail.
        held_on = stripe_balances.first.merchant_account
        groups[[merchant_account_id, currency]] = [held_on.retired_by_adoption? ? held_on : merchant_account, currency, stripe_balances]
      end

    if balances_held_by_gumroad.present?
      # Gumroad-held funds are transferred into the connected account in USD and then paid out in
      # that account's own currency, so they belong to the group for that account and currency.
      # With no merchant account to pay into they still get a group, so preparation fails that
      # Payment and returns the claimed balances to `unpaid` instead of dropping them silently.
      key = merchant_account.present? ? [merchant_account.id, merchant_account.currency.to_s] : [nil, nil]
      if groups.key?(key)
        groups[key][2].concat(balances_held_by_gumroad)
      else
        groups[key] = [merchant_account, merchant_account&.currency&.to_s, balances_held_by_gumroad]
      end
    end

    groups.values
  end

  # Public: Money left on a retired Gumroad-managed account is paid out from that account, as its own
  # group, when it is all one currency and sums positive. Anything else (debts, mixed currencies) stays
  # in the user-level group so it is refused as before. Returns `[groups_by_key, remaining_balances]`.
  def self.split_retired_account_groups(balances)
    drained = {}
    retired = balances.select do |balance|
      account = balance.merchant_account
      account.holder_of_funds == HolderOfFunds::STRIPE && drainable_retired_account?(account)
    end
    retired.group_by(&:merchant_account_id).each do |account_id, group|
      # Also count balances still unclaimed here: one that failed the payable check must block the drain.
      currencies = Balance.where(merchant_account_id: account_id, state: %w[unpaid processing]).distinct.pluck(:holding_currency).map(&:to_s)
      next unless currencies.one?

      currency = currencies.first
      next unless group.sum(&:holding_amount_cents).positive? && group.sum(&:amount_cents).positive?
      next unless pay_out_currency?(group.first.merchant_account, currency)

      drained[[account_id, currency]] = [group.first.merchant_account, currency, group]
    end
    [drained, balances - drained.values.flat_map(&:last)]
  end

  def self.drainable_retired_account?(merchant_account)
    !merchant_account.retired_by_adoption? && !merchant_account.active? && merchant_account.is_a_gumroad_managed_stripe_account?
  end

  # Include soft-deleted rows, since the retired account's former bank is usually no longer the live
  # bank, but prefer a live row over a newer deleted one.
  def self.bank_account_for_retired_account(merchant_account)
    merchant_account.user.bank_accounts
      .where(stripe_connect_account_id: merchant_account.charge_processor_merchant_id)
      .where.not(stripe_bank_account_id: nil)
      .order(Arel.sql("bank_accounts.deleted_at IS NULL DESC"), created_at: :desc, id: :desc)
      .first
  end
  private_class_method :bank_account_for_retired_account

  def self.instantly_payable_amount_cents_on_stripe(user)
    active_bank_account = user.active_bank_account
    return 0 if active_bank_account.blank?


    balance = Stripe::Balance.retrieve(
      { expand: ["instant_available.net_available"] },
      { stripe_account: active_bank_account.stripe_connect_account_id }
    )

    balance.try(:instant_available)
      &.first
      &.try(:net_available)
      &.find { _1["destination"] == active_bank_account.stripe_bank_account_id }
      &.[]("amount") || 0
  end

  # Public: Takes the actions required to prepare the payment, that include:
  #   * Setting the currency.
  #   * Setting the amount_cents.
  # Returns an array of errors.
  def self.prepare_payment_and_set_amount(payment, balances, merchant_account = nil, payout_currency = nil)
    failed = false
    failure_reason = nil
    transfer_requested = false
    # The batch claimed all groups before the first transfer could fail.
    return stop_for_unresolved_debt(payment) if payment.user.payments.stripe_debt_unresolved.exists?

    destination_account, balances_held_by_gumroad, balances_held_by_stripe = get_payout_details(payment.user, balances)
    # Callers that already grouped the balances (see `payout_groups`) pass the group's own account;
    # everything else keeps the destination the user-level lookup picked.
    merchant_account ||= destination_account

    if merchant_account.nil?
      payment.bank_account = nil
      payment.mark_failed!
      return ["Cannot process payout: no valid merchant account found for user."]
    end

    # Held balances can still name a retired account. Stop before transferring more funds
    # into it, without discarding the ledger obligations attached to those balances.
    drains_retired_account = !merchant_account.active? && drainable_retired_account?(merchant_account) &&
      balances_held_by_gumroad.empty? && balances_held_by_stripe.present? &&
      balances_held_by_stripe.all? { |b| b.merchant_account_id == merchant_account.id } &&
      balances_held_by_stripe.sum(&:holding_amount_cents).positive?
    # A drained payout goes out from the retired account, to the external account that account kept —
    # not to the seller's current bank, which belongs to whichever account replaced it. Naming that
    # external account is what makes `perform_payment` address the retired account explicitly.
    no_bank_on_retired_account = false
    payment.retired_account_drain = true if drains_retired_account
    if drains_retired_account && payment.bank_account&.stripe_connect_account_id != merchant_account.charge_processor_merchant_id
      payment.bank_account = bank_account_for_retired_account(merchant_account)
      # With no external account left on record there is nothing to pay out to, and the seller's
      # current bank is on another account, so refusing is the only option that cannot send the money
      # to the wrong institution. The drain is not offered.
      no_bank_on_retired_account = payment.bank_account.nil?
    end
    unless merchant_account.active? || (drains_retired_account && !no_bank_on_retired_account)
      message = retired_destination_error(merchant_account, balances_held_by_stripe, no_destination_bank: no_bank_on_retired_account)
      payment.stripe_connect_account_id = merchant_account.charge_processor_merchant_id
      payment.error_message = message.truncate(1000)
      payment.mark_failed!(Payment::FailureReason::DESTINATION_ACCOUNT_RETIRED)
      payment.errors.add(:base, message)
      return [message]
    end

    # The payout can only move the balances of one currency: a Stripe payout is created in a single
    # currency and Stripe's account balance is per currency, so cents of two currencies can never be
    # summed into one wire amount.
    stripe_currencies = balances_held_by_stripe.map { |b| b.holding_currency.to_s }.uniq
    payout_currency = payout_currency.presence ||
      (stripe_currencies.size == 1 ? stripe_currencies.first : merchant_account.currency.to_s)
    payout_currency = payout_currency.to_s
    payment.bank_account = nil if payout_currency != merchant_account.currency.to_s

    # A currency mismatch would turn nominal cents into a different amount of money.
    mismatched_stripe_balances = balances_held_by_stripe.reject do |b|
      b.holding_currency.to_s == payout_currency && b.merchant_account_id == merchant_account.id
    end
    unpayable_stripe_balances = (balances_held_by_stripe - mismatched_stripe_balances)
      .reject { |b| pay_out_currency?(b.merchant_account, b.holding_currency) }
    mismatched_gumroad_balances = balances_held_by_gumroad.reject { |b| b.holding_currency == Currency::USD }
    if balances_held_by_gumroad.any? && payout_currency != merchant_account.currency.to_s
      # Gumroad-held funds reach the seller as a USD transfer into the connected account and are then
      # paid out in that account's currency, so they cannot ride a payout made in another currency.
      mismatched_gumroad_balances += balances_held_by_gumroad
    end
    if mismatched_stripe_balances.any? || unpayable_stripe_balances.any? || mismatched_gumroad_balances.any?
      mismatched_ids = (mismatched_stripe_balances + unpayable_stripe_balances + mismatched_gumroad_balances).map(&:id)
      message = "Cannot process payout: balances #{mismatched_ids} have holding_currency that does not match the payout currency."
      payment.error_message = message.truncate(1000)
      payment.mark_failed!(Payment::FailureReason::CURRENCY_MISMATCH)
      return [message]
    end

    payment.stripe_connect_account_id = merchant_account.charge_processor_merchant_id
    payment.currency = payout_currency
    payment.amount_cents = 0

    drift_error, drift_failure_reason = destination_balance_drift_error(merchant_account, balances_held_by_stripe, payout_currency:)
    if drift_error
      payment.error_message = drift_error.truncate(1000)
      payment.mark_failed!(drift_failure_reason)
      payment.errors.add(:base, drift_error)
      return [drift_error]
    end

    payment.amount_cents += balances_held_by_stripe.sum(&:holding_amount_cents)

    # If the user is being paid out funds held by Gumroad, transfer those funds to the creators Stripe account.
    amount_cents_held_by_gumroad = balances_held_by_gumroad.sum(&:holding_amount_cents)
    if payment.payout_type == Payouts::PAYOUT_TYPE_EARLY
      # Kept back in USD before the transfer, so the whole amount that reaches the seller's account is theirs.
      payment.gumroad_fee_cents = EarlyPayoutsService.fee_cents(amount_cents_held_by_gumroad, PayoutProcessorType::STRIPE)
      amount_cents_held_by_gumroad -= payment.gumroad_fee_cents
    end
    if amount_cents_held_by_gumroad > 0
      # Past this point Stripe may have accepted the transfer even if we never see the response, so
      # a dropped connection here is not the same as one raised while building the request.
      transfer_requested = true
      internal_transfer = StripeTransferInternallyToCreator.transfer_funds_to_account(
        message_why: "Funds held by Gumroad for Payment #{payment.external_id}.",
        stripe_account_id: payment.stripe_connect_account_id,
        currency: Currency::USD,
        amount_cents: amount_cents_held_by_gumroad,
        metadata: {
          payment: payment.external_id
        }.merge(StripeMetadata.build_metadata_large_list(balances_held_by_gumroad.map(&:external_id),
                                                         key: :balances,
                                                         separator: ",",
                                                         # 1 key (`payment`) already added above so allow max - 1 more keys
                                                         max_key_length: StripeMetadata::STRIPE_METADATA_MAX_KEYS_LENGTH - 1))
      )
      # Record the transfer before doing anything else that can fail. Everything below here —
      # the destination-charge retrieve, its 429s, the balance-transaction wait — runs AFTER the
      # money has left Gumroad, and `reverse_internal_transfer!` keys off this field. Assigning
      # it later meant a failure in that window left the funds on the seller's connected account
      # with nothing recording them, so they could be neither reversed nor reconciled.
      payment.stripe_internal_transfer_id = internal_transfer.id
      destination_payment = nil
      3.times do |attempt|
        destination_payment = Stripe::Charge.retrieve(
          {
            id: internal_transfer.destination_payment,
            expand: %w[balance_transaction]
          },
          { stripe_account: payment.stripe_connect_account_id }
        )
        break if destination_payment.balance_transaction.present?
        raise "Balance transaction not yet available for destination payment #{destination_payment.id}" if attempt == 2
        sleep(2)
      end
      payment.amount_cents += destination_payment.balance_transaction.amount
    elsif amount_cents_held_by_gumroad < 0
      # The seller owes Gumroad. The money that covers the debt is on the seller's Stripe account, so it
      # has to move to Gumroad before the rest is paid out; otherwise the debt is marked paid for nothing.
      debt_cents = amount_cents_held_by_gumroad.abs
      if debt_collectable_by_transfer?(merchant_account)
        if payment.amount_cents <= debt_cents
          message = "Cannot process payout: the balances held by Stripe do not cover the debt to Gumroad."
          payment.error_message = message
          payment.mark_failed!
          payment.errors.add(:base, message)
          return [message]
        end

        # Recovery must know a transfer may exist even if this worker never gets Stripe's reply.
        payment.update!(stripe_debt_unresolved: true)
        transfer = transfer_debt_to_gumroad(payment, balances_held_by_gumroad, debt_cents)
        payment.stripe_debt_transfer_id = transfer&.id
        payment.stripe_debt_unresolved = false
      end

      if payment.stripe_debt_transfer_id.present?
        payment.amount_cents -= debt_cents
        payment.save!
      else
        leave_balances_unpaid!(payment, balances_held_by_gumroad)
      end
    end
    # For HUF and TWD, Stripe only supports payout amount cents that are divisible by 100 (Ref: https://stripe.com/docs/currencies#special-cases)
    # So we discard the mod hundred amount when making the payout, but mark the entire amount as paid on our end.
    payment.amount_cents -= payment.amount_cents % 100 if [Currency::HUF, Currency::TWD].include?(payment.currency)

    # Our currencies.yml assumes KRW to have 100 subunits, and that's how we store them in the database.
    # However, Stripe treats KRW as a single-unit currency. So we convert the value here.
    payment.amount_cents = payment.amount_cents * 100 if payment.currency == Currency::KRW

    # For instant payouts, the amount has to be net of instant payout fees.
    if payment.payout_type == Payouts::PAYOUT_TYPE_INSTANT
      payment.amount_cents = (payment.amount_cents * 100.0 / (100 + INSTANT_PAYOUT_FEE_PERCENT)).floor
    end

    []
  rescue Stripe::InvalidRequestError => e
    failed = true
    payment.error_message = e.message.to_s.truncate(1000)
    failure_reason = stripe_invalid_request_error_failure_reason(e)
    # A known account-state failure (missing capabilities, outstanding requirements, etc.) is not an
    # unexpected error — the failure reason drives the "cannot pay" email to the creator, and
    # reporting each occurrence to Sentry only creates noise. Only truly unexpected
    # InvalidRequestErrors get reported.
    ErrorNotifier.notify(e) if failure_reason.nil?
    [e.message]
  rescue Stripe::AuthenticationError, Stripe::APIConnectionError => e
    failed = true
    # If the connection dropped around `Transfer.create` we have no transfer id, so the reversal
    # below cannot send the funds back and we cannot tell whether Stripe moved them at all. The
    # gem's idempotency key is per call, so a retry would be a second transfer.
    failure_reason = if transfer_requested && payment.stripe_internal_transfer_id.nil?
      Payment::FailureReason::PAYOUT_OUTCOME_UNKNOWN
    else
      Payment::FailureReason::PROCESSOR_UNAVAILABLE
    end
    payment.error_message = "#{e.class.name}: #{e.message}".truncate(1000)
    raise
  rescue Stripe::RateLimitError => e
    # Stripe's own retries deliberately exclude 429s, so this reaches us on the first response.
    failed = true
    payment.stripe_debt_unresolved = false if payment.stripe_debt_unresolved?
    failure_reason = Payment::FailureReason::PROCESSOR_RATE_LIMITED
    payment.error_message = e.message.to_s.truncate(1000)
    ErrorNotifier.notify(e)
    [e.message]
  rescue Stripe::StripeError => e
    failed = true
    payment.error_message = e.message.to_s.truncate(1000)
    ErrorNotifier.notify(e)
    [e.message]
  rescue RuntimeError => e
    failed = true
    failure_reason = Payment::FailureReason::PROCESSOR_UNAVAILABLE
    payment.error_message = "#{e.class.name}: #{e.message}".truncate(1000)
    raise
  rescue StandardError => e
    failed = true
    failure_reason = if transfer_requested && payment.stripe_internal_transfer_id.nil?
      Payment::FailureReason::PAYOUT_OUTCOME_UNKNOWN
    else
      Payment::FailureReason::PROCESSOR_UNAVAILABLE
    end
    payment.error_message = "#{e.class.name}: #{e.message}".truncate(1000)
    raise
  ensure
    if failed
      payment.mark_failed!(failure_reason)
      reverse_internal_transfer_or_hold_payouts!(payment, failure_reason)
    end
  end

  def self.stop_for_unresolved_debt(payment)
    message = "Payout stopped until the earlier Stripe debt transfer is reconciled."
    return [message] if payment.stripe_debt_unresolved? || payment.stripe_transfer_id.present?

    payment.error_message = message
    payment.mark_failed!(Payment::FailureReason::STRIPE_DEBT_PENDING)
    reverse_internal_transfer_or_hold_payouts!(payment, payment.failure_reason)
    [message]
  end
  private_class_method :stop_for_unresolved_debt

  # Stripe lets Gumroad move money out of a connected account only for US accounts it manages.
  def self.debt_collectable_by_transfer?(merchant_account)
    merchant_account.is_a_gumroad_managed_stripe_account? &&
      merchant_account.country == Compliance::Countries::USA.alpha2 &&
      merchant_account.currency.to_s == Currency::USD
  end
  private_class_method :debt_collectable_by_transfer?

  # Returns the transfer, or nil when Stripe refused it and so moved nothing.
  def self.transfer_debt_to_gumroad(payment, balances, debt_cents)
    transfer = Stripe::Transfer.create(
      {
        amount: debt_cents,
        currency: Currency::USD,
        destination: STRIPE_PLATFORM_ACCOUNT_ID,
        description: "Debt to Gumroad collected from Payment #{payment.external_id}.",
        metadata: {
          payment: payment.external_id
        }.merge(StripeMetadata.build_metadata_large_list(balances.map(&:external_id),
                                                         key: :balances,
                                                         separator: ",",
                                                         # Reserve a key for `payment`.
                                                         max_key_length: StripeMetadata::STRIPE_METADATA_MAX_KEYS_LENGTH - 1))
      },
      { stripe_account: payment.stripe_connect_account_id, idempotency_key: "payout_debt_#{payment.external_id}" }
    )
    raise "Stripe returned no debt transfer ID" if transfer&.id.blank?

    transfer
  rescue Stripe::InvalidRequestError => e
    ErrorNotifier.notify(e, payment_id: payment.id)
    nil
  end
  private_class_method :transfer_debt_to_gumroad

  # Takes the balances out of this payout, so that money the seller earns later covers them.
  def self.leave_balances_unpaid!(payment, balances)
    Payment.transaction do
      payment.save! if payment.has_changes_to_save?
      payment.balances.delete(*balances)
      balances.each(&:mark_unpaid!)
    end
  end
  private_class_method :leave_balances_unpaid!

  # Aborts the payout cycle when Gumroad's recorded view of `balances_held_by_stripe` exceeds the
  # actual `available + pending` balance at the destination Stripe account. Catches FX drift before
  # any internal transfer fires, preventing the transfer/payout-fail/reverse/FX-residual-Credit loop
  # that otherwise compounds the gap each cycle. Pending is included so settling funds (the typical
  # 2-7 day post-charge window) are not flagged as drift — only truly missing funds are.
  # Returns `[message, failure_reason]`, or nil when the destination is coherent.
  def self.destination_balance_drift_error(merchant_account, balances_held_by_stripe, payout_currency: nil)
    return nil unless merchant_account.is_a_gumroad_managed_stripe_account?
    return nil if balances_held_by_stripe.empty?

    # The group's balances are all held in one currency (see `prepare_payment_and_set_amount`), which
    # is the balance this payout drains — not necessarily the account's own currency.
    destination_currency = (payout_currency.presence || merchant_account.currency).to_s
    expected_destination_cents = balances_held_by_stripe.sum(&:holding_amount_cents)

    # A negative destination total is drift only when the USD ledger DISAGREES with it: FX residue
    # leaves `amount_cents: 0` against a negative holding, so the seller's USD balance reads whole
    # while the wire is short. Refund netting carries the debit on both sides and pays out
    # coherently — measured ~4x more common than residue, so tripping on the sign alone would block
    # sellers who are paid correctly today. Checked ahead of the currency skips below because it
    # compares two of our own numbers and needs nothing from Stripe.
    usd_ledger_cents = balances_held_by_stripe.sum(&:amount_cents)
    if expected_destination_cents.negative? && !usd_ledger_cents.negative?
      message = "Destination ledger is negative on #{merchant_account.charge_processor_merchant_id}: " \
                "balances held at Stripe sum to #{expected_destination_cents} " \
                "#{destination_currency} cents while their USD ledger reads #{usd_ledger_cents} " \
                "cents, across #{balances_held_by_stripe.size} " \
                "balance#{"s" if balances_held_by_stripe.size != 1} " \
                "(#{negative_balance_ids(balances_held_by_stripe).join(", ")}). Paying out would subtract " \
                "the difference from the wire amount without it appearing in the seller's balance. " \
                "Reconcile the destination balance before retry." \
                "#{retired_account_balances_hint(merchant_account)}"
      return [message, Payment::FailureReason::DESTINATION_LEDGER_NEGATIVE]
    end

    return nil if expected_destination_cents <= 0

    # KRW: Gumroad stores 100 subunits while Stripe reports single-unit, so the raw cents comparison
    # is off by 100x and would always flag drift for healthy accounts. Skipping is safer than
    # encoding the divergence here; revisit if KRW sellers report stuck payouts.
    return nil if destination_currency == Currency::KRW

    required_cents = expected_destination_cents
    2.times do |attempt|
      stripe_balance = Stripe::Balance.retrieve({}, { stripe_account: merchant_account.charge_processor_merchant_id })
      available_cents = stripe_balance.available&.find { |b| b.currency == destination_currency }&.amount || 0
      # Negative pending adjustments do not reduce what Stripe already makes available.
      pending_cents = [stripe_balance.pending&.find { |b| b.currency == destination_currency }&.amount || 0, 0].max
      reachable_cents = available_cents + pending_cents

      # A second payout can claim an unpaid row between reads without debiting Stripe yet.
      # Keep the larger requirement, with this payout as the minimum.
      later_unpaid_cents = later_unpaid_holding_cents(merchant_account, balances_held_by_stripe, destination_currency)
      required_cents = [required_cents, expected_destination_cents + later_unpaid_cents].max
      return nil if reachable_cents >= required_cents

      # A sale can post between the Stripe snapshot and the ledger read. Check both again once.
      next if attempt.zero? && reachable_cents >= expected_destination_cents

      gap_cents = required_cents - reachable_cents
      message = "Destination Stripe balance mismatch on #{merchant_account.charge_processor_merchant_id}: " \
                "expected #{required_cents} #{destination_currency} cents " \
                "(#{expected_destination_cents} in this payout + #{required_cents - expected_destination_cents} unpaid after it), " \
                "Stripe has #{available_cents} cents available + #{pending_cents} cents pending (gap: #{gap_cents} cents). " \
                "Reconcile destination balance before retry." \
                "#{retired_account_balances_hint(merchant_account)}"
      return [message, Payment::FailureReason::INSUFFICIENT_FUNDS]
    end
  end
  private_class_method :destination_balance_drift_error

  def self.later_unpaid_holding_cents(merchant_account, balances_held_by_stripe, currency)
    ApplicationRecord.connected_to(role: :writing) do
      Balance.uncached do
        Balance.unpaid
          .where(user_id: merchant_account.user_id, merchant_account_id: merchant_account.id, holding_currency: currency)
          .where.not(id: balances_held_by_stripe.map(&:id))
          .sum(:holding_amount_cents)
      end
    end
  end
  private_class_method :later_unpaid_holding_cents

  # Refusing a retired destination must not depend on Stripe being available.
  def self.retired_destination_error(merchant_account, balances_held_by_stripe, no_destination_bank: false)
    retired_via = []
    retired_via << "deleted_at #{merchant_account.deleted_at&.to_date}" if merchant_account.deleted?
    retired_via << "charge_processor_deleted_at #{merchant_account.charge_processor_deleted_at&.to_date}" if merchant_account.charge_processor_deleted?
    retired_via << "charge_processor_alive_at nil" if merchant_account.charge_processor_alive_at.nil?
    held = balances_held_by_stripe.select { |balance| balance.merchant_account_id == merchant_account.id }
    held_summary = held.map { |balance| "Balance #{balance.id}: #{balance.holding_amount_cents} #{balance.holding_currency}" }.join(", ")
    # A drain needs an external account to name, and the seller's current bank is on another account.
    # With none on record the refusal is the same one, for a reason support can act on immediately.
    remedy = if no_destination_bank
      "No bank account on that Stripe account is on record, so there is nothing to pay these balances " \
        "out to; add one there or reconcile by hand."
    else
      "Contact Gumroad Support to investigate reconciliation before retrying."
    end

    "Cannot process payout: destination Stripe account #{merchant_account.charge_processor_merchant_id} " \
      "(MerchantAccount #{merchant_account.id}) is retired (#{retired_via.join(", ")}). " \
      "#{held.size} Stripe-held balance#{"s" if held.size != 1} still route to it (#{held_summary}). " \
      "This attempt was blocked before transfer and the balances remain unpaid. #{remedy}"
  end
  private_class_method :retired_destination_error

  # Names the rows a human has to correct; the offending set is usually one row among many healthy ones.
  def self.negative_balance_ids(balances)
    negative = balances.select { |balance| balance.holding_amount_cents.negative? }
    return ["no single balance is negative; the set nets negative"] if negative.empty?

    negative.map { |balance| "Balance #{balance.id}: #{balance.holding_amount_cents}" }
  end
  private_class_method :negative_balance_ids

  # Every drift-guard case investigated so far had the same root cause: the seller changed
  # country (or otherwise got a new Stripe account), and a returned payout or leftover funds
  # stayed on the retired account. Finding that used to take a manual Stripe trace per case,
  # so when the guard trips, look up the seller's retired Gumroad-managed accounts and name
  # any that still hold money — the diagnosis then ships inside the error message itself.
  def self.retired_account_balances_hint(merchant_account)
    retired_accounts = merchant_account.user.merchant_accounts.stripe.deleted
      .where.not(id: merchant_account.id)
      .select(&:is_a_gumroad_managed_stripe_account?)

    balances_found = retired_accounts.filter_map do |retired_account|
      stripe_balance = Stripe::Balance.retrieve({}, { stripe_account: retired_account.charge_processor_merchant_id })
      residual_cents = (stripe_balance.available + stripe_balance.pending).sum { |b| [b.amount, 0].max }
      next if residual_cents <= 0

      amounts = (stripe_balance.available + stripe_balance.pending)
        .filter_map { |b| "#{b.amount} #{b.currency} cents" if b.amount > 0 }
        .join(" + ")
      "#{retired_account.charge_processor_merchant_id} holds #{amounts}"
    rescue Stripe::StripeError
      # The retired account may be gone at Stripe entirely; the hint is best-effort and the
      # drift error itself must still get through, so skip accounts we can't read.
      nil
    end
    return "" if balances_found.empty?

    " Possible cause: the seller has retired Stripe account(s) still holding funds — " \
      "#{balances_found.join("; ")}. A returned payout may have re-credited a retired account " \
      "after a country change; move those funds to the active account."
  end
  private_class_method :retired_account_balances_hint

  def self.enqueue_payments(user_ids, date_string, payout_type: Payouts::PAYOUT_TYPE_STANDARD, retrying: false)
    user_ids.each do |user_id|
      args = [date_string, PayoutProcessorType::STRIPE, user_id, payout_type]
      args << true if retrying
      PayoutUsersWorker.perform_async(*args)
    end
  end

  def self.process_payments(payments)
    first_error = nil
    payments.each do |payment|
      perform_payment(payment)
    rescue => error
      ErrorNotifier.notify(error, payment_id: payment.id)
      first_error ||= error
    end
    raise first_error if first_error
  end

  # Public: A payout to a Gumroad-managed Stripe account in a country that only supports cross-border
  # payouts. For these, funds transferred into the connected account settle ~24h later, so the bank
  # payout must be deferred (see CROSS_BORDER_PAYOUT_DELAY) rather than run in the same job as the
  # transfer. Used to route both automated payouts and admin-scheduled payouts the same way.
  def self.cross_border_payout?(payment)
    return false unless payment.processor == PayoutProcessorType::STRIPE

    merchant_account = payment.user.merchant_accounts.find_by(charge_processor_merchant_id: payment.stripe_connect_account_id)
    return false if merchant_account&.is_a_stripe_connect_account?

    compliance_info = payment.user.alive_user_compliance_info
    return false if compliance_info.blank?

    Country.new(compliance_info.legal_entity_country_code).supports_stripe_cross_border_payouts?
  end

  # Refuses a payout on a rail a takeover retired, so money prepared against it before the takeover
  # is not sent, and reverses any internal transfer into it.
  def self.fail_payout_on_adoption_retired_rail!(payment, merchant_account)
    transfer_id = payment.stripe_internal_transfer_id || payment.stripe_debt_transfer_id
    moved = transfer_id.present? ? "Internal transfer #{transfer_id} is being reversed" : "No money was moved"
    message = "Cannot process payout: destination Stripe account #{merchant_account.charge_processor_merchant_id} " \
      "(MerchantAccount #{merchant_account.id}) is retired because a Google or Apple sign-in took over the account. " \
      "#{moved}, and the balances remain unpaid. Contact Gumroad Support to reconcile them; this rail cannot be drained or restored."
    payment.stripe_connect_account_id = merchant_account.charge_processor_merchant_id
    payment.error_message = message.truncate(1000)
    payment.mark_failed!(Payment::FailureReason::DESTINATION_ACCOUNT_RETIRED)
    payment.errors.add(:base, message)
    reverse_internal_transfer_or_hold_payouts!(payment, Payment::FailureReason::DESTINATION_ACCOUNT_RETIRED)
    [message]
  end
  private_class_method :fail_payout_on_adoption_retired_rail!

  # Public: Actually sends the money.
  # Returns an array of errors.
  def self.perform_payment(payment)
    failed = false
    failure_reason = nil
    payout_requested = false
    # A split payout is never sent again: any of its parts may already be at Stripe.
    return [] if payment.was_created_in_split_mode?

    merchant_account = payment.user.merchant_accounts.find_by(charge_processor_merchant_id: payment.stripe_connect_account_id)
    # A relinked Stripe Connect account shares its id with the row a takeover retired; the live row wins.
    if merchant_account.retired_by_adoption?
      merchant_account = payment.user.merchant_accounts.alive.find_by(charge_processor_merchant_id: payment.stripe_connect_account_id) || merchant_account
    end
    # Also covers payouts prepared before the flag existed, and accounts retired between prepare and perform.
    payment.retired_account_drain = true if drainable_retired_account?(merchant_account)
    # A payout prepared before a takeover still names the rail that takeover retired.
    return fail_payout_on_adoption_retired_rail!(payment, merchant_account) if merchant_account.retired_by_adoption?
    # We have transferred the balance held by gumroad to the connected Stripe standard account.
    # No payout needs to be issued in this case.
    if merchant_account.is_a_stripe_connect_account?
      stripe_transfer = Stripe::Transfer.retrieve(payment.stripe_internal_transfer_id)
      payment.stripe_transfer_id = stripe_transfer.destination_payment
      payment.mark_completed!
      return
    end

    amount_cents = if payment.currency == Currency::KRW
      # Our currencies.yml assumes KRW to have 100 subunits, and that's how we store them in the database.
      # However, Stripe treats KRW as a single-unit currency. So we convert the value here.
      payment.amount_cents / 100
    else
      payment.amount_cents
    end

    # Transfer the payout amount from the creators Stripe account to their bank account.
    # ACH records can report USD even for non-USD accounts; compare the merchant currency.
    foreign_currency = payment.currency.to_s != merchant_account.currency.to_s
    payment.bank_account = nil if foreign_currency
    # A foreign payout names no destination, so a bank replaced since preparation would still be
    # paid. Ask again; this narrows that window but cannot close it. A drain keeps its own rule.
    # The cached probe predates that replacement and would miss a new bank, so probe afresh.
    recheck_currency = foreign_currency && merchant_account.active?
    pay_out_currencies_cache.delete(merchant_account.charge_processor_merchant_id) if recheck_currency
    if recheck_currency && !pay_out_currency?(merchant_account, payment.currency)
      failed = true
      # A failed probe proves nothing about the bank, and nothing was sent, so it stays requeueable.
      failure_reason, message = if pay_out_currencies_unknown?(merchant_account)
        [Payment::FailureReason::PROCESSOR_UNAVAILABLE,
         "Cannot process payout: could not confirm #{payment.currency} is payable on #{merchant_account.charge_processor_merchant_id}."]
      else
        [Payment::FailureReason::DESTINATION_CURRENCY_MISMATCH,
         "Cannot process payout: the seller's active bank account on #{merchant_account.charge_processor_merchant_id} does not receive #{payment.currency}."]
      end
      payment.error_message = message
      return [message]
    end
    bank_account = payment.bank_account
    params = {
      amount: amount_cents,
      currency: payment.currency,
      statement_descriptor: "Gumroad",
      description: payment.external_id,
      metadata: {
        payment: payment.external_id,
        bank_account: bank_account&.external_id
      }.compact.merge(StripeMetadata.build_metadata_large_list(payment.balances.map(&:external_id),
                                                               key: :balances,
                                                               separator: ",",
                                                               # Reserve keys for payment and the optional bank account.
                                                               max_key_length: StripeMetadata::STRIPE_METADATA_MAX_KEYS_LENGTH - 2))
    }
    if bank_account.present?
      params[:destination] = bank_account.stripe_external_account_id
    else
      # Ask for the destination object only when the payout names no bank account: that response is
      # the only record of where the money went. A named destination is already on the payment.
      params[:expand] = ["destination"]
    end
    if payment.payout_type.present?
      # Stripe only knows "standard" and "instant". An early payout is a standard one to them.
      params[:method] = payment.payout_type == Payouts::PAYOUT_TYPE_EARLY ? Payouts::PAYOUT_TYPE_STANDARD : payment.payout_type
    end
    # A queued payout may predate a hold on a different payment.
    return stop_for_unresolved_debt(payment) if payment.user.payments.stripe_debt_unresolved.exists?

    # Past this point a bank payout may exist at Stripe even if we never see the response, so a
    # connection loss here is NOT the same as one raised while building the request above.
    payout_requested = true
    begin
      stripe_payout = Stripe::Payout.create(params, { stripe_account: payment.stripe_connect_account_id })
    rescue Stripe::InvalidRequestError => e
      part_amounts = StripeSplitPayout.part_amounts(payment, amount_cents, e)
      raise if part_amounts.nil?

      return StripeSplitPayout.send_parts(payment, params, part_amounts)
    end
    record_bank_payout(payment, stripe_payout)
    payment.save!
    []
  rescue Stripe::InvalidRequestError => e
    failed = true
    failure_reason = stripe_invalid_request_error_failure_reason(e, payout_requested:)
    ErrorNotifier.notify(e) if failure_reason.nil?
    payment.error_message = e.message.to_s.truncate(1000)
    Rails.logger.info("Payouts: Payout errors for user with id: #{payment.user_id} #{e.message}")
    [e.message]
  rescue Stripe::AuthenticationError, Stripe::APIConnectionError => e
    failed = true
    # A dropped connection around `Stripe::Payout.create` does not tell us whether Stripe accepted
    # the bank payout. The Stripe gem generates a fresh idempotency key per call, so requeueing such
    # a payment could pay the seller twice — record an unknown outcome instead, which sits outside
    # REQUEUEABLE_REASONS and needs a human to reconcile against Stripe. A 429 is safe by contrast:
    # Stripe rejected the request outright, so nothing was accepted.
    failure_reason = if payout_requested
      Payment::FailureReason::PAYOUT_OUTCOME_UNKNOWN
    else
      Payment::FailureReason::PROCESSOR_UNAVAILABLE
    end
    payment.error_message = "#{e.class.name}: #{e.message}".truncate(1000)
    raise
  rescue Stripe::RateLimitError => e
    failed = true
    failure_reason = Payment::FailureReason::PROCESSOR_RATE_LIMITED
    payment.error_message = e.message.to_s.truncate(1000)
    ErrorNotifier.notify(e)
    Rails.logger.info("Payouts: Payout errors for user with id: #{payment.user_id} #{e.message}")
    [e.message]
  rescue Stripe::StripeError => e
    failed = true
    payment.error_message = e.message.to_s.truncate(1000)
    ErrorNotifier.notify(e)
    Rails.logger.info("Payouts: Payout errors for user with id: #{payment.user_id} #{e.message}")
    [e.message]
  ensure
    Rails.logger.info("Payouts: Payout of #{payment.amount_cents} attempted for user with id: #{payment.user_id}")
    if failed
      payment.mark_failed!(failure_reason)
      # Mark the bank account deleted before the reversal so a transient Stripe error
      # in `reverse_internal_transfer!` cannot leave a dead bank reference alive for the next nightly run.
      payment.bank_account&.mark_deleted! if failure_reason == Payment::FailureReason::BANK_ACCOUNT_NOT_FOUND_AT_STRIPE
      # Unlike the call in `prepare_payment_and_set_amount`, a reversal failure here re-raises:
      # that is what `main` did, and no caller distinguishes the exception class.
      reverse_internal_transfer_or_hold_payouts!(payment, failure_reason, reraise: true)
    end
  end

  # Public: Writes what Stripe answered for a created bank payout onto the payment. Does not save.
  def self.record_bank_payout(payment, stripe_payout)
    # No bank named in the request (retired-account drain, foreign currency): record Stripe's answer,
    # never the seller's active bank, which is on another account.
    if payment.bank_account.nil?
      destination = stripe_payout[:destination]
      payment.stripe_payout_destination_id = destination.is_a?(String) ? destination : destination&.id
      # Card destinations carry last4/fingerprint too, so this is not bank-account-only.
      if destination.respond_to?(:last4)
        payment.stripe_payout_destination_last4 = destination[:last4]
        payment.stripe_payout_destination_fingerprint = destination[:fingerprint]
        payment.stripe_payout_destination_bank_name = destination[:bank_name]
      end
      payment.bank_account = if payment.stripe_payout_destination_id.present?
        payment.user.bank_accounts.find_by(stripe_connect_account_id: payment.stripe_connect_account_id,
                                           stripe_bank_account_id: payment.stripe_payout_destination_id)
      end
    end
    payment.stripe_transfer_id = stripe_payout.id
    payment.arrival_date = stripe_payout.arrival_date
    payment.gumroad_fee_cents = stripe_payout.application_fee_amount if payment.payout_type == Payouts::PAYOUT_TYPE_INSTANT
  end

  # Sends a failed payout's internal transfer back, and — when the money's whereabouts cannot be
  # established from our own records — holds the seller's payouts so nothing re-pays the same
  # balances before a human reconciles against Stripe.
  #
  # The hold is the load-bearing part. `mark_failed!` returns the balances to `unpaid`, and neither
  # the daily requeue nor the weekly batch reads `failure_reason`, so a failure reason alone only
  # stops the requeue — the seller's next scheduled batch, days later, would move the money again.
  def self.reverse_internal_transfer_or_hold_payouts!(payment, failure_reason, reraise: false)
    return if payment.stripe_debt_unresolved? && payment.stripe_debt_transfer_id.blank?

    reverse_internal_transfer_or_defer!(payment)
    # An unknown payout outcome means Stripe may have accepted the bank payout even though the
    # reversal of the (separate) internal transfer succeeded, so the hold is still owed.
    hold_payouts_for_unaccounted_money!(payment, failure_reason) if failure_reason == Payment::FailureReason::PAYOUT_OUTCOME_UNKNOWN
  rescue => e
    # A failed reversal leaves Gumroad's funds on the seller's connected account. Re-stamp only a
    # still-requeueable reason: PAYOUT_OUTCOME_UNKNOWN already blocks the requeue and carries the
    # stronger warning that a bank payout may also exist, which is what a human needs to see first.
    if failure_reason.in?(Payment::FailureReason::REQUEUEABLE_REASONS)
      payment.update!(failure_reason: Payment::FailureReason::UNREVERSED_INTERNAL_TRANSFER)
    end
    hold_error = nil
    begin
      hold_payouts_for_unaccounted_money!(payment, failure_reason)
    rescue => he
      hold_error = he
    end
    # One Sentry event for this incident. Prefer the hold-setup failure when present — that is the
    # part ops still needs to finish by hand. SyncStuckPayoutsJob skips a second "rejected sync"
    # alert once @payout_reversal_failure_notified is set.
    action_required = if hold_error
      "Payout reversal failed and the automatic payout hold could not be set. Pause this seller and reconcile at Stripe by hand."
    else
      "Payouts are paused for this seller. Reverse or reconcile this transfer at Stripe by hand, then resume payouts."
    end
    ErrorNotifier.notify(
      hold_error || e,
      payment_id: payment.id,
      user_id: payment.user_id,
      stripe_internal_transfer_id: payment.stripe_internal_transfer_id,
      stripe_debt_transfer_id: payment.stripe_debt_transfer_id,
      original_failure_reason: failure_reason,
      reverse_error: e.message,
      hold_setup_failed: !hold_error.nil?,
      action_required:
    )
    payment.instance_variable_set(:@payout_reversal_failure_notified, true)
    # reraise: false only swallows the reversal, and only because the hold already paused the
    # seller. A failed hold must still raise: mark_failed! returned the balances to unpaid, and
    # the next scheduled batch does not read failure_reason.
    raise hold_error if hold_error
    raise if reraise
  end

  # The comment is written even when the account is already paused, and that is the point.
  # `User#payouts_paused_for_chargeback_rate?` identifies the live hold by the most recent pausing
  # comment, so returning early on an already-paused seller left an older chargeback comment
  # looking like the current reason — and ReleaseChargebackRatePayoutPauseForSellerJob would lift
  # the hold once the chargeback rate recovered, with this money still unaccounted for. The pause
  # SOURCE is left alone: an admin or Stripe hold outranks ours and is cleared by its own path.
  def self.hold_payouts_for_unaccounted_money!(payment, failure_reason)
    user = payment.user
    author_name = User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:repeated_failed_payouts]
    marker = "payout #{payment.external_id} #{UNACCOUNTED_MONEY_HOLD_MARKER}"

    # This is the last line of defence for money already returned to `unpaid`, and it is reached from
    # three call sites, so it must not depend on each of them handing over a clean record: `lock!`
    # raises outright on unpersisted changes. Discarding them is right here — the hold needs the row
    # as the database has it.
    user.reload if user.has_changes_to_save?

    # Flag and comment land together, as they do in Payment#pause_payouts_after_repeated_failures:
    # a window where the flag is set but the comment is not is exactly what misattributes the hold.
    user.with_lock do
      unless user.payouts_paused_internally?
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      end
      # Deduplicated per payout, so a webhook redelivery cannot bury the account in identical
      # comments — and cannot flip an intervening chargeback comment back to being the newest.
      next if user.comments.with_type_on_probation.where(author_name:).where("content LIKE ?", "%#{marker}%").exists?

      details = if payment.stripe_debt_unresolved? && payment.stripe_debt_transfer_id.blank?
        "Check the debt transfer for this payment on Stripe account #{payment.stripe_connect_account_id} before releasing balances or resuming payouts."
      else
        "it failed as #{payment.reload.failure_reason} (original reason #{failure_reason.inspect}), so Gumroad cannot tell from its own records whether " \
          "the money reached the seller. Reconcile transfer #{(payment.stripe_internal_transfer_id || payment.stripe_debt_transfer_id).inspect} " \
          "and any bank payout at Stripe before resuming."
      end
      user.comments.create!(
        content: "Payouts paused automatically: #{marker} — #{details}",
        comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
        author_name:
      )
    end
  end

  def self.stripe_invalid_request_error_failure_reason(error, payout_requested: false)
    return Payment::FailureReason::INSUFFICIENT_FUNDS if error.code.to_s == "balance_insufficient"

    case error.message.to_s
    when /Cannot create live transfers/, /Cannot create payouts/
      Payment::FailureReason::CANNOT_PAY
    when MISSING_CAPABILITY_MESSAGE
      # The connected account has outstanding verification/compliance requirements, so Stripe has
      # disabled its `transfers` capability. Funds cannot be sent until the creator resolves the
      # requirements in their account settings — same creator action as "Cannot create payouts".
      Payment::FailureReason::CANNOT_PAY
    when /Debit card transfers are only supported for amounts less/
      Payment::FailureReason::DEBIT_CARD_LIMIT
    when /insufficient funds in (your )?Stripe account/i
      Payment::FailureReason::INSUFFICIENT_FUNDS
    when *BankAccount::STALE_EXTERNAL_ACCOUNT_MESSAGES
      Payment::FailureReason::BANK_ACCOUNT_NOT_FOUND_AT_STRIPE
    when /\AAttempting to create a transfer of [a-z]{3} to a destination that supports [a-z]{3}/
      # Stripe appends an alternative-account suggestion when the connected account already holds an
      # external account in the payout currency, so the sentence must not be matched to its end.
      Payment::FailureReason::DESTINATION_CURRENCY_MISMATCH
    when /\AAmount must be no less than/
      # The released balance (for example the $1 floor applied to terminally
      # rejected accounts) converts to less than Stripe's per-currency payout
      # minimum. Nothing is wrong: the funds stay on the connected account and
      # roll into the next payout once the balance grows past the minimum.
      Payment::FailureReason::BELOW_STRIPE_PAYOUT_MINIMUM
    when /\AAmount must be no more than/
      # An internal transfer can hit its own amount limit before a bank payout is requested.
      Payment::FailureReason::ABOVE_STRIPE_PAYOUT_MAXIMUM if payout_requested
    when /requires further intervention/
      # Stripe has frozen actions on the connected account until the seller
      # resolves outstanding requirements directly with Stripe. Only the
      # seller can clear this; the payout will succeed once they do.
      Payment::FailureReason::STRIPE_INTERVENTION_REQUIRED
    end
  end
  private_class_method :stripe_invalid_request_error_failure_reason

  def self.handle_stripe_event(stripe_event, stripe_connect_account_id:)
    stripe_event_id = stripe_event["id"]
    stripe_event_type = stripe_event["type"]

    return unless stripe_event_type.in?(%w[
                                          payout.paid
                                          payout.canceled
                                          payout.failed
                                        ])

    # Get the Stripe Payout object
    event_object = stripe_event["data"]["object"]
    raise "Stripe Event #{stripe_event_id}: does not contain a payout object." if event_object["object"] != "payout"

    is_payout_reversal = event_object["original_payout"].present?

    stripe_payout_id = is_payout_reversal ? event_object["original_payout"] : event_object["id"]
    raise "Stripe Event #{stripe_event_id}: payout has no payout id." if stripe_payout_id.blank?

    stripe_payout = Stripe::Payout.retrieve(stripe_payout_id, { stripe_account: stripe_connect_account_id })

    merchant_account = MerchantAccount.find_by(charge_processor_merchant_id: stripe_connect_account_id)
    return if merchant_account.blank? || merchant_account.is_a_stripe_connect_account?

    if stripe_payout["automatic"]
      # Automatic payouts are Stripe's own on-schedule transfers, which we only reconcile when they
      # move the account's own currency (Gumroad-created payouts always carry a Payment below).
      return if merchant_account.currency != stripe_payout["currency"]

      if stripe_payout["amount"] >= 0
        # Ignore events about automatic on-schedule payouts (not triggered by Gumroad). Ref: https://github.com/gumroad/web/issues/16938
        Rails.logger.info("Ignoring automatic payout event #{stripe_event_id} for stripe account #{stripe_connect_account_id}")
      else
        case stripe_event_type
        when "payout.paid"
          # Wait 7 calendar days before checking the payout's status because state changes within next 5 business
          # days aren't final: https://stripe.com/docs/api/payouts/object#payout_object-status
          HandleStripeAutodebitForNegativeBalance.perform_in(7.days, stripe_event_id, stripe_connect_account_id, stripe_payout_id)
        end
        # We don't need to handle payout.canceled or payout.failed because we don't need to credit to gumroad account when stripe balance didnt change.
      end
      return
    end

    # We lookup the payment on master to ensure we're looking at the latest version and have the latest state.
    ApplicationRecord.connected_to(role: :writing) do
      # Find the matching Payment
      payment = Payment
                .processed_by(PayoutProcessorType::STRIPE)
                .find_by(stripe_connect_account_id:, stripe_transfer_id: stripe_payout_id)
      payment ||= StripeSplitPayout.find_payment(stripe_payout, stripe_connect_account_id)
      raise "Stripe Event #{stripe_event_id}: payout does not match any payment." if payment.nil?
      # A Gumroad-created payout is debited in the currency of the Payment it was created for, which is not
      # necessarily the connected account's own currency (see gumroad-private#2693). The payout itself is in
      # the bank's currency when Stripe converts it.
      if StripeConvertedPayout.converted?(payment, stripe_payout) && !StripeConvertedPayout.debited_in_payment_currency?(payment, stripe_payout)
        raise "Stripe Event #{stripe_event_id}: payout currency does not match payment #{payment.id}."
      end
      payment_metadata_id = stripe_payout["metadata"]["payment"]
      raise "Stripe Event #{stripe_event_id}: payout mismatches on payment ID." if payment_metadata_id.present? && payment.external_id != payment_metadata_id

      if payment.was_created_in_split_mode?
        # One part's event says nothing about the others, so the whole set is read from Stripe.
        StripeSplitPayout.handle_stripe_event(payment, stripe_event_type, reversal: (event_object if is_payout_reversal))
      elsif is_payout_reversal
        reversing_payout_id = event_object["id"]

        case stripe_event_type
        when "payout.paid"
          # Wait 7 calendar days before checking the reversing payout's status because state changes within next 5 business
          # days aren't final: https://stripe.com/docs/api/payouts/object#payout_object-status
          # https://github.com/gumroad/web/pull/23719
          HandlePayoutReversedWorker.perform_in(7.days, payment.id, reversing_payout_id, stripe_connect_account_id)
        when "payout.failed"
          handle_stripe_event_payout_reversal_failed(payment, reversing_payout_id)
        end
      else
        case stripe_event_type
        when "payout.paid"
          handle_stripe_event_payout_paid(payment, stripe_payout)
        when "payout.canceled"
          handle_stripe_event_payout_cancelled(payment, stripe_payouts: [stripe_payout])
        when "payout.failed"
          handle_stripe_event_payout_failed(payment, stripe_payouts: [stripe_payout], failure_reason: stripe_payout["failure_code"].presence)
        end
      end
    end
  end

  def self.handle_stripe_negative_balance_debit_event(stripe_connect_account_id, stripe_payout_id)
    # This is a stripe automatic debit made by stripe due to negative balance in user stripe account
    stripe_payout = Stripe::Payout.retrieve(stripe_payout_id, { stripe_account: stripe_connect_account_id })
    amount_cents = stripe_payout["amount"]
    merchant_account = MerchantAccount.find_by(charge_processor_merchant_id: stripe_connect_account_id)
    return unless amount_cents < 0

    Credit.create_for_bank_debit_on_stripe_account!(amount_cents: amount_cents.abs, merchant_account:)
  end

  # `reversing_payout` needs its `balance_transaction` expanded.
  def self.handle_stripe_event_payout_reversed(payment, reversing_payout)
    return reverse_debt_transfer!(payment, check_only: true) if payment.stripe_debt_transfer_id.present? && payment.reversed_by?(reversing_payout["id"])

    # A reversal is in the currency of the payout it reverses.
    original_payout = { "id" => payment.stripe_transfer_id, "currency" => reversing_payout["currency"] }
    returns = StripeConvertedPayout.returns(payment, [original_payout], reversing_payout:)
    payment.with_lock do
      case payment.state
      when "processing"
        payment.mark_failed!
      when "completed"
        payment.mark_returned!
      else
        return
      end

      StripeConvertedPayout.book_returns!(payment, returns)
      reverse_internal_transfer_or_defer!(payment) if payment.stripe_debt_transfer_id.blank?

      payment.processor_reversing_payout_id = reversing_payout["id"]
      payment.save!
    end

    # Commit the return before asking Stripe. A lost reply must not roll back the hold.
    reverse_internal_transfer_or_hold_payouts!(payment, payment.failure_reason, reraise: true) if payment.stripe_debt_transfer_id.present?
    alert_if_payout_credited_retired_account(payment)
  end

  def self.handle_stripe_event_payout_reversal_failed(payment, reversing_payout_id)
    # Normally, when someone initiates a reversal of the payout from Stripe dashboard and it fails -
    # there's nothing for us to do.
    #
    # However, as per Stripe docs: "Some failed payouts may initially show as paid but then change to failed"
    # (https://stripe.com/docs/api/payouts/object#payout_object-status). So if this reversal was initially reported
    # as `paid` (and we marked linked balances as `unpaid`), but has now changed to `failed`, we might have
    # attempted to re-pay those balances in the meanwhile. We may also have to re-do the previously reversed internal
    # transfer.
    #
    # We wait for the reversal transfer to be finalized before marking linked balances as `unpaid`,
    # so we should never have to raise here. If we did - there's a bug in the code.
    if payment.reversed_by?(reversing_payout_id)
      raise "Payout #{payment.id} was reversed in Stripe console, the reversal was reported as paid, "\
                            "we marked the payout as returned and may have since re-paid linked balances to the creator. "\
                            "Stripe has now notified us that the original reversal has failed. The case needs manual review."
    end
  end

  def self.handle_stripe_event_payout_paid(payment, stripe_payout)
    payment.with_lock do
      return unless payment.state == "processing"

      payment.arrival_date = stripe_payout["arrival_date"]
      payment.mark_completed!
    end
  end

  def self.handle_stripe_event_payout_cancelled(payment, stripe_payouts:)
    return reverse_debt_transfer!(payment, check_only: true) if payment.stripe_debt_transfer_id.present? && payment.cancelled?

    returns = StripeConvertedPayout.returns(payment, stripe_payouts)
    payment.with_lock do
      raise "Expected payment #{payment.id} to be in processing state, got: #{payment.state}" unless payment.state == "processing"

      payment.mark_cancelled!
      StripeConvertedPayout.book_returns!(payment, returns)
      reverse_internal_transfer_or_defer!(payment) if payment.stripe_debt_transfer_id.blank?
    end
    reverse_internal_transfer_or_hold_payouts!(payment, payment.failure_reason, reraise: true) if payment.stripe_debt_transfer_id.present?
  end

  def self.handle_stripe_event_payout_failed(payment, stripe_payouts:, failure_reason: nil)
    return reverse_debt_transfer!(payment, check_only: true) if payment.stripe_debt_transfer_id.present? && (payment.failed? || payment.returned?)

    returns = StripeConvertedPayout.returns(payment, stripe_payouts)
    payment.with_lock do
      case payment.state
      when "processing"
        payment.mark_failed!(failure_reason)
      when "completed"
        # `mark_returned!` takes no transition args, so the reason is assigned first and the
        # transition's own write persists it.
        payment.failure_reason = failure_reason
        payment.mark_returned!
      else
        return
      end
      StripeConvertedPayout.book_returns!(payment, returns)
    end

    # The reason rides along with the state transition rather than a separate write afterwards.
    # `mark_failed!` has already returned the balances to `unpaid`, so a second write that raises
    # left the seller terminal with no reason and Gumroad's funds still on their connected account —
    # and a webhook redelivery then hit the `else return` above, so nothing retried the reversal.
    payment.send_payout_failure_email_best_effort if failure_reason

    reverse_internal_transfer_or_hold_payouts!(payment, failure_reason, reraise: true)

    alert_if_payout_credited_retired_account(payment)
  end

  # When a bank payout fails or is returned, Stripe re-credits the money to the Connect account
  # the payout was made from. If the seller has since changed country (which deletes that account
  # and creates a fresh one), the re-credited funds sit on the retired account where nothing looks
  # at them: the seller's ledger balance says they are owed money, but future payouts draw from
  # the NEW account, whose Stripe balance is short by exactly the returned amount — so the payout
  # drift guard refuses every payout from then on. Raise the alarm the day it happens instead of
  # letting the seller discover it weeks later through blocked payouts.
  def self.alert_if_payout_credited_retired_account(payment)
    merchant_account = MerchantAccount.find_by(charge_processor_merchant_id: payment.stripe_connect_account_id)
    return if merchant_account.nil?
    return unless merchant_account.is_a_gumroad_managed_stripe_account?

    active_account = payment.user.stripe_account
    return if active_account.present? && active_account.id == merchant_account.id

    message = "Returned/failed payout #{payment.id} (#{payment.stripe_transfer_id}) re-credited " \
      "retired Stripe account #{payment.stripe_connect_account_id}, which is no longer the user's " \
      "active merchant account#{active_account ? " (now #{active_account.charge_processor_merchant_id})" : ""}. " \
      "The funds are stranded there and future payouts will fail the destination balance check " \
      "until they are moved to the active account."
    payment.user.add_payout_note(content: "[PAYOUT][DRIFT] #{message}", seller_visible: false)
    ErrorNotifier.notify(message, payment_id: payment.id, user_id: payment.user_id)
  end

  # Public: Another payout to the same Gumroad-managed cross-border account that is already funded
  # but whose deferred bank payout (see CROSS_BORDER_PAYOUT_DELAY) has not been created yet.
  def self.deferred_payout_awaiting_funds(payment)
    return nil if payment.stripe_internal_transfer_id.nil? || payment.stripe_connect_account_id.blank?

    sibling = Payment.where(user_id: payment.user_id,
                            processor: PayoutProcessorType::STRIPE,
                            state: Payment::PROCESSING,
                            stripe_connect_account_id: payment.stripe_connect_account_id,
                            stripe_transfer_id: nil)
                     .where.not(id: payment.id)
                     .where.not(stripe_internal_transfer_id: nil)
                     .where("created_at > ?", (CROSS_BORDER_PAYOUT_DELAY + DEFERRED_REVERSAL_GRACE).ago)
                     .order(:id)
                     .first
    return nil if sibling.nil?

    cross_border_payout?(sibling) ? sibling : nil
  end

  # Reverses now, or defers the reversal while a funded cross-border sibling awaits its bank payout.
  # A reversal debits the shared Connect balance at today's FX rate, which can exceed what this
  # payout's return credited and leave the sibling's deferred bank payout short of funds.
  def self.reverse_internal_transfer_or_defer!(payment)
    sibling = deferred_payout_awaiting_funds(payment)
    if sibling
      ReverseDeferredInternalTransferJob.perform_in(deferred_reversal_delay(sibling), payment.id)
    else
      reverse_internal_transfer!(payment)
    end
  end

  def self.deferred_reversal_delay(sibling)
    [sibling.created_at + CROSS_BORDER_PAYOUT_DELAY + DEFERRED_REVERSAL_GRACE - Time.current, 1.hour].max
  end
  private_class_method :deferred_reversal_delay

  def self.reverse_internal_transfer!(payment)
    reverse_debt_transfer!(payment)
    return if payment.stripe_internal_transfer_id.nil?

    internal_transfer = Stripe::Transfer.retrieve(payment.stripe_internal_transfer_id)
    # The transfer may already be reversed (a deferred reversal of the same payout, or an earlier
    # attempt whose credit write rolled back). Stripe rejects a second reversal; the difference
    # credit is not part of the reversal, so it is still owed.
    internal_transfer.reversals.create if internal_transfer.amount_reversed.to_i < internal_transfer.amount.to_i

    create_credit_for_difference_from_reversed_internal_transfer(payment, internal_transfer)
  end

  # A payout that did not reach the seller puts the debt back to unpaid, so the money that paid the debt
  # goes back to the seller's Stripe account too.
  def self.reverse_debt_transfer!(payment, check_only: false)
    return unless payment.stripe_debt_unresolved? && payment.stripe_debt_transfer_id.present?

    stripe_account = { stripe_account: payment.stripe_connect_account_id }
    debt_transfer = Stripe::Transfer.retrieve(payment.stripe_debt_transfer_id, stripe_account)
    if debt_transfer.amount_reversed.to_i < debt_transfer.amount
      # Redelivery can confirm a lost reply. It must never issue another reversal.
      return if check_only

      Stripe::Transfer.create_reversal(debt_transfer.id, {}, stripe_account)
    end
    payment.release_reversed_debt!
  end
  private_class_method :reverse_debt_transfer!

  def self.create_credit_for_difference_from_reversed_internal_transfer(payment, internal_transfer)
    # One difference credit per returned payout (`Payment#credit`), so a retry records it once.
    return if payment.credit.present?

    destination_payment = Stripe::Charge.retrieve(
      {
        id: internal_transfer.destination_payment,
        expand: %w[balance_transaction refunds]
      },
      { stripe_account: internal_transfer.destination }
    )
    refund_balance_transaction = Stripe::BalanceTransaction.retrieve(
      { id: destination_payment.refunds.first.balance_transaction }, { stripe_account: internal_transfer.destination }
    )

    difference_amount_cents = destination_payment.balance_transaction.net + refund_balance_transaction.net
    return if difference_amount_cents == 0

    merchant_account = MerchantAccount.where(
      user: payment.user,
      charge_processor_id: StripeChargeProcessor.charge_processor_id,
      charge_processor_merchant_id: internal_transfer.destination
    ).first
    # `credits.returned_payment_id` is not unique, so concurrent reversals serialize on the Payment row
    # and re-check inside the lock. The credit and its balance transaction commit or roll back together.
    Payment.transaction do
      Payment.where(id: payment.id).lock.pick(:id)
      next if Credit.returned_payment_differences.exists?(returned_payment_id: payment.id)

      Credit.create_for_returned_payment_difference!(
        user: payment.user,
        merchant_account:,
        returned_payment: payment,
        difference_amount_cents:
      )
    end
  end
end
