# frozen_string_literal: true

class PayoutsPresenter
  include CurrencyHelper
  include PayoutsHelper
  include Pagy::Backend

  PAST_PAYMENTS_PER_PAGE = 3

  attr_reader :seller, :params

  def initialize(seller:, params: {})
    @seller = seller
    @params = params
  end

  def automatic_payout_hold(include_progress: false)
    if seller.payouts_paused_for_chargeback_rate?
      hold = {
        reason: "chargeback_rate",
        limit_percent: User::MAX_CHARGEBACK_RATE_ALLOWED_FOR_PAYOUTS,
        reserve_percent: seller.chargeback_rate_payout_reserve_available? ? User::CHARGEBACK_RATE_PAYOUT_RESERVE_PERCENT : nil,
      }
      hold[:progress] = chargeback_progress if include_progress
      hold
    elsif (failure = seller.repeated_failed_payouts_hold)
      hold = { reason: "failed_payout" }
      hold[:bank_update_received] = true if seller.bank_update_review_for(failure)
      hold
    end
  end

  # The notice that the rate is close to the limit, or over it while no hold is on yet: the check that starts
  # the hold runs when a dispute opens. Only sellers we have warned get it. The rate is a slow aggregate, and
  # nobody else's payouts page should wait for it.
  def chargeback_rate_warning
    return if !seller.account_active? || seller.payouts_paused_internally? || seller.has_stripe_account_connected?
    return unless seller.warned_about_chargeback_rate_since?(User::PAYOUT_CHARGEBACK_RATE_WINDOW.ago)

    progress = chargeback_progress
    return unless progress && progress[:volume].to_f >= User::CHARGEBACK_RATE_WARNING_THRESHOLD

    progress.merge(
      limit_percent: User::MAX_CHARGEBACK_RATE_ALLOWED_FOR_PAYOUTS,
      reserve_percent: User.chargeback_rate_hold_reserve_percent
    )
  end

  def past_payout_period_data
    past_payouts.map { payout_period_data(seller, _1) }
  end

  def next_payout_period_data
    period = payout_periods[:next_payout_period_data]&.merge(
      stripe_connect_routing_active: seller.has_stripe_account_connected?
    )
    return period unless period&.dig(:payout_reserve_percent) && period[:payout_cents].to_i.positive?

    # A cached amount can outlive the seller's eligibility or payout schedule.
    period[:payout_date_formatted] = "" unless reserve_payout_expected?(period)
    period
  end

  def processing_payout_periods_data
    payout_periods[:processing_payout_periods_data].map do |item|
      item.merge(stripe_connect_routing_active: seller.has_stripe_account_connected?)
    end
  end

  def instant_payout_data
    return nil unless seller.instant_payouts_supported?

    {
      # The fee rate charged on instant (and daily-scheduled) payouts. Sent to the
      # frontend so the fee shown to the creator is always the rate the Stripe
      # payout processor deducts, rather than a separately maintained constant.
      instant_payout_fee_percent: StripePayoutProcessor::INSTANT_PAYOUT_FEE_PERCENT,
      payout_frequency: seller.payout_frequency,
      standard_payout_frequency: seller.standard_payout_frequency,
      payable_amount_cents: seller.instantly_payable_unpaid_balance_cents,
      unpaid_amount_cents: seller.instant_payout_unsettled_balance_cents,
      payable_balances: seller.instantly_payable_unpaid_balances.sort_by(&:date).reverse.map do |balance|
        {
          id: balance.external_id,
          date: balance.date,
          amount_cents: balance.holding_amount_cents,
        }
      end,
      bank_account_type: seller.active_bank_account.bank_account_type,
      bank_name: seller.active_bank_account.bank_name,
      routing_number: seller.active_bank_account.routing_number,
      account_number: seller.active_bank_account.account_number_visual,
    }
  end

  def early_payout_data
    quote = EarlyPayoutsService.new(seller).quote
    return nil if quote.nil?

    paid_to_bank = quote.processor_type == PayoutProcessorType::STRIPE
    {
      amount_cents: quote.amount_cents,
      fee_cents: quote.fee_cents,
      received_cents: quote.received_cents,
      fee_percent: EarlyPayoutsService::FEE_PERCENT,
      minimum_fee_cents: paid_to_bank ? EarlyPayoutsService::MINIMUM_BANK_FEE_CENTS : nil,
      payout_currency: paid_to_bank ? seller.active_bank_account.currency : Currency::USD,
    }
  end

  def pagination_data
    PagyPresenter.new(pagination).props
  end

  private
    def reserve_payout_expected?(period)
      return false unless seller.chargeback_rate_payout_reserve_active?

      # A Connect-only address needs a network request. A cached address cannot confirm the destination.
      case period[:payout_method_type]
      when "paypal"
        return false if seller.payment_address.blank? || seller.payment_address != period[:paypal_address]
        processor = PayoutProcessorType::PAYPAL
      when "bank"
        bank = seller.active_bank_account
        return false unless bank && bank.currency == period[:payout_currency]
        details = bank.to_hash
        return false unless period[:bank_name] == details[:bank_name] && details.all? { |key, value| period[key] == value }

        processor = PayoutProcessorType::STRIPE
      else
        return false
      end

      date = seller.next_payout_date
      return false unless date && period[:payout_date_formatted] == formatted_payout_date(date)

      Payouts.reserve_payout_matches?(seller, current_payout_end_date(seller), processor, period[:payout_cents])
    end

    # Use the release job's window and rounded volume, never the lifetime
    # percentage or the share of orders. Keep the page usable on a slow query.
    def chargeback_progress
      volume = WithMaxExecutionTime.timeout_queries(seconds: 1) { seller.lost_chargebacks_for_payout_gate[:volume] }
      { volume: volume == "NA" ? nil : volume, window_days: User::PAYOUT_CHARGEBACK_RATE_WINDOW.in_days.to_i }
    rescue WithMaxExecutionTime::QueryTimeoutError
      nil
    end

    def payout_periods
      @payout_periods ||= UserBalanceStatsService.new(user: seller).fetch_payout_periods
    end

    def pagination
      paginated_payouts.first
    end

    def past_payouts
      paginated_payouts.last
    end

    def paginated_payouts
      @paginated_payouts ||= begin
        payouts = seller.payments
          .completed
          .displayable
          .order(created_at: :desc)

        page_num = validated_page_num(payouts.count)
        pagy(payouts, page: page_num, limit: PAST_PAYMENTS_PER_PAGE)
      end
    end

    def validated_page_num(payouts_count)
      total_pages = (payouts_count / PAST_PAYMENTS_PER_PAGE.to_f).ceil
      page_num = scalar_page_number(params[:page])

      # No payouts at all means Pagy has one empty page, so any page above 1
      # overflows it. The remaining branches only run when total_pages >= 1.
      return 1 if total_pages.zero?

      page_num.clamp(1, total_pages)
    end

    # The page arrives from the query string; a nested or repeated param
    # (`?page[]=2`, `?page[a]=2`) is an Array or ActionController::Parameters,
    # where `.to_i` raises. Only a scalar carries a page number.
    def scalar_page_number(value)
      value.is_a?(String) || value.is_a?(Integer) ? value.to_i : 0
    end
end
