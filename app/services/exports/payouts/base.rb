# frozen_string_literal: true

class Exports::Payouts::Base
  PAYPAL_PAYOUTS_HEADING = "PayPal Payouts"
  STRIPE_CONNECT_PAYOUTS_HEADING = "Stripe Connect Payouts"

  def initialize(payment)
    @payment = payment
    @running_total = 0
  end

  # Rows that belong to PayPal / Stripe Connect activity. Sales made through those
  # processors are paid out to the creator by the processor directly, not through this
  # Gumroad payout, so exports can group them and show that they net out to zero here.
  # These are implementation detail shared with subclasses (protected, not public), and
  # they only contain meaningful data after #payout_data has run.
  protected
    def paypal_rows
      @paypal_rows ||= []
    end

    def stripe_connect_rows
      @stripe_connect_rows ||= []
    end

  private
    def payout_data
      payout = @payment
      @running_total = 0
      @paypal_rows = []
      @stripe_connect_rows = []
      data = []

      payout.balances.find_each do |bal|
        fully_refunded_affiliate_fee_cents = 0

        bal.successful_sales.joins(:link).find_each do |purchase|
          data << summarize_sale(purchase)
        end

        bal.chargedback_sales.joins(:link).find_each do |purchase|
          data << summarize_chargeback(purchase)
        end

        bal.refunded_sales.joins(:link).find_each do |purchase|
          # Reversed failed refunds are excluded here and rendered below as an explicit
          # debit + reversal row pair, so the export explains both movements instead of
          # showing a refund that (financially) no longer happened.
          balance_transactions_related_to_purchase_refunds = bal.balance_transactions.joins(:refund).where("balance_transactions.refund_id in (?)", purchase.refunds.effective.pluck(:id))

          if balance_transactions_related_to_purchase_refunds.size == 0 && purchase.refunds.effective.size == 1
            # Refunds made a while ago don't seem to have a balance_transaction associated with them.
            # If that's the case, and if there is only one refund in the full amount, we can format that refund properly
            # even with the missing balance transaction.
            refund = purchase.refunds.effective.first
            if refund.total_transaction_cents == purchase.total_transaction_cents
              data << summarize_full_refund(refund, purchase)
              fully_refunded_affiliate_fee_cents += purchase.affiliate_credit_cents
            end
          else
            balance_transactions_related_to_purchase_refunds.find_each do |btxn|
              # This should always be in USD cents.
              gross_amount = -btxn.refund.amount_cents / 100.0

              if gross_amount == -purchase.price_dollars
                data << summarize_full_refund(btxn.refund, purchase)
                fully_refunded_affiliate_fee_cents += purchase.affiliate_credit_cents
              else
                data << summarize_partial_refund(btxn, purchase)
              end
            end
          end
        end

        # A refund that FAILED after acceptance (buyer's bank returned the money) and
        # was auto-reversed appears in the ledger as its original debit rows plus
        # equal-and-opposite offsets, all linked to the same refund. Render each
        # movement as its own labeled row (netting to zero across the pair) instead
        # of letting the debit masquerade as a live refund with no explanation for
        # the offsetting credit.
        bal.balance_transactions.joins(:refund).merge(Refund.reversed_failures).find_each do |btxn|
          data << summarize_failed_refund_transaction(btxn)
        end

        bal.balance_transactions.refund_fee_write_offs.find_each do |btxn|
          amount = btxn.issued_amount_net_cents / 100.0
          @running_total += btxn.issued_amount_net_cents
          data << ["Refund fee written off", btxn.created_at.to_date.to_s, btxn.credit.fee_retention_refund.purchase.external_id,
                   "", "", "", "", "", "", -amount, amount]
        end

        affiliate_credit_cents = calculate_affiliate_for_balance(bal, fully_refunded_affiliate_fee_cents:)

        if affiliate_credit_cents != 0
          data << summarize_affiliate_credit(bal, affiliate_credit_cents)
        end

        Credit.where(balance: bal).find_each do |credit|
          # Fee-retention debits are normally folded into the refund rows' fee columns
          # (via retained_fee_cents), so the negative credit row is skipped to avoid
          # double-counting. When the refund FAILED and was reversed, its refund rows
          # are excluded above — show the retention debit and its give-back explicitly
          # instead, so the pair is visible and nets to zero.
          retention_refund = credit.fee_retention_refund
          reversed_failure = retention_refund.present? &&
            retention_refund.terminally_failed? &&
            retention_refund.balance_reversed_on_failure.present?
          next if retention_refund.present? && credit.amount_cents <= 0 && !reversed_failure

          credit_type = if reversed_failure
            credit.failed_refund_id.present? ? "Failed Refund Fee Returned" : "Failed Refund Fee Retained"
          else
            "Credit"
          end
          amount = (credit.amount_cents / 100.0).round(2)
          @running_total += credit.amount_cents
          data << [
            credit_type,
            bal.date.to_s,
            retention_refund.present? ? retention_refund.purchase.external_id.to_s : credit.chargebacked_purchase&.external_id.to_s,
            "",
            "",
            "",
            "",
            "",
            amount,
            "",
            amount,
          ]
        end
      end

      data = merge_paypal_sales_data(data)
      data = merge_stripe_connect_sales_data(data)

      # The fee is in the payout's currency, so it only belongs in the USD columns for USD payouts.
      if payout.currency == Currency::USD && payout.gumroad_fee_cents.present?
        data << [
          "Payout Fee",
          payout.payout_period_end_date.to_s,
          "",
          "",
          "",
          "",
          "",
          "",
          "",
          (payout.gumroad_fee_cents / 100.0).round(2),
          -(payout.gumroad_fee_cents / 100.0).round(2),
        ]
        @running_total -= payout.gumroad_fee_cents
      end

      # Sort by date, keeping the original insertion order for rows that share a date.
      # Ruby's sort is not stable, so sorting on the date alone can shuffle same-day
      # rows (for example a sale and a credit) whenever the row count changes, which
      # makes the export's ordering depend on unrelated rows. Using the index as a
      # tiebreaker keeps same-day ordering deterministic.
      data = data.sort_by.with_index { |row, index| [row.second, index] }

      # Balances are always USD, so reconcile against their sum instead of payout.amount_cents, which is in
      # the payout currency. A mismatch is shown as an adjustment so the "net total" column adds up,
      # and it marks the payout for review.
      expected_cents = payout.balances.sum(:amount_cents)
      expected_cents -= payout.gumroad_fee_cents.to_i if payout.currency == Currency::USD

      if expected_cents != @running_total
        adjustment_cents = expected_cents - @running_total
        adjustment = adjustment_cents / 100.0

        data << [
          "Technical Adjustment",
          payout.payout_period_end_date.to_s,
          "",
          "",
          "",
          "",
          "",
          "",
          "",
          "",
          adjustment,
        ]
      end
      data
    end

    def merge_paypal_sales_data(data)
      payout = @payment
      user = payout.user
      previous_payout = payout.user.payments.completed.where("created_at < ?", payout.created_at).order(:payout_period_end_date).last
      payout_start_date = previous_payout&.payout_period_end_date.try(:next)
      payout_start_date ||= PayoutsHelper::OLDEST_DISPLAYABLE_PAYOUT_PERIOD_END_DATE.to_date
      payout_end_date = payout.payout_period_end_date || Date.today.to_date

      user.paypal_sales_in_duration(start_date: payout_start_date, end_date: payout_end_date).joins(:link).find_each do |purchase|
        row = summarize_sale(purchase)
        paypal_rows << row
        data << row
      end

      user.paypal_sales_chargebacked_in_duration(start_date: payout_start_date, end_date: payout_end_date).joins(:link).find_each do |purchase|
        row = summarize_chargeback(purchase)
        paypal_rows << row
        data << row
      end

      user.paypal_refunds_in_duration(start_date: payout_start_date, end_date: payout_end_date).find_each do |refund|
        row = summarize_paypal_refund(refund)
        paypal_rows << row
        data << row
      end

      paypal_affiliate_fee_dates(user, payout_start_date, payout_end_date).each do |date|
        affiliate_fees_entry = summarize_paypal_affiliate_fee(user, date)
        if affiliate_fees_entry.last != 0
          paypal_rows << affiliate_fees_entry
          data << affiliate_fees_entry
        end
      end

      paypal_sales_data = user.paypal_sales_data_for_duration(start_date: payout_start_date, end_date: payout_end_date)
      paypal_payout_amount = user.paypal_payout_net_cents(paypal_sales_data)

      if paypal_payout_amount != 0
        row = summarize_paypal_payout(paypal_payout_amount, payout_end_date)
        paypal_rows << row
        data << row
      end

      data
    end

    def merge_stripe_connect_sales_data(data)
      payout = @payment
      user = payout.user
      previous_payout = payout.user.payments.completed.where("created_at < ?", payout.created_at).order(:payout_period_end_date).last
      payout_start_date = previous_payout&.payout_period_end_date.try(:next)
      payout_start_date ||= PayoutsHelper::OLDEST_DISPLAYABLE_PAYOUT_PERIOD_END_DATE.to_date
      payout_end_date = payout.payout_period_end_date || Date.today.to_date

      user.stripe_connect_sales_in_duration(start_date: payout_start_date, end_date: payout_end_date).joins(:link).find_each do |purchase|
        row = summarize_sale(purchase)
        stripe_connect_rows << row
        data << row
      end

      user.stripe_connect_sales_chargebacked_in_duration(start_date: payout_start_date, end_date: payout_end_date).joins(:link).find_each do |purchase|
        row = summarize_chargeback(purchase)
        stripe_connect_rows << row
        data << row
      end

      user.stripe_connect_refunds_in_duration(start_date: payout_start_date, end_date: payout_end_date).find_each do |refund|
        row = summarize_stripe_connect_refund(refund)
        stripe_connect_rows << row
        data << row
      end

      stripe_connect_affiliate_fee_dates(user, payout_start_date, payout_end_date).each do |date|
        affiliate_fees_entry = summarize_stripe_connect_affiliate_fee(user, date)
        if affiliate_fees_entry.last != 0
          stripe_connect_rows << affiliate_fees_entry
          data << affiliate_fees_entry
        end
      end

      stripe_connect_sales_data = user.stripe_connect_sales_data_for_duration(start_date: payout_start_date, end_date: payout_end_date)
      stripe_connect_payout_amount = user.stripe_connect_payout_net_cents(stripe_connect_sales_data)

      if stripe_connect_payout_amount != 0
        row = summarize_stripe_connect_payout(stripe_connect_payout_amount, payout_end_date)
        stripe_connect_rows << row
        data << row
      end

      data
    end

    def summarize_sale(purchase)
      @running_total += purchase.payment_cents
      [
        "Sale",
        purchase.succeeded_at.to_date.to_s,
        purchase.external_id,
        purchase.link.name,
        purchase.full_name,
        purchase.purchaser_email_or_email,
        purchase.tax_dollars,
        purchase.shipping_dollars,
        purchase.price_dollars,
        purchase.fee_dollars,
        purchase.net_total,
      ]
    end

    def summarize_chargeback(purchase)
      @running_total += -purchase.payment_cents
      [
        "Chargeback",
        purchase.chargeback_date.to_date.to_s,
        purchase.external_id,
        purchase.link.name,
        purchase.full_name,
        purchase.purchaser_email_or_email,
        -purchase.tax_dollars,
        -purchase.shipping_dollars,
        -purchase.price_dollars,
        -purchase.fee_dollars,
        -purchase.net_total,
      ]
    end

    def summarize_full_refund(refund, purchase)
      @running_total += purchase.is_refund_chargeback_fee_waived? ? -purchase.payment_cents : -purchase.payment_cents - refund.retained_fee_cents.to_i
      [
        "Full Refund",
        refund.created_at.to_date.to_s,
        purchase.external_id,
        purchase.link.name,
        purchase.full_name,
        purchase.purchaser_email_or_email,
        -purchase.tax_dollars,
        -purchase.shipping_dollars,
        -purchase.price_dollars,
        purchase.is_refund_chargeback_fee_waived? ? -purchase.fee_dollars : -purchase.fee_dollars + (refund.retained_fee_cents.to_i / 100.0).round(2),
        purchase.is_refund_chargeback_fee_waived? ? -purchase.net_total : -purchase.net_total - (refund.retained_fee_cents.to_i / 100.0).round(2),
      ]
    end

    def summarize_partial_refund(btxn, purchase)
      # These should always be in USD cents.
      gross_amount = -btxn.refund.amount_cents / 100.0
      net_amount = btxn.issued_amount_net_cents / 100.0
      gumroad_fee_amount = -btxn.refund.fee_cents / 100.0

      @running_total += btxn.issued_amount_net_cents

      unless purchase.is_refund_chargeback_fee_waived?
        gumroad_fee_amount += btxn.refund.retained_fee_cents.to_i / 100.0
        net_amount -= btxn.refund.retained_fee_cents.to_i / 100.0
        @running_total -= btxn.refund.retained_fee_cents.to_i
      end

      [
        "Partial Refund",
        btxn.refund.created_at.to_date.to_s,
        purchase.external_id,
        purchase.link.name,
        purchase.full_name,
        purchase.purchaser_email_or_email,
        -(btxn.refund.creator_tax_cents / 100.0).round(2),
        -0.0, # A refund does not record its shipping apart: it is in the amount below.
        gross_amount.round(2),
        gumroad_fee_amount.round(2),
        net_amount.round(2),
      ]
    end

    # A balance transaction for a refund that failed after acceptance and was
    # auto-reversed. The original debit and its offsetting credit both link to the
    # same refund; label each by its sign so the export shows the refund attempt and
    # its reversal as an explicit pair that nets to zero. Amounts come from the
    # transaction itself (not the refund) so partial refunds and affiliate rows fall
    # out correctly.
    def summarize_failed_refund_transaction(btxn)
      purchase = btxn.refund.purchase
      net_amount = btxn.issued_amount_net_cents / 100.0
      @running_total += btxn.issued_amount_net_cents

      [
        btxn.issued_amount_net_cents.negative? ? "Failed Refund" : "Failed Refund Reversal",
        btxn.created_at.to_date.to_s,
        purchase.external_id,
        purchase.link.name,
        purchase.full_name,
        purchase.purchaser_email_or_email,
        "",
        "",
        (btxn.issued_amount_gross_cents / 100.0).round(2),
        ((btxn.issued_amount_gross_cents - btxn.issued_amount_net_cents) / 100.0).round(2),
        net_amount.round(2),
      ]
    end

    def summarize_paypal_refund(refund)
      @running_total -= refund.amount_cents - refund.fee_cents

      [
        "PayPal Refund",
        refund.created_at.to_date.to_s,
        refund.purchase.external_id,
        refund.purchase.link.name,
        refund.purchase.full_name,
        refund.purchase.purchaser_email_or_email,
        -(refund.creator_tax_cents / 100.0).round(2),
        -0.0, # A refund does not record its shipping apart: it is in the amount below.
        -(refund.amount_cents / 100.0).round(2),
        (refund.fee_cents / 100.0).round(2),
        -(refund.amount_cents / 100.0).round(2) + (refund.fee_cents / 100.0).round(2),
      ]
    end

    def summarize_stripe_connect_refund(refund)
      @running_total -= refund.amount_cents - refund.fee_cents

      [
        "Stripe Connect Refund",
        refund.created_at.to_date.to_s,
        refund.purchase.external_id,
        refund.purchase.link.name,
        refund.purchase.full_name,
        refund.purchase.purchaser_email_or_email,
        -(refund.creator_tax_cents / 100.0).round(2),
        -0.0, # A refund does not record its shipping apart: it is in the amount below.
        -(refund.amount_cents / 100.0).round(2),
        (refund.fee_cents / 100.0).round(2),
        -(refund.amount_cents / 100.0).round(2) + (refund.fee_cents / 100.0).round(2),
      ]
    end

    def summarize_affiliate_credit(bal, amount)
      @running_total += amount
      [
        "Affiliate Credit",
        bal.date.to_s,
        "",
        "",
        "",
        "",
        "",
        "",
        (amount / 100.0),
        "",
        (amount / 100.0),
      ]
    end

    # A day with no sale, refund or chargeback sums to zero on all three terms, so the
    # `!= 0` guard below already drops it. Ask for the days that can matter instead of
    # walking the calendar: with no earlier completed payout the window floors at
    # OLDEST_DISPLAYABLE_PAYOUT_PERIOD_END_DATE, which is thousands of days of empty aggregates.
    def paypal_affiliate_fee_dates(user, start_date, end_date)
      candidate_dates(
        [user.paypal_sales_in_duration(start_date:, end_date:), "purchases.succeeded_at"],
        [user.paypal_refunds_in_duration(start_date:, end_date:), "refunds.created_at"],
        [user.paypal_sales_chargebacked_in_duration(start_date:, end_date:), "purchases.chargeback_date"],
      )
    end

    def stripe_connect_affiliate_fee_dates(user, start_date, end_date)
      candidate_dates(
        [user.stripe_connect_sales_in_duration(start_date:, end_date:), "purchases.succeeded_at"],
        [user.stripe_connect_refunds_in_duration(start_date:, end_date:), "refunds.created_at"],
        [user.stripe_connect_sales_chargebacked_in_duration(start_date:, end_date:), "purchases.chargeback_date"],
      )
    end

    # Timestamps are stored and compared in UTC (Time.zone and ActiveRecord.default_timezone
    # are both UTC), so DATE() lands on the same calendar day the scopes bound with
    # beginning_of_day / end_of_day.
    def candidate_dates(*scopes_with_columns)
      scopes_with_columns.flat_map do |scope, column|
        scope.distinct.pluck(Arel.sql("DATE(#{column})"))
      end.compact.map { _1.is_a?(Date) ? _1 : Date.parse(_1.to_s) }.uniq.sort
    end

    def summarize_paypal_affiliate_fee(user, date)
      amount = user.paypal_affiliate_fee_cents_for_duration(start_date: date, end_date: date)
      @running_total -= amount
      [
        "PayPal Connect Affiliate Fees",
        date.to_s,
        "",
        "",
        "",
        "",
        "",
        "",
        -(amount / 100.0),
        "",
        -(amount / 100.0),
      ]
    end

    def summarize_stripe_connect_affiliate_fee(user, date)
      amount = user.stripe_connect_affiliate_fee_cents_for_duration(start_date: date, end_date: date)
      @running_total -= amount
      [
        "Stripe Connect Affiliate Fees",
        date.to_s,
        "",
        "",
        "",
        "",
        "",
        "",
        -(amount / 100.0),
        "",
        -(amount / 100.0),
      ]
    end

    def summarize_paypal_payout(amount, date)
      @running_total -= amount
      [
        PAYPAL_PAYOUTS_HEADING,
        date.to_s,
        "",
        "",
        "",
        "",
        "",
        "",
        -(amount / 100.0),
        "",
        -(amount / 100.0),
      ]
    end

    def summarize_stripe_connect_payout(amount, date)
      @running_total -= amount
      [
        STRIPE_CONNECT_PAYOUTS_HEADING,
        date.to_s,
        "",
        "",
        "",
        "",
        "",
        "",
        -(amount / 100.0),
        "",
        -(amount / 100.0),
      ]
    end

    # Affiliate credits for a balance consist of:
    # - sum of affiliate credits accurred for this balance
    # - minus affiliate credits clawed back in this balance, each debit counted in the balance it landed in
    #   (the positive credit itself for the purchase most likely has happened in a different, previous balance)
    def calculate_affiliate_for_balance(bal, fully_refunded_affiliate_fee_cents:)
      affiliate_credit_cents_for_balance = AffiliateCredit
                                               .where(affiliate_credit_success_balance_id: bal.id)
                                               .sum("amount_cents")
      affiliate_fee_cents_for_balance = Purchase
                                            .where(purchase_success_balance_id: bal.id)
                                            .sum("affiliate_credit_cents")

      partially_clawed_back_affiliate_credit_cents_for_balance = AffiliatePartialRefund
                                                                     .where(balance_id: bal.id)
                                                                     .sum("amount_cents")

      chargeback_affiliate_fee_cents_for_balance = Purchase
                                                       .where(purchase_chargeback_balance_id: bal.id)
                                                       .sum("affiliate_credit_cents")

      total_affiliate_credit_cents = affiliate_credit_cents_for_balance - partially_clawed_back_affiliate_credit_cents_for_balance - wholly_clawed_back_affiliate_credit_cents_for_balance(bal)
      total_affiliate_fee_cents = affiliate_fee_cents_for_balance - fully_refunded_affiliate_fee_cents - chargeback_affiliate_fee_cents_for_balance

      (total_affiliate_credit_cents - total_affiliate_fee_cents)
    end

    def wholly_clawed_back_affiliate_credit_cents_for_balance(bal)
      credits = AffiliateCredit
                  .where(affiliate_credit_refund_balance_id: bal.id)
                  .or(AffiliateCredit.where(affiliate_credit_chargeback_balance_id: bal.id))
                  .pluck(:id, :purchase_id, :amount_cents, :affiliate_credit_refund_balance_id, :affiliate_credit_chargeback_balance_id)
      return 0 if credits.empty?

      partial_counts = AffiliatePartialRefund.where(balance_id: bal.id, affiliate_credit_id: credits.map(&:first))
                                             .group(:affiliate_credit_id)
                                             .count
      refund_debit_counts = bal.balance_transactions.joins(:refund).merge(Refund.effective)
                               .where(refunds: { purchase_id: credits.map(&:second) })
                               .where("balance_transactions.issued_amount_gross_cents < 0")
                               .group("refunds.purchase_id")
                               .count

      credits.sum do |id, purchase_id, amount_cents, refund_balance_id, chargeback_balance_id|
        partial_count = partial_counts[id].to_i
        whole_count = if partial_count.zero?
          [refund_balance_id, chargeback_balance_id].count(bal.id)
        else
          # Purchase#seller_balance_update_eligible? allows one live chargeback debit per purchase, so the
          # pointer stands for it. It also covers charge-level disputes, which have no purchase_id.
          debit_count = refund_debit_counts[purchase_id].to_i + (chargeback_balance_id == bal.id ? 1 : 0)
          [debit_count - partial_count, 0].max
        end
        amount_cents * whole_count
      end
    end
end
