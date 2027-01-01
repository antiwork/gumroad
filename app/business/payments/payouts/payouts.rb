# frozen_string_literal: true

require "digest"

class Payouts
  extend ActionView::Helpers::NumberHelper

  # The standard minimum. With :local_payout_minimums on, Country::PayoutMinimum sets lower ones by
  # country; read a seller's own from User#minimum_payout_amount_cents.
  MIN_AMOUNT_CENTS = 100_00
  # When Stripe permanently rejects a connected account, the seller can never
  # earn their way past the normal $100 minimum, so we release whatever balance
  # remains. $1 is the floor because internal transfers below that amount can't
  # be sent and simply roll forward.
  REJECTED_ACCOUNT_MIN_AMOUNT_CENTS = 1_00
  PAYOUT_TYPE_STANDARD = "standard"
  PAYOUT_TYPE_INSTANT = "instant"
  # A seller asked for a balance under their minimum, for a fee. See EarlyPayoutsService.
  PAYOUT_TYPE_EARLY = "early"
  BANK_ACCOUNT_LOOKUP_BATCH_SIZE = 10_000
  HOLDING_BALANCE_ID_BATCH_SIZE = 25_000
  # Max ids per `User.where(id: ...)` lookup, so the IN() list stays on MySQL's PK range plan.
  # Also the number of sellers handed to one PerformPayoutsForUserSliceWorker job.
  USER_LOOKUP_BATCH_SIZE = 1_000
  # Delay added per slice when fanning slices out to their own jobs, so the whole cohort's
  # payout jobs don't hit the payout processors at once. See .enqueue_user_slices.
  SLICE_ENQUEUE_STAGGER = 10.seconds
  # Recognises the weekly "payouts were paused" note this class writes, whatever the payout date or
  # pause source in it. Used to avoid writing another one when the newest note already is one.
  PAUSED_PAYOUT_NOTE_REGEX = /\A(?:Payout on .+ was skipped because payouts on the account were paused by the (?<source>.+)|When we checked on (?<date>.+), Pause payouts was on\..+)\.\z/
  # Same idea for the daily "not eligible for instant payouts" note below: recognise one this class
  # already wrote, whatever payout date it names.
  INSTANT_PAYOUT_INELIGIBLE_NOTE_REGEX = /\APayout on .+ was skipped because the account is not eligible for instant payouts\.\z/
  # Recognise a legal-guardian note this class already wrote, whatever payout date it names. One
  # pattern per wording, not one covering both: a seller moves between them when they correct a
  # birthday or change country, and the new wording says something different about what they can do,
  # so it has to get past the dedupe. A combined pattern would let the stale note suppress it.
  GUARDIAN_REQUIRED_NOTE_REGEX = /\AYour payout on .+ was skipped because sellers under 18 need a legal guardian/
  GUARDIAN_UNSUPPORTED_NOTE_REGEX = /\AYour payout on .+ was skipped because our payment partner cannot verify a seller under 18/
  # SQL LIKE shape of the "below the minimum" note `add_below_minimum_payout_note` writes, so a scan
  # can count a seller's skipped cycles without loading the notes.
  BELOW_MINIMUM_NOTE_LIKE = "Your payout on % was skipped because your balance of % was below the % minimum.%"

  def self.is_user_payable(user, date, processor_type: nil, add_comment: false, from_admin: false, bypass_minimum_payout: false, payout_type: Payouts::PAYOUT_TYPE_STANDARD)
    payout_date = Time.current.to_fs(:formatted_date_full_month)

    return false if user.payments.stripe_debt_unresolved.exists?

    amount_payable = user.unpaid_balance_cents_up_to_date(date)
    account_balance = amount_payable + user.paid_payments_cents_for_date(date)
    minimum_payout_amount_cents = payout_minimum_cents(user, payout_type)
    below_minimum = account_balance < minimum_payout_amount_cents

    unless user.compliant? || from_admin
      if add_comment
        if user.not_reviewed? && below_minimum && account_balance > 0
          # A not-reviewed account isn't under any active review — the actual
          # blocker for the seller is the below-minimum balance, so say that.
          add_below_minimum_payout_note(user, payout_date, account_balance, minimum_payout_amount_cents)
        else
          reason = user.not_reviewed? ? "under review" : "not compliant"
          user.add_payout_note(content: "Payout on #{payout_date} was skipped because the account was #{reason}.")
        end
      end
      return false
    end

    # Minors cannot be verified alone; paying them out would send money our partner will not stand behind.
    # Ahead of the pause check: this is the actionable blocker, and the pause is usually downstream of it.
    unless from_admin || guardian_requirement_met?(user)
      add_guardian_requirement_note(user, payout_date) if add_comment
      return false
    end

    # Instant and early payouts stay fully skipped under the hold. Daily frequency
    # also uses PAYOUT_TYPE_INSTANT here; returning false makes those sellers fall back
    # to their scheduled weekly reserve payout rather than unlocking pull-funds-now.
    if under_chargeback_rate_reserve?(user, payout_type:)
      positive_balance = amount_payable.positive?
      amount_payable = payable_cents_after_chargeback_rate_reserve(
        user, user.unpaid_balances_up_to_date(date), minimum_cents: minimum_payout_amount_cents,
                                                     paid_cents: user.paid_payments_cents_for_date(date)
      )
      account_balance = amount_payable + user.paid_payments_cents_for_date(date)
      below_minimum = account_balance < minimum_payout_amount_cents
      if add_comment && positive_balance && account_balance.zero?
        record_batch_skip(user, date, processor_type, "chargeback reserve left no payable funds before payout method and schedule checks")
      end
    elsif user.payouts_paused?
      if add_comment
        reserve_pause = user.payouts_paused_by_user? && user.chargeback_rate_payout_reserve_available?
        content = if reserve_pause && payout_type == PAYOUT_TYPE_STANDARD
          # This check runs before the cycle and reserve calculations. It cannot tell whether a payout was due.
          "When we checked on #{payout_date}, Pause payouts was on. This setting also stops scheduled payouts under the chargeback reserve."
        else
          payouts_paused_by = user.payouts_paused_by_source == User::PAYOUT_PAUSE_SOURCE_STRIPE ? "payout processor" : user.payouts_paused_by_source
          "Payout on #{payout_date} was skipped because payouts on the account were paused by the #{payouts_paused_by}."
        end

        # Banner shows only the newest seller-visible note. Don't let this weekly pause note bury
        # the one-time terminal-PayPal explanation — the only copy that tells them what to do.
        #
        # Tied to a live internal hold + PayPal block, not leftover wording: a seller who already
        # fixed PayPal still carries that explanation, and keying on the text would hide later
        # pauses that have nothing to do with PayPal. Self-paused sellers are excluded — for them
        # the weekly note naming that switch is the actionable message. A seller with both pauses
        # stays in the hold: the explanation names both, the weekly note would name only the source.
        #
        # Use EXPLAINED_PAYPAL_FAILURE_REASONS (the wider set, not the retry-blocking one): a
        # currency PayPal still lets them add keeps retrying, and those sellers are just as much
        # in the dark as ones we've given up on.
        terminal_paypal_block = user.payouts_paused_internally? &&
                                PaypalPayoutProcessor.terminal_failure_blocking_payouts?(
                                  user, reasons: Payment::FailureReason::EXPLAINED_PAYPAL_FAILURE_REASONS
                                )

        # Restore the explanation of THIS rejection before deciding whether to hide this week's
        # pause note. A seller who switched PayPal addresses can still be showing a note for the
        # abandoned one; a broad "any explanation" check would treat that as current and skip
        # restore. Held sellers never reach the processor's own re-explain (the hold is checked
        # here first), so this is the only chance to correct it.
        explanation_restored = terminal_paypal_block &&
                               PaypalPayoutProcessor.ensure_terminal_failure_explanation_visible(user)

        # Hide this week's note if any terminal-PayPal explanation is already visible (broader than
        # the restore check above — here we only care whether we'd bury something more useful).
        keep_explanation_visible =
          explanation_restored ||
          (terminal_paypal_block &&
            Payment::FailureReason.terminal_paypal_explanation_note?(user.latest_seller_visible_payout_note&.content))

        # The daily instant check must not replace the date of the standard payout check.
        if reserve_pause && payout_type == PAYOUT_TYPE_INSTANT
          pause = PAUSED_PAYOUT_NOTE_REGEX.match(user.latest_seller_visible_payout_note&.content)
          keep_explanation_visible ||= pause.present? && pause[:source].nil?
        end

        # Don't stack hidden repeats: lookups and the banner only scan
        # PayoutNoteVisibility::MAX_NOTES_SCANNED notes, so daily payouts would push the explanation
        # out of that window and the suppression would disarm. Still write on the restore run — that
        # pause note is what leaves the restored explanation as the newest visible one.
        if keep_explanation_visible && !explanation_restored
          return false if newest_note_is_hidden_repeat?(user, PAUSED_PAYOUT_NOTE_REGEX)
        end

        user.add_payout_note(content:, seller_visible: !keep_explanation_visible)
      end
      return false
    end

    if below_minimum
      is_payable_from_admin = from_admin && account_balance > 0 &&
        (bypass_minimum_payout || user.unpaid_balance_cents_up_to_date_held_by_gumroad(date) == account_balance)

      unless is_payable_from_admin
        add_below_minimum_payout_note(user, payout_date, account_balance, minimum_payout_amount_cents) if add_comment && account_balance > 0
        return false
      end
    end

    if payout_type == Payouts::PAYOUT_TYPE_INSTANT
      if !user.instant_payouts_supported?
        # Same burial as the weekly pause note: hide this daily ineligible note while a live
        # terminal-PayPal explanation is showing. Instant payouts are not what stopped their money.
        # Key off the live block, not leftover wording.
        if add_comment
          content = "Payout on #{payout_date} was skipped because the account is not eligible for instant payouts."
          explanation_visible =
            Payment::FailureReason.terminal_paypal_explanation_note?(user.latest_seller_visible_payout_note&.content) &&
            PaypalPayoutProcessor.terminal_failure_blocking_payouts?(user)

          # Same MAX_NOTES_SCANNED trap as the weekly pause note: stacking hidden daily rows would
          # push the explanation out of the scan window and the suppression would disarm.
          if explanation_visible
            return false if newest_note_is_hidden_repeat?(user, INSTANT_PAYOUT_INELIGIBLE_NOTE_REGEX)
          end

          user.add_payout_note(content:, seller_visible: !explanation_visible)
        end
        return false
      end

      amount_payable = user.instantly_payable_unpaid_balance_cents_up_to_date(date)
      # Same $1 Instant floor as the processor — a $60 settled leftover with $100+ still
      # unpaid is payable now, not a settling skip. Weekly/monthly/quarterly keep MIN_AMOUNT_CENTS.
      if amount_payable < minimum_payout_amount_cents && add_comment && user.unpaid_balance_cents_up_to_date(date) >= minimum_payout_amount_cents
        user.add_payout_note(content: "Instant Payout on #{payout_date} was skipped because the unpaid balance is not currently eligible for an instant payout.")
        return false
      end
    end

    processor_types = processor_type ? [processor_type] : ::PayoutProcessorType.all
    processor_types.any? do |payout_processor_type|
      ::PayoutProcessorType.get(payout_processor_type).is_user_payable(user, amount_payable, add_comment:, from_admin:, payout_type:)
    end
  end

  # Newest note is already a hidden repeat of this shape (notes embed a payout date, so never
  # byte-identical). Goes through User#latest_payout_note so it agrees with the visibility lookup.
  def self.newest_note_is_hidden_repeat?(user, note_regex)
    newest_note = user.latest_payout_note
    newest_note.present? &&
      !PayoutNoteVisibility.seller_visible?(newest_note) &&
      newest_note.content.to_s.match?(note_regex)
  end
  private_class_method :newest_note_is_hidden_repeat?

  # True unless this seller is a minor and we still lack the guardian our partner needs to verify them.
  # Nil / incomplete compliance is not a guardian miss — those notes belong to the other gates.
  # Stripe Connect sellers are exempt: there is no Gumroad-managed account for a guardian to go on.
  def self.guardian_requirement_met?(user)
    return true if StripePayoutProcessor.pays_user_via_stripe_connect?(user)

    compliance_info = user.alive_user_compliance_info
    return true if compliance_info.nil?
    return true unless compliance_info.under_legal_guardian_age?

    compliance_info.legal_guardian_requirement_met?
  end
  private_class_method :guardian_requirement_met?

  # Seller-visible: this is the only Payouts-page copy that explains the stop. Unsupported-country
  # wording promises no date — we don't know when the partner will add a guardian path there.
  def self.add_guardian_requirement_note(user, payout_date)
    compliance_info = user.alive_user_compliance_info

    content, note_regex =
      if compliance_info&.legal_guardian_unsupported?
        [
          "Your payout on #{payout_date} was skipped because our payment partner cannot verify a seller under 18 in your country. " \
          "Payouts will start once you turn 18.",
          GUARDIAN_UNSUPPORTED_NOTE_REGEX
        ]
      else
        [
          "Your payout on #{payout_date} was skipped because sellers under 18 need a legal guardian on the account before our payment partner will verify it. " \
          "Add your guardian's details in your payout settings and your payouts will start automatically.",
          GUARDIAN_REQUIRED_NOTE_REGEX
        ]
      end

    # Dedup by shape (notes embed a payout date). Banner only scans
    # PayoutNoteVisibility::MAX_NOTES_SCANNED notes.
    return if newest_note_matches?(user, note_regex)

    user.add_payout_note(content:)
  end
  private_class_method :add_guardian_requirement_note

  # Newest note already matches this shape, visible or not. Unlike newest_note_is_hidden_repeat?,
  # this dedupes a note the seller can see.
  def self.newest_note_matches?(user, note_regex)
    user.latest_payout_note&.content.to_s.match?(note_regex)
  end
  private_class_method :newest_note_matches?

  def self.add_below_minimum_payout_note(user, payout_date, account_balance, minimum_payout_amount_cents = user.minimum_payout_amount_cents)
    current_balance = user.formatted_dollar_amount(account_balance)
    minimum_balance = user.formatted_payout_minimum(minimum_payout_amount_cents)
    next_step = user.local_payout_minimum ? "you reach it" : "your balance reaches #{minimum_balance}"
    user.add_payout_note(content: "Your payout on #{payout_date} was skipped because your balance of #{current_balance} was below the #{minimum_balance} minimum. You'll be paid out automatically once #{next_step}.")
  end
  private_class_method :add_below_minimum_payout_note

  def self.create_payments_for_balances_up_to_date(date, processor_type)
    # Fan seller ids out to PerformPayoutsForUserSliceWorker. Eligibility is several queries per
    # seller; a single walk of the Friday cohort outlives a Sidekiq worker, and orphan recovery
    # restarts from the first seller. Re-running a slice is safe: create_payment no-ops once
    # balances have left `unpaid`.
    self.enqueue_user_slices(date, processor_type, self.holding_balance_user_ids)
  end

  # Stagger slices as a throttle, not rate parity. Unspaced, every Friday slice would hit PayPal
  # at once (PAYOUT_RECIPIENTS_PER_JOB per API call). Slice jobs stay on :default so they cannot
  # crowd out buyer-facing work; PayPal calls are still spaced inside each slice.
  def self.enqueue_user_slices(date, processor_type, user_ids, bank_account_type: nil)
    date_string = date.to_s

    user_ids.each_slice(USER_LOOKUP_BATCH_SIZE).with_index do |user_ids_batch, index|
      PerformPayoutsForUserSliceWorker.perform_in(
        index * SLICE_ENQUEUE_STAGGER,
        processor_type,
        date_string,
        user_ids_batch,
        bank_account_type
      )
    end
  end

  # Evaluate one slice of sellers and enqueue their payouts. Called by
  # PerformPayoutsForUserSliceWorker; kept here so all the payout-eligibility logic
  # (including the Stripe Connect filter) stays in one place.
  def self.create_payments_for_balances_up_to_date_for_user_ids(date, processor_type, user_ids, bank_account_type: nil)
    users = User.where(id: user_ids)

    # The Friday Stripe run pays sellers who connected their own Stripe account, so it is
    # restricted to those. The bank-account-type runs pay Gumroad-managed accounts and must
    # not apply this filter, which is why it is keyed off the absence of a bank account type.
    if processor_type == PayoutProcessorType::STRIPE && bank_account_type.nil?
      users = users.joins(:merchant_accounts)
                   .where("merchant_accounts.deleted_at IS NULL")
                   .where("merchant_accounts.charge_processor_id = ?", StripeChargeProcessor.charge_processor_id)
                   .where("merchant_accounts.json_data->'$.meta.stripe_connect' = 'true'")
    end

    self.create_payments_for_balances_up_to_date_for_users(date, processor_type, users, perform_async: true, bank_account_type:)
  end

  def self.create_payments_for_balances_up_to_date_for_bank_account_types(date, processor_type, bank_account_types)
    # Materialize holding-balance user ids, then look up bank accounts in user_id chunks.
    # The old single join (users × balances × bank_accounts) full-scanned bank_accounts
    # and blew the statement timeout; splitting it keeps each piece cheap.
    holding_balance_user_ids = self.holding_balance_user_ids

    bank_account_types.each do |bank_account_type|
      user_ids = holding_balance_user_ids.each_slice(BANK_ACCOUNT_LOOKUP_BATCH_SIZE).flat_map do |user_ids_batch|
        BankAccount.alive.where(user_id: user_ids_batch, type: bank_account_type).distinct.pluck(:user_id)
      end

      # Hand the sellers to per-slice jobs. One `User.where(id: user_ids)` over a large
      # cohort exceeds MySQL's range_optimizer_max_mem_size and full-scans the users
      # table, blowing the statement timeout (gumroad-private#955); slicing keeps each
      # lookup on the PK range plan, and a job per slice keeps progress durable across
      # worker restarts (gumroad-private#1284).
      self.enqueue_user_slices(date, processor_type, user_ids, bank_account_type:)
    end
  end

  # Ids of every user holding a positive unpaid balance (same set as User.holding_balance),
  # computed in bounded batches. The single-statement GROUP BY aggregates the whole balances
  # table and kept blowing MySQL's 5-minute statement cap in the contended batch window.
  #
  # We walk balances.user_id with a keyset cursor, aggregating HOLDING_BALANCE_ID_BATCH_SIZE
  # users per statement, and apply the positivity filter in Ruby rather than SQL HAVING:
  # HAVING runs before LIMIT, so a run of non-positive users would keep one statement
  # scanning, whereas plain GROUP BY streams exactly LIMIT groups off the
  # (state, user_id, amount_cents) covering index and stops. Grouping by user_id never
  # splits a user's SUM, so the union is exactly SUM > 0. Reads only balances, so ids for
  # deleted users may appear; callers resolve them via User.where(id:), which drops them.
  def self.holding_balance_user_ids
    user_ids = []
    last_user_id = 0

    loop do
      batch = Balance.unpaid
                     .where("user_id > ?", last_user_id)
                     .group(:user_id)
                     .order(:user_id)
                     .limit(HOLDING_BALANCE_ID_BATCH_SIZE)
                     .pluck(:user_id, Arel.sql("SUM(amount_cents)"))
      break if batch.empty?

      user_ids.concat(batch.filter_map { |user_id, amount_cents| user_id if amount_cents > 0 })
      last_user_id = batch.last.first
    end

    user_ids
  end

  def self.create_instant_payouts_for_balances_up_to_date(date)
    # Daily is a few hundred sellers. User.holding_balance groups the whole unpaid
    # balances table (~hours) to find them — start from the daily ids instead.
    daily_user_ids = User.where("json_data->'$.payout_frequency' = ?", User::PayoutSchedule::DAILY).ids
    holding_ids = if daily_user_ids.empty?
      []
    else
      Balance.unpaid.where(user_id: daily_user_ids).group(:user_id).having("SUM(amount_cents) > 0").pluck(:user_id)
    end
    users = User.where(id: holding_ids)
    self.create_instant_payouts_for_balances_up_to_date_for_users(date, users, perform_async: true, add_comment: true)
  end

  def self.create_payments_for_balances_up_to_date_for_users(date, processor_type, users, perform_async: false, retrying: false, bank_account_type: nil, from_admin: false, bypass_minimum_payout: false)
    raise ArgumentError.new("Cannot payout for today or future balances.") if date >= Date.current

    user_ids_to_pay = []

    users.each do |user|
      if self.is_user_payable(
        user, date,
        processor_type:,
        add_comment: true,
        from_admin:,
        bypass_minimum_payout:
      ) &&
      (
        from_admin ||
        # A requeue pays the period the seller already qualified for, so the cycle gate has
        # nothing left to decide — and it would reject exactly the sellers a requeue exists for.
        # #next_payout_cycle_date advances past this batch's period in two cases a requeue lands
        # in: the seller already has a payment row created today (it counts the row, not whether
        # it succeeded), and a monthly or quarterly seller whose cadence Friday is weeks out.
        retrying ||
        due_in_payout_batch?(user, date, processor_type)
      )
        user_ids_to_pay << user.id
        Rails.logger.info("Payouts: Payable user: #{user.id}")
      else
        Rails.logger.info("Payouts: Not payable user: #{user.id}")
      end
    end

    date_string = date.to_s
    if perform_async
      payout_processor = ::PayoutProcessorType.get(processor_type)
      options = processor_type == PayoutProcessorType::STRIPE && retrying ? { retrying: true } : {}
      payout_processor.enqueue_payments(user_ids_to_pay, date_string, **options)
    else
      payments = []
      user_ids_to_pay.each do |user_id|
        payments << PayoutUsersService.new(date_string:,
                                           processor_type:,
                                           user_ids: user_id,
                                           retrying:).process
      end
      payments.compact
    end
  end

  def self.due_in_payout_batch?(user, date, processor_type)
    # Compare with the cycle, not the seller's earlier rail day. A delayed batch
    # can still belong to this cycle after the seller's rail day has passed.
    cycle = user.next_payout_cycle_date
    return true if cycle.present? && date + User::PayoutSchedule::PAYOUT_DELAY_DAYS >= cycle

    # A monthly or quarterly seller normally misses weekly batches, and daily
    # schedules have their own cycle. Don't fill their history with expected skips.
    if user.payout_frequency == User::WEEKLY
      record_batch_skip(user, date, processor_type, cycle ? "next cycle is #{cycle}" : "no scheduled cycle")
    end
    false
  end
  private_class_method :due_in_payout_batch?

  # This is the batch cutoff, not a promised transfer date. Keep the reason in
  # the admin payout history, separate from the seller's actionable message.
  def self.record_batch_skip(user, date, processor_type, reason)
    content = "#{processor_type || 'Scheduled'} payout check for balances through #{date}: #{reason}."
    key = "#{PayoutNoteVisibility::BATCH_SKIP_KEY_PREFIX}#{Digest::SHA256.hexdigest(content)}"
    user.add_payout_note(content:, seller_visible: false, idempotency_key: key)
  end
  private_class_method :record_batch_skip

  def self.create_instant_payouts_for_balances_up_to_date_for_users(date, users, perform_async: false, from_admin: false, add_comment: false)
    raise ArgumentError.new("Cannot payout for today or future balances.") if date >= Date.current

    user_ids_to_pay = []

    users.each do |user|
      if self.is_user_payable(
        user, date,
        processor_type: PayoutProcessorType::STRIPE,
        add_comment:,
        from_admin:,
        payout_type: Payouts::PAYOUT_TYPE_INSTANT
      )
        user_ids_to_pay << user.id
        Rails.logger.info("Instant Payouts: Payable user: #{user.id}")
      else
        Rails.logger.info("Instant Payouts: Not payable user: #{user.id}")
      end
    end

    date_string = date.to_s
    if perform_async
      StripePayoutProcessor.enqueue_payments(user_ids_to_pay, date_string, payout_type: Payouts::PAYOUT_TYPE_INSTANT)
    else
      payments = []
      user_ids_to_pay.each do |user_id|
        payments << PayoutUsersService.new(date_string:,
                                           processor_type: PayoutProcessorType::STRIPE,
                                           payout_type: Payouts::PAYOUT_TYPE_INSTANT,
                                           user_ids: user_id).process
      end
      payments.compact
    end
  end

  # Raised, with nothing claimed, when a single-payment caller meets a seller who needs several.
  class MultiplePayoutGroupsError < StandardError; end

  def self.create_payment(date, processor_type, user, payout_type: Payouts::PAYOUT_TYPE_STANDARD)
    create_payments(date, processor_type, user, payout_type:, single_group: true).first
  end

  # Claim and persist every group before preparation can move money at Stripe.
  def self.create_payments(date, processor_type, user, payout_type: Payouts::PAYOUT_TYPE_STANDARD, single_group: false, retrying: false)
    payout_processor = ::PayoutProcessorType.get(processor_type)
    # Unrestricted claims are dated before the claim so a hold landing mid-run cannot post-date
    # hold_started_at; claims made under the hold are dated now so they count in the reserve base.
    claimed_at = Time.current
    groups = ActiveRecord::Base.transaction(requires_new: true) do
      balances, under_reserve = mark_balances_processing(date, processor_type, user, payout_type:)
      next [] if balances.empty?

      payout_groups = if payout_processor.respond_to?(:payout_groups)
        payout_processor.payout_groups(user, balances)
      else
        [[nil, nil, balances]]
      end

      # Eligibility can exclude entire debt sources or one side of a sale/refund pair.
      # Judge the complete ledger using the same account/currency grouping as the payout.
      ledger = balances + user.unpaid_balances_up_to_date(date).to_a
      ledger_groups = if payout_processor.respond_to?(:payout_groups)
        payout_processor.payout_groups(user, ledger)
      else
        [[nil, nil, ledger]]
      end
      debt_reserve = orphan_debt_reserve(payout_processor, balances, ledger, ledger_groups, payout_groups,
                                         minimum_cents: payout_minimum_cents(user, payout_type))
      if negative_ledger?(payout_processor, ledger, ledger_groups) || debt_reserve.nil?
        Rails.logger.info("Payouts: Negative balance for #{user.id}")
        # Track the latest debit for each unresolved negative balance. Credits can reduce an
        # existing debt without a new alert, while a later debit on the same row must report.
        negative_ids = ledger.filter_map { |balance| balance.id if balance.amount_cents.negative? }
        blocking_keys = if negative_ids.any?
          latest_debits = ApplicationRecord.connected_to(role: :writing) do
            BalanceTransaction.where(balance_id: negative_ids).where("issued_amount_net_cents < 0").group(:balance_id).maximum(:id)
          end
          negative_ids.map { |id| latest_debits[id] ? "t#{latest_debits[id]}" : "b#{id}" }
        else
          ledger.map { |balance| "b#{balance.id}" }
        end
        note_prefix = "Payout #{processor_type} withheld for ledger "
        previous_note = user.comments.with_type_payout_note.alive
                            .where(author_id: GUMROAD_ADMIN_ID)
                            .where("content LIKE ?", "#{note_prefix}%")
                            .order(created_at: :desc, id: :desc).first
        known_keys = previous_note&.json_data&.fetch("ledger_hold_debt_keys", []) || []
        new_keys = blocking_keys - known_keys
        notify = false
        if previous_note.nil? || new_keys.any?
          incident_keys = (known_keys | blocking_keys).sort
          hold_key = Digest::SHA256.hexdigest(incident_keys.join(","))[0, 16]
          note = "#{note_prefix}#{hold_key} because the unpaid ledger is not payable. Reconcile the unpaid balance ledger before retry."
          hold_note = user.add_payout_note(content: note, seller_visible: false,
                                           json_data: { "ledger_hold_debt_keys" => incident_keys, "ledger_hold_notification_state" => "claimed", "ledger_hold_claimed_at" => Time.current.iso8601 })
          notify = true
        else
          hold_note = previous_note
          state = hold_note.json_data["ledger_hold_notification_state"]
          claimed_at = hold_note.json_data["ledger_hold_claimed_at"]
          if state == "failed" || (state == "claimed" && claimed_at && Time.zone.parse(claimed_at) < 15.minutes.ago)
            hold_note.update!(json_data: hold_note.json_data.merge("ledger_hold_notification_state" => "claimed", "ledger_hold_claimed_at" => Time.current.iso8601))
            notify = true
          end
        end
        if notify
          ActiveRecord.after_all_transactions_commit do
            ErrorNotifier.notify("Payout withheld for non-payable ledger",
                                 user_id: user.id, payout_period_end_date: date.to_s, processor_type:)
            hold_note.update!(json_data: hold_note.json_data.merge("ledger_hold_notification_state" => "notified"))
          rescue => error
            Rails.logger.error("Payouts: ledger hold notification failed for #{user.id}: #{error.class}: #{error.message}")
            begin
              hold_note.update!(json_data: hold_note.json_data.merge("ledger_hold_notification_state" => "failed"))
            rescue => state_error
              Rails.logger.error("Payouts: ledger hold notification state failed for #{user.id}: #{state_error.class}: #{state_error.message}")
            end
          end
        end
        balances.each(&:mark_unpaid!)
        next []
      end

      if debt_reserve.any?
        debt_reserve.each(&:mark_unpaid!)
        payout_groups = payout_groups.map do |merchant_account, payout_currency, group_balances|
          [merchant_account, payout_currency, group_balances - debt_reserve]
        end
        add_debt_reserve_note(user, processor_type, debt_reserve, -orphan_debt_cents(payout_processor, ledger_groups))
      end

      # A group the claim left non-positive has nothing to send; releasing it keeps a zero- (or
      # negative-) amount payout off the processor.
      payout_groups = payout_groups.reject do |_, _, group_balances|
        next false if group_balances.sum(&:amount_cents).positive?

        group_balances.each(&:mark_unpaid!)
        true
      end
      next [] if payout_groups.empty?

      if retrying && processor_type == PayoutProcessorType::STRIPE
        counts = RequeueTransientlyFailedPayoutsJob.failure_counts(date, user_id: user.id)
        payout_groups = payout_groups.select do |merchant_account, payout_currency, group_balances|
          account_id = RequeueTransientlyFailedPayoutsJob.group_account_id(merchant_account, group_balances)
          eligible = RequeueTransientlyFailedPayoutsJob.retryable_group?(counts, user.id, account_id, payout_currency)
          group_balances.each(&:mark_unpaid!) unless eligible
          eligible
        end
      end

      # Raising here rolls the claim back, so the caller never sees a subset of prepared Payments.
      raise MultiplePayoutGroupsError, "user #{user.id} needs #{payout_groups.size} payouts" if single_group && payout_groups.size > 1
      EarlyPayoutsService.verify_claim!(user, processor_type, payout_groups.flat_map(&:last)) if payout_type == PAYOUT_TYPE_EARLY

      payout_groups.map do |merchant_account, payout_currency, group_balances|
        bank_account = user.active_bank_account unless processor_type == PayoutProcessorType::PAYPAL
        if processor_type == PayoutProcessorType::STRIPE && (merchant_account.nil? || payout_currency != merchant_account.currency.to_s)
          bank_account = nil
        end
        payment = Payment.create!(
          user:,
          balances: group_balances,
          processor: processor_type,
          processor_fee_cents: 0,
          payout_period_end_date: date,
          payout_type:,
          created_at: under_reserve ? Time.current : claimed_at,
          payment_address: (user.paypal_payout_email if processor_type == ::PayoutProcessorType::PAYPAL),
          currency: payout_currency || Currency::USD,
          stripe_connect_account_id: merchant_account&.charge_processor_merchant_id,
          bank_account:
        )
        [payment, merchant_account, payout_currency, group_balances]
      end
    end

    groups.map do |payment, merchant_account, payout_currency, group_balances|
      payment_errors = if payout_processor.respond_to?(:payout_groups)
        payout_processor.prepare_payment_and_set_amount(payment, group_balances, merchant_account, payout_currency)
      else
        payout_processor.prepare_payment_and_set_amount(payment, group_balances)
      end
      payment.mark_processing! unless payment.failed?
      [payment, payment_errors]
    rescue => error
      # The processor owns transfer reversal and unknown-outcome holds; do not overwrite its reason.
      unless payment.failed?
        payment.error_message = "#{error.class}: #{error.message}".truncate(1000)
        payment.mark_failed!(Payment::FailureReason::PROCESSOR_UNAVAILABLE)
        if processor_type == PayoutProcessorType::STRIPE
          StripePayoutProcessor.reverse_internal_transfer_or_hold_payouts!(payment, payment.failure_reason)
        end
      end
      ErrorNotifier.notify(error, payment_id: payment.id)
      [payment, [error.message]]
    end
  end

  # A negative ledger group holds every group, except a debt in a currency its account cannot pay
  # out: orphan_debt_reserve covers that one instead.
  def self.negative_ledger?(payout_processor, ledger, ledger_groups)
    ledger.sum(&:amount_cents) <= 0 ||
      ledger_groups.any? do |_, _, group_balances|
        group_balances.sum(&:amount_cents).negative? && !unpayable_currency_group?(payout_processor, group_balances)
      end
  end
  private_class_method :negative_ledger?

  # The claim skips a debt in a currency the account cannot pay out, so the claimed rows can exceed
  # what the seller is owed. Keep claimed rows unpaid so the unpaid ledger stays at zero or more.
  # There is no FX netting: the debt row stays unpaid for reconciliation. Returns the rows to keep
  # unpaid, or nil when no choice keeps the payout within the ledger and at or above the minimum.
  def self.orphan_debt_reserve(payout_processor, balances, ledger, ledger_groups, payout_groups, minimum_cents:)
    return [] if orphan_debt_cents(payout_processor, ledger_groups).zero?

    ledger_cents = ledger.sum(&:amount_cents)
    return unless ledger_cents.positive?

    # Rows cannot be split, and a group left non-positive is released whole, so compare candidates
    # on what they actually pay: nothing kept, a largest-first fit topped up with the smallest row
    # left, the smallest covering row, or one whole group. Pay the most the ledger allows.
    shortfall_cents = balances.sum(&:amount_cents) - ledger_cents
    rows = balances.select { |balance| balance.amount_cents.positive? }.sort_by { |balance| [-balance.amount_cents, balance.id] }
    fit = []
    remaining_cents = shortfall_cents
    rows.each do |balance|
      next if balance.amount_cents > remaining_cents

      fit << balance
      remaining_cents -= balance.amount_cents
    end
    top_up = (rows - fit).last
    fit << top_up if remaining_cents.positive? && top_up
    single = rows.reverse.find { |balance| balance.amount_cents >= shortfall_cents }
    candidates = [[], fit, single && [single], *payout_groups.map { |_, _, group_balances| group_balances }].compact

    paid_cents = ->(reserve) { payout_groups.sum { |_, _, group_balances| [(group_balances - reserve).sum(&:amount_cents), 0].max } }
    reserve = candidates.select { |candidate| paid_cents.(candidate) <= ledger_cents }.max_by { |candidate| paid_cents.(candidate) }
    # Eligibility checked the minimum on the ledger, and the minimum includes Stripe's cross-border
    # floor, so a payout the reserve shrinks under it must not go out.
    reserve if reserve && paid_cents.(reserve) >= minimum_cents
  end
  private_class_method :orphan_debt_reserve

  def self.orphan_debt_cents(payout_processor, ledger_groups)
    ledger_groups.sum do |_, _, group_balances|
      group_cents = group_balances.sum(&:amount_cents)
      group_cents.negative? && unpayable_currency_group?(payout_processor, group_balances) ? group_cents : 0
    end
  end
  private_class_method :orphan_debt_cents

  def self.unpayable_currency_group?(payout_processor, group_balances)
    payout_processor.respond_to?(:unpayable_currency_group?) && payout_processor.unpayable_currency_group?(group_balances)
  end
  private_class_method :unpayable_currency_group?

  # Support-only: explains why a payout is smaller than the unpaid balances. Not repeated while the
  # newest note names the same debt, since the rows kept unpaid can change every run.
  def self.add_debt_reserve_note(user, processor_type, reserve, debt_cents)
    debt = user.formatted_dollar_amount(debt_cents, no_cents_if_whole: false)
    debt_clause = "to cover a #{debt} debt in a currency the Stripe account cannot pay out"
    return if newest_note_is_hidden_repeat?(user, /#{Regexp.escape(debt_clause)}\./)

    amount = user.formatted_dollar_amount(reserve.sum(&:amount_cents), no_cents_if_whole: false)
    user.add_payout_note(
      content: "Payout #{processor_type} left #{amount} unpaid #{debt_clause}. Reconcile the debt to release it.",
      seller_visible: false
    )
  end
  private_class_method :add_debt_reserve_note

  def self.under_chargeback_rate_reserve?(user, payout_type:)
    [PAYOUT_TYPE_INSTANT, PAYOUT_TYPE_EARLY].exclude?(payout_type) && user.chargeback_rate_payout_reserve_active?
  end
  private_class_method :under_chargeback_rate_reserve?

  def self.mark_balances_processing(date, processor_type, user, payout_type: Payouts::PAYOUT_TYPE_STANDARD)
    # Decide under the seller lock. with_lock reloads, so a hold another process activated after
    # create_payment started is visible and we apply the 75/25 filter instead of paying 100%.
    # The lock also stops two processor jobs from each taking 75% of the same pot.
    user.with_lock do
      under_reserve = under_chargeback_rate_reserve?(user, payout_type:)
      # Any live pause that is not payable as a reserve (instant payout, seller's own pause
      # on top, deleted account, kill switch on, admin/Stripe pause) is a full block, not an
      # unrestricted claim — otherwise the same race the reserve re-check closes would release
      # 100% here. Checking payouts_paused? rather than the chargeback predicate matters when
      # an admin or Stripe pause lands after eligibility: it overwrites payouts_paused_by, so
      # the chargeback predicate goes false and the stronger pause would claim everything,
      # reserve included. An admin who wants to pay a paused seller lifts the pause first.
      if user.payments.stripe_debt_unresolved.exists? || (!under_reserve && user.payouts_paused?)
        record_batch_skip(user, date, processor_type, "payouts paused at claim") if payout_type == PAYOUT_TYPE_STANDARD
        next [[], false]
      end

      balances = select_and_claim_payable_balances(date, processor_type, user, payout_type:, under_reserve:)
      [balances, under_reserve]
    end
  end
  private_class_method :mark_balances_processing

  def self.select_and_claim_payable_balances(date, processor_type, user, payout_type:, under_reserve:)
    unpaid_balances = user.unpaid_balances_up_to_date(date)
    payable_balances = payable_balances_for_processor(user, unpaid_balances, processor_type)
    minimum_cents = payout_minimum_cents(user, payout_type)
    if under_reserve && payable_balances.any?
      # The reserve chooses a global oldest-row prefix before each processor intersects it
      # with its own rail. Otherwise a newer PayPal/Stripe row can leapfrog an older row on
      # another rail, shrinking the future cap and starving the older balance.
      # The minimum applies to that global prefix, matching the account-level check in
      # is_user_payable — a rail's share can be under the minimum (as without the hold),
      # but a per-rail floor would drop every slice of an eligible payout split across rails.
      # paid_cents counts this date's earlier rail toward the minimum, as is_user_payable
      # does — otherwise the second rail recomputes from the residual and skips its share.
      reserve_selected_ids = apply_chargeback_rate_reserve(
        user,
        chargeback_rate_reserve_payable_balances(user, unpaid_balances),
        minimum_cents:,
        unpaid_cents: unpaid_balances.sum(&:amount_cents),
        paid_cents: claimed_cents_for_payout_date(user, date),
        reserve_active: true
      ).map(&:id)

      payable_balances = payable_balances.select { |balance| reserve_selected_ids.include?(balance.id) }
      record_batch_skip(user, date, processor_type, "chargeback reserve excluded all balances for this processor") if payable_balances.empty?
    end

    # Eligibility check and transition happen under the same lock, so only balances we
    # actually claim are returned.
    payable_balances.filter_map do |balance|
      balance.with_lock do
        next unless balance.unpaid?

        balance.mark_processing!
        balance
      end
    end
  end
  private_class_method :select_and_claim_payable_balances

  def self.payout_minimum_cents(user, payout_type)
    case payout_type
    when PAYOUT_TYPE_INSTANT then StripePayoutProcessor::MINIMUM_INSTANT_PAYOUT_AMOUNT_CENTS
    when PAYOUT_TYPE_EARLY then EarlyPayoutsService::MINIMUM_RECEIVED_CENTS
    else user.minimum_payout_amount_cents
    end
  end
  private_class_method :payout_minimum_cents

  def self.payable_balances_for_processor(user, balances, processor_type)
    payout_processor = ::PayoutProcessorType.get(processor_type)
    payable_balances = balances.select do |balance|
      payout_processor.is_balance_payable(balance)
    end

    if payout_processor.respond_to?(:filter_aggregate_payable_balances)
      payout_processor.filter_aggregate_payable_balances(user, payable_balances)
    else
      payable_balances
    end
  end
  private_class_method :payable_balances_for_processor

  def self.chargeback_rate_reserve_payable_balances(user, balances)
    ::PayoutProcessorType.all.flat_map do |processor_type|
      payable_balances_for_processor(user, balances, processor_type)
    end.uniq
  end
  private_class_method :chargeback_rate_reserve_payable_balances

  # Cents held back so the seller never receives more than (100 - reserve)% of what they had
  # under this hold. Ceil so a 1-cent leftover cannot round the seller into a full payout.
  def self.chargeback_rate_reserve_cents(unpaid_cents)
    return 0 if unpaid_cents <= 0

    (unpaid_cents * User::CHARGEBACK_RATE_PAYOUT_RESERVE_PERCENT / 100.0).ceil
  end

  # Reserve for THIS run. The 25% is taken of (unpaid + already paid under this hold), not of
  # the current unpaid remainder — recomputing from the remainder each schedule would release
  # 25% of an ever-smaller pot and drain the reserve across runs. Clamped to unpaid_cents:
  # the hold can never owe back more than what is still here.
  def self.chargeback_rate_reserve_cents_for_run(user, unpaid_cents)
    return 0 if unpaid_cents <= 0

    paid_under_hold = paid_cents_under_chargeback_rate_hold(user)
    reserve = chargeback_rate_reserve_cents(unpaid_cents + paid_under_hold)
    [reserve, unpaid_cents].min
  end

  def self.paid_cents_under_chargeback_rate_hold(user)
    hold_started_at = user.chargeback_rate_payout_hold_started_at
    return 0 if hold_started_at.nil?

    # Payments created under the hold (USD balances, not payout-currency amount_cents)
    # plus processing rows that have not been attached to a Payment yet. The seller
    # lock releases before create_payment, so the second rail must see the first
    # rail's claim even while its Payment is still `creating`.
    paid_via_payments = user.payments.where(
      state: [Payment::CREATING, Payment::PROCESSING, Payment::UNCLAIMED, Payment::COMPLETED]
    )
                            .where("payments.created_at >= ?", hold_started_at)
                            .joins(:balances)
                            .sum("balances.amount_cents")
    # updated_at is the claim time (mark_processing! touches it), mirroring the created_at
    # anchor above: a payment-less processing row orphaned by a failed save! BEFORE the hold
    # must not inflate the base forever. A later touch re-includes such a row, which only
    # over-reserves — the fail-closed direction.
    claimed_without_payment = user.balances.processing.where.missing(:payments)
                                  .where("balances.updated_at >= ?", hold_started_at)
                                  .sum(:amount_cents)
    paid_via_payments + claimed_without_payment
  end
  private_class_method :paid_cents_under_chargeback_rate_hold

  # Cents another rail already claimed toward this payout date (balance USD cents, not the
  # payout-currency amount), credited against the payout minimum only, never the reserve cap.
  # Deliberately Payment-backed only — CREATING is enough, the row exists right after save!.
  # Counting payment-less processing rows here would let a balance orphaned by a failed save!
  # on an earlier date pass a later date's minimum; missing a concurrent rail still inside the
  # claim-to-save gap just skips that share this cycle, the fail-closed direction.
  def self.claimed_cents_for_payout_date(user, date)
    user.payments.where(
      payout_period_end_date: date,
      state: [Payment::CREATING, Payment::PROCESSING, Payment::UNCLAIMED, Payment::COMPLETED]
    )
        .joins(:balances)
        .sum("balances.amount_cents")
  end
  private_class_method :claimed_cents_for_payout_date

  # Same whole-row selection the payment path uses. Eligibility and the Payouts page must
  # not advertise aggregate 75% when no prefix of unpaid rows actually fits under the cap.
  def self.payable_cents_after_chargeback_rate_reserve(user, balances, minimum_cents: 0, paid_cents: 0)
    apply_chargeback_rate_reserve(user, balances, minimum_cents:, paid_cents:).sum(&:amount_cents)
  end

  # Estimate only when the selected balances can go to this destination without a live currency lookup.
  def self.reserve_payout_matches?(user, date, processor_type, amount_cents)
    return false unless user.compliant? && guardian_requirement_met?(user)

    balances = user.unpaid_balances_up_to_date(date).includes(:merchant_account)
    return false if balances.any? { |balance| balance.merchant_account.nil? }

    selected = apply_chargeback_rate_reserve(user, balances, minimum_cents: user.minimum_payout_amount_cents)
    return false unless selected.sum(&:amount_cents) == amount_cents

    processor = PayoutProcessorType.get(processor_type)
    return false unless processor.is_user_payable(user, amount_cents)

    if processor_type == PayoutProcessorType::STRIPE
      # A negative group can block the whole payout or require another reserve.
      if balances.any? { |balance| balance.amount_cents.negative? }
        groups = processor.payout_groups(user, balances)
        return false if groups.any? { |_, _, group| group.sum(&:amount_cents).negative? }
      end

      stripe_account = user.stripe_account
      return false if selected.any? do |balance|
        account = balance.merchant_account
        account.holder_of_funds == HolderOfFunds::STRIPE &&
          (account != stripe_account || balance.holding_currency != account.currency.to_s)
      end
    end

    payable_balances_for_processor(user, selected, processor_type).size == selected.size
  end

  # Oldest unpaid rows whose sum is at most the payable set minus the reserve. Do not split a
  # row: a single balance larger than the cap stays unpaid this cycle. The selected sum must
  # itself clear minimum_cents — the aggregate can pass eligibility while whole-row selection
  # stops short of it (e.g. $90 + $110 rows: eligible at $150, but only the $90 row fits).
  #
  # Stop at the first row that does not fit. Skipping it to take later smaller rows would pay
  # those now, raise paid_under_hold, and shrink the cap on the oversized oldest row so it
  # can never catch up. Waiting lets newer sales grow the pot until the oldest row itself fits.
  #
  # `unpaid_cents` is the reserve base (defaults to this slice). Payment selection is often
  # processor-filtered; the 25% must still be of the whole unpaid pot plus paid-under-hold.
  #
  # `paid_cents` counts toward the minimum only: rails run sequentially, so the second rail
  # re-selects from the residual pot and its share alone can sit under the minimum even though
  # the payout date's total cleared it. Without the credit that share is stranded unpaid.
  #
  # `reserve_active` lets the payment path pin the decision it made under the seller lock — a
  # kill-switch flip between that decision and this call must not turn a 75% claim into 100%.
  def self.apply_chargeback_rate_reserve(user, balances, minimum_cents:, unpaid_cents: nil, paid_cents: 0, reserve_active: nil)
    reserve_active = user.chargeback_rate_payout_reserve_active? if reserve_active.nil?
    return balances unless reserve_active

    total = unpaid_cents.nil? ? balances.sum(&:amount_cents) : unpaid_cents
    cap = total - chargeback_rate_reserve_cents_for_run(user, total)
    return [] if cap <= 0

    selected = []
    running = 0
    balances.sort_by { |balance| [balance.date, balance.id] }.each do |balance|
      next if balance.amount_cents <= 0
      break if running + balance.amount_cents > cap

      selected << balance
      running += balance.amount_cents
    end
    return [] if running + paid_cents < minimum_cents

    selected
  end
  private_class_method :apply_chargeback_rate_reserve
end
