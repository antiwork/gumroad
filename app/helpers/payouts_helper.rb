# frozen_string_literal: true

module PayoutsHelper
  include CurrencyHelper
  # Payments before this date don't have balances associated with them (pre rolling payouts)
  OLDEST_DISPLAYABLE_PAYOUT_PERIOD_END_DATE = Date.parse("2013-01-04")

  # Matches both the current and the legacy below-minimum payout notes so the
  # Payouts page can fold the skip date into its own notice instead of
  # rendering the stored note verbatim.
  BELOW_MINIMUM_PAYOUT_NOTE_REGEX = /\A(?:Your payout|Payout) on (?<date>\w+ \d{1,2}, \d{4}) was skipped because (?:your balance of .+ was below|the account balance .+ was less than the minimum payout amount)/

  # Notes written before the below-minimum fix attributed a skipped payout to a
  # review that doesn't exist ("not_reviewed" is the default state, not an
  # active review). For a not-reviewed seller whose balance is below the
  # minimum, the real cause of the skip is the balance, so these stale notes
  # are folded into the same below-minimum notice instead of being shown.
  UNDER_REVIEW_PAYOUT_NOTE_REGEX = /\APayout on (?<date>\w+ \d{1,2}, \d{4}) was skipped because the account was under review\.\z/

  # How far back the Payouts banner looks for a seller-facing payout note. The scan itself now
  # lives on User#latest_seller_visible_payout_note, because the payout pipeline needs the same
  # lookup to decide whether a weekly note would bury a seller-facing explanation.
  MAX_PAYOUT_NOTES_SCANNED_FOR_BANNER = PayoutNoteVisibility::MAX_NOTES_SCANNED

  def formatted_payout_date(payout_date)
    return "" if payout_date.nil?
    payout_date.strftime("%B #{payout_date.day.ordinalize}, %Y")
  end

  def payout_period_data(user, payment = nil)
    payout_period_data = {
      should_be_shown_currencies_always: user.should_be_shown_currencies_always?,
      # A period's status can't say whether its payout has gone out: while payouts are paused the
      # current period reports "paused" too, so the destination line would claim the unpaid balance
      # was already sent.
      is_current_period: payment.nil?
    }
    if payment.nil?
      # Current payout period
      payout_period_data.merge(current_payout_period_data(user:))
    else
      payout_period_data.merge(old_payout_period_data(user:, payment:))
    end
  end

  def current_payout_end_date(user)
    next_payout_date = user.next_payout_date
    if user.payout_frequency == User::DAILY
      next_payout_date - 1
    else
      # The period a payout covers comes from the payout cycle rather than a fixed number of
      # days before the payout date: the seller's payout date sits on their own rail's
      # weekday, which can be up to three days before the cycle's Friday.
      user.payout_period_end_date_for_payout_date(next_payout_date)
    end
  end

  def current_payout_period_data(user:)
    payout_period_data = {}
    minimum_payout_amount_cents = user.minimum_payout_amount_cents
    payout_period_data[:minimum_payout_amount_cents] = minimum_payout_amount_cents
    payout_period_data[:formatted_minimum_payout_amount] = user.formatted_payout_minimum(minimum_payout_amount_cents) if user.local_payout_minimum
    # Same settled-balance check as Payouts.is_user_payable, so the page never announces a payout the run will skip.
    # Without a payout date there is no cut-off to apply.
    if user.unpaid_balance_cents >= minimum_payout_amount_cents && user.next_payout_date
      payout_period_end_date = current_payout_end_date(user)
      payable_cents = user.unpaid_balance_cents_up_to_date(payout_period_end_date) + user.paid_payments_cents_for_date(payout_period_end_date)
      payout_period_data[:is_user_payable] = payable_cents >= minimum_payout_amount_cents
    else
      payout_period_data[:is_user_payable] = user.unpaid_balance_cents >= minimum_payout_amount_cents
    end

    if payout_period_data[:is_user_payable]
      payout_period_data[:status] = user.payouts_status

      previous_payment = user.payments.completed_or_processing
                             .displayable
                             .order("created_at DESC")
                             .first

      payout_period_end_date = current_payout_end_date(user)
      payout_period_data[:displayable_payout_period_range] = displayable_payout_period_range(previous_payment, payout_period_end_date)
      unpaid_balances = user.unpaid_balances_up_to_date(payout_period_end_date)
      if user.chargeback_rate_payout_reserve_active?
        unpaid_cents = unpaid_balances.sum(&:amount_cents)
        payout_period_data[:payout_cents] = Payouts.payable_cents_after_chargeback_rate_reserve(
          user, unpaid_balances, minimum_cents: user.minimum_payout_amount_cents
        )
        # Only the 25% policy reserve belongs under the reserve label. The rest of the unpaid
        # balance waits for a later payout (whole-row selection stops under the cap; a prefix
        # below the minimum pays nothing). unpaid - payable made it the whole balance on a $0 cycle.
        payout_period_data[:payout_reserve_cents] = Payouts.chargeback_rate_reserve_cents_for_run(user, unpaid_cents)
        payout_period_data[:payout_waiting_cents] = unpaid_cents - payout_period_data[:payout_reserve_cents] - payout_period_data[:payout_cents]
        payout_period_data[:payout_reserve_percent] = User::CHARGEBACK_RATE_PAYOUT_RESERVE_PERCENT
      else
        payout_period_data[:payout_cents] = user.unpaid_balance_cents_up_to_date(payout_period_end_date)
      end
      # Always show cents so the total matches the breakdown lines above it ($300.00, not $300).
      payout_period_data[:payout_displayed_amount] = formatted_dollar_amount(payout_period_data[:payout_cents], no_cents_if_whole: false)
      payout_period_data[:payout_date_formatted] = formatted_payout_date(user.next_payout_date)
      payout_period_data[:type] = if user.payout_frequency == User::DAILY && Payouts.is_user_payable(user, payout_period_end_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT)
        Payouts::PAYOUT_TYPE_INSTANT
      else
        Payouts::PAYOUT_TYPE_STANDARD
      end

      balance_ids = unpaid_balances.map(&:id)
      payout_period_data.merge!(payout_sales_data(user:, balance_ids:,
                                                  start_date: previous_payment&.payout_period_end_date.try(:next),
                                                  end_date: payout_period_end_date))

      payout_period_data.merge!(payout_method_details(user:))
    else
      payout_period_data[:status] = "not_payable"
      payout_period_data[:balance_cents] = user.unpaid_balance_cents
      # The page explains a below-minimum balance from `balance_cents`, but the whole balance can
      # clear the minimum while the amount settled by the run's cut-off does not. Those sellers
      # were told to reach $100 they already had, so hand the page the settled figure as well.
      if user.next_payout_date
        payout_period_end_date = current_payout_end_date(user)
        settled_cents = user.unpaid_balance_cents_up_to_date(payout_period_end_date) + user.paid_payments_cents_for_date(payout_period_end_date)
        if settled_cents < minimum_payout_amount_cents && user.unpaid_balance_cents >= minimum_payout_amount_cents
          payout_period_data[:settled_balance_cents] = settled_cents
        end
      end
    end

    # Only notes written for the seller may be rendered here. Notes that record internal state
    # (why an automated retry stopped, what support still has to do) are phrased for staff and
    # must never reach the person they describe — see PayoutNoteVisibility.
    last_payout_note = user.latest_seller_visible_payout_note
    payout_note = \
      if last_payout_note.present? && last_payout_note.created_at.to_i > user.payments.completed_or_processing.last&.created_at.to_i
        last_payout_note.content.gsub("via Stripe ", "")
      else
        nil
      end

    if (below_minimum = payout_note&.match(BELOW_MINIMUM_PAYOUT_NOTE_REGEX))
      # The current notice has the live minimum. Keep the original note only
      # when it explains a shortfall in settled funds at that same minimum.
      if payout_period_data[:settled_balance_cents]
        minimum = user.formatted_payout_minimum(minimum_payout_amount_cents)
        payout_note = nil unless payout_note.include?("below the #{minimum} minimum") || payout_note.include?("minimum payout amount of #{minimum} USD")
      else
        payout_period_data[:skipped_payout_date] = below_minimum[:date] if payout_period_data[:status] == "not_payable"
        payout_note = nil
      end
    elsif (pause = payout_note&.match(Payouts::PAUSED_PAYOUT_NOTE_REGEX))
      active = case pause[:source]
               when nil # The reserve note names both the seller switch and the hold.
                 user.payouts_paused_by_user? && user.chargeback_rate_payout_reserve_available?
               when User::PAYOUT_PAUSE_SOURCE_USER
                 user.payouts_paused_by_user?
               when "payout processor"
                 user.payouts_paused_by_source == User::PAYOUT_PAUSE_SOURCE_STRIPE
               else
                 user.payouts_paused_by_source == pause[:source]
      end
      if !active
        payout_note = nil
      elsif pause[:source].nil? && payout_period_data[:status] == "paused"
        payout_period_data[:pause_checked_on] = pause[:date]
      end
    elsif payout_period_data[:status] == "not_payable" && user.not_reviewed? && payout_note&.match?(UNDER_REVIEW_PAYOUT_NOTE_REGEX)
      # A stale "under review" note on a not-reviewed account blames a review
      # that doesn't exist, so we hide it and let the below-minimum notice
      # explain the current state. We deliberately don't claim the old skip was
      # caused by the balance: the note doesn't record the balance at the time,
      # and it may have been written while the balance was above the minimum
      # (the account was skipped back then for not being reviewed yet).
      payout_note = nil
    end
    payout_period_data[:payout_note] = payout_note

    payout_period_data
  end

  def old_payout_period_data(user:, payment:)
    payout_period_data = {}
    previous_payment = user.payments.completed_or_processing
      .displayable
      .where("created_at <= ?", payment.created_at)
      .where("id < ?", payment.id)
      .order("created_at DESC")
      .first

    formatted_payout_period_end_date = formatted_payout_date(payment.payout_period_end_date)

    payout_period_data[:displayable_payout_period_range] = if previous_payment.present?
      if previous_payment.payout_period_end_date == payment.payout_period_end_date
        "Activity on #{formatted_payout_period_end_date}"
      else
        "Activity from #{formatted_payout_date(previous_payment.payout_period_end_date + 1)} to #{formatted_payout_period_end_date}"
      end
    else
      "Activity up to #{formatted_payout_period_end_date}"
    end

    payout_period_data[:payout_date_formatted] = formatted_payout_date(payment.created_at)
    payout_period_data[:payout_currency] = payment.currency
    payout_period_data[:payout_cents] = payment.amount_cents
    payout_period_data[:payout_displayed_amount] = payment.displayed_amount(no_cents_if_whole: false)
    payout_period_data[:is_processing] = payment.processing?
    payout_period_data[:arrival_date] = payment.arrival_date ? formatted_payout_date(Time.zone.at(payment.arrival_date)) : nil
    payout_period_data[:status] = payment.state
    payout_period_data[:payment_external_id] = payment.external_id
    payout_period_data[:type] = payment.payout_type || Payouts::PAYOUT_TYPE_STANDARD

    payout_period_data[:payout_note] = nil

    balance_ids = payment.balances.map(&:id)
    payout_period_data.merge!(payout_sales_data(user:, balance_ids:,
                                                start_date: previous_payment&.payout_period_end_date.try(:next),
                                                end_date: payment.payout_period_end_date))

    if payment.gumroad_fee_cents.present?
      payout_period_data[:fees_cents] = payout_period_data[:fees_cents].to_i + payment.gumroad_fee_cents
      payout_period_data[:direct_fees_cents] = payout_period_data[:direct_fees_cents].to_i + payment.gumroad_fee_cents
    end

    payout_period_data.merge(payout_method_details(payment:))
  end

  def payout_sales_data(user:, balance_ids:, start_date:, end_date:)
    sales_data_from_balances = user.sales_data_for_balance_ids(balance_ids)
    paypal_sales_data = user.paypal_sales_data_for_duration(start_date:, end_date:)
    total_sales_data_for_payout = sales_data_from_balances.merge(paypal_sales_data) { |_key, value1, value2| value1 + value2 }
    paypal_payout_cents = user.paypal_payout_net_cents(paypal_sales_data)
    total_sales_data_for_payout[:paypal_payout_cents] = paypal_payout_cents
    stripe_connect_sales_data = user.stripe_connect_sales_data_for_duration(start_date:, end_date:)
    total_sales_data_for_payout = total_sales_data_for_payout.merge(stripe_connect_sales_data) { |_key, value1, value2| value1 + value2 }
    stripe_connect_payout_cents = user.stripe_connect_payout_net_cents(stripe_connect_sales_data)
    total_sales_data_for_payout.merge({ stripe_connect_payout_cents: })
  end

  def displayable_payout_period_range(previous_payment, payout_period_end_date)
    if previous_payment.present?
      activity_start_date = [previous_payment.payout_period_end_date + 1, Date.current].min
      if payout_period_end_date > Date.current
        "Activity since #{formatted_payout_date(activity_start_date)}"
      elsif payout_period_end_date == activity_start_date
        "Activity on #{formatted_payout_date(payout_period_end_date)}"
      else
        "Activity from #{formatted_payout_date([previous_payment.payout_period_end_date + 1, Date.current].min)} to #{formatted_payout_date(payout_period_end_date)}"
      end
    else
      if payout_period_end_date > Date.current
        "Activity up to now"
      else
        "Activity up to #{formatted_payout_date(payout_period_end_date)}"
      end
    end
  end

  def payout_method_details(user: nil, payment: nil)
    return {} if user.blank? && payment.blank?

    bank_account = payment.present? ? payment.bank_account : user.active_bank_account
    stripe_connect_account_id = nil
    merchant_account = nil

    if payment.present?
      merchant_account = payment.user.merchant_accounts.find_by(charge_processor_merchant_id: payment.stripe_connect_account_id)
      stripe_connect_account_id = payment.stripe_connect_account_id if merchant_account&.is_a_stripe_connect_account?
    else
      balances = user.unpaid_balances_up_to_date(current_payout_end_date(user))
      merchant_account, _, _ = StripePayoutProcessor.get_payout_details(user, balances)
      stripe_connect_account_id = merchant_account.charge_processor_merchant_id if merchant_account&.is_a_stripe_connect_account?
    end

    details = if stripe_connect_account_id
      { payout_method_type: "stripe_connect", stripe_connect_account_id: }
    elsif payment.blank? && bank_account&.third_party_account_number?
      # StripePayoutProcessor.is_user_payable skips this account, so the page must not announce a payout to it.
      { payout_method_type: "none" }
    elsif bank_account.present?
      bank_account.to_hash.merge(payout_method_type: "bank")
    else
      paypal_address = payment.present? ? payment.payment_address : user.paypal_payout_email
      if paypal_address.present?
        { payout_method_type: "paypal", paypal_address: }
      else
        # The PayPal lookup above also comes back empty for a connected account when PayPal is down.
        if payment.present? || user.has_payout_information? || user.stripe_connect_account.present?
          { payout_method_type: "legacy-na" }
        else
          { payout_method_type: "none" }
        end
      end
    end

    # For the upcoming payout there is no Payment record to read the currency
    # from yet, so we derive it from the destination itself: bank payouts go
    # out in the bank's local currency and Stripe Connect payouts in the
    # connected account's default currency, while PayPal payouts are always
    # sent in USD. The seller's selling currency (user.currency_type) is
    # unrelated to where the money lands, so it must not be used here — it
    # made the "Will be converted to X" notice disappear for sellers who
    # sell in USD but are paid out in another currency.
    if payment.blank?
      details[:payout_currency] = case details[:payout_method_type]
                                  when "bank" then bank_account.currency
                                  when "stripe_connect" then merchant_account&.currency || Currency::USD
                                  else Currency::USD
      end
    end

    details
  end
end
