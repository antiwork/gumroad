# frozen_string_literal: true

# Sends one Payment as several Stripe bank payouts after Stripe refused the full amount as above its
# per-payout maximum.
#
# The balances and the internal transfer belong to the one Payment, so once any part may exist at
# Stripe the Payment must never be failed, cancelled or returned as a whole unless every part ended
# that way: doing so puts the balances back to `unpaid` and pays the delivered parts a second time.
# A partial result stays as it is and is reconciled by hand.
module StripeSplitPayout
  extend CurrencyHelper

  FEATURE = :split_over_maximum_stripe_payouts
  MAX_PARTS = 10

  # The ceiling differs by destination account and over time, so it is only ever read from the refusal.
  # Anything that does not match exactly leaves the payout to fail as before.
  MAXIMUM_MESSAGE = /\AAmount must be no more than [^\d\s-]{0,5}\s?((?:\d{1,3}(?:,\d{2,3})+|\d+)(?:\.\d{1,2})?)(?:\s[a-z]{3})?\.?\z/i

  # Stripe's answers that mean the request created nothing.
  REFUSALS = [Stripe::InvalidRequestError, Stripe::RateLimitError].freeze

  UNFINISHED_STATES = %w[sending unsent].freeze

  # The part amounts to send instead of `amount`, or nil when this refusal cannot be split.
  def self.part_amounts(payment, amount, error)
    return unless Feature.active?(FEATURE, payment.user)
    return if payment.payout_type == Payouts::PAYOUT_TYPE_INSTANT

    maximum = error.message.to_s[MAXIMUM_MESSAGE, 1]
    return if maximum.nil?

    currency = payment.currency.to_s.downcase
    multiplier = StripeChargeProcessor::ZERO_DECIMAL_CURRENCIES.include?(currency) ? 1 : subunit_to_unit(currency)
    maximum = (BigDecimal(maximum.delete(",")) * multiplier).to_i
    # HUF and TWD payouts must be whole units, three-decimal currencies end in 0.
    step = if [Currency::HUF, Currency::TWD].include?(currency)
      100
    else
      multiplier == 1000 ? 10 : 1
    end
    units, max_units = amount / step, maximum / step
    return if max_units <= 0 || units <= max_units || amount % step != 0

    count = units.fdiv(max_units).ceil
    return if count > MAX_PARTS

    # Equal parts, so there is never a remainder too small for Stripe to accept.
    base, extra = units.divmod(count)
    Array.new(count) { |index| (base + (index < extra ? 1 : 0)) * step }
  end

  # Returns an array of errors. Raises only when the first part was refused, which leaves nothing at
  # Stripe and so takes the ordinary failure path.
  def self.send_parts(payment, params, amounts)
    payment.was_created_in_split_mode = true
    payment.split_payments_info = amounts.map { { "amount_cents" => _1, "stripe_payout_id" => nil, "state" => "unsent" } }
    payment.save!

    amounts.each_with_index do |amount, index|
      # Saved before the request: a process that dies mid-request leaves "sending", never "unsent".
      update_part(payment, index, "state" => "sending")
      stripe_payout = Stripe::Payout.create(params.merge(amount:), { stripe_account: payment.stripe_connect_account_id })
      StripePayoutProcessor.record_bank_payout(payment, stripe_payout) if index == 0
      update_part(payment, index, "state" => "sent", "stripe_payout_id" => stripe_payout.id)
    rescue => error
      refused = REFUSALS.any? { error.is_a?(_1) }
      if index == 0 && refused
        payment.was_created_in_split_mode = false
        payment.split_payments_info = nil
        raise
      end

      parts = payment.split_payments_info.map(&:dup)
      parts[index]["state"] = "not_sent" if refused
      parts.drop(index + 1).each { _1["state"] = "not_sent" }
      payment.split_payments_info = parts
      payment.error_message = "Split payout stopped at part #{index + 1} of #{amounts.size}: #{error.class}: #{error.message}".truncate(1000)
      payment.save!
      alert(payment, payment.error_message)
      return [error.message]
    end
    []
  end

  # Moves the Payment only when every part ended the same way. Returns a message when a person has to
  # reconcile it, and nil otherwise.
  def self.settle(payment)
    payment.reload
    return if payment.state == "cancelled"

    parts = payment.split_payments_info
    payouts = parts.map do |part|
      next if part["stripe_payout_id"].blank?

      Stripe::Payout.retrieve(part["stripe_payout_id"], { stripe_account: payment.stripe_connect_account_id })
    end
    # A sent part with no terminal status yet (pending, in_transit) keeps the Payment waiting.
    statuses = parts.zip(payouts).map { |part, payout| payout ? payout["status"] : part["state"] }

    if statuses.all?("paid")
      StripePayoutProcessor.handle_stripe_event_payout_paid(payment, payouts.last)
    elsif statuses.all? { _1.in?(%w[failed canceled not_sent]) }
      failed_payout = payouts.compact.find { _1["status"] == "failed" }
      if failed_payout
        StripePayoutProcessor.handle_stripe_event_payout_failed(payment, stripe_payouts: payouts.compact, failure_reason: failed_payout["failure_code"].presence)
      elsif payment.processing?
        StripePayoutProcessor.handle_stripe_event_payout_cancelled(payment, stripe_payouts: payouts.compact)
      else
        return attention_message(payment, statuses)
      end
    elsif statuses.any? { _1.in?(%w[failed canceled not_sent] + UNFINISHED_STATES) }
      return attention_message(payment, statuses)
    end
    nil
  end

  # `reversal` is the reversing payout, when the event is about one. Its id and the event type are in
  # the message because a reversal can itself fail, and each part can be reversed on its own.
  def self.handle_stripe_event(payment, event_type, reversal: nil)
    message = if reversal
      "Split payout #{payment.id}: Stripe sent #{event_type} for #{reversal["id"]}, the reversal of part " \
        "#{reversal["original_payout"]}. Reconcile it by hand."
    else
      settle(payment)
    end
    alert(payment, message) if message
  end

  # The Payment a later part belongs to: only the first part's id is in `stripe_transfer_id`.
  def self.find_payment(stripe_payout, stripe_connect_account_id)
    metadata = stripe_payout["metadata"]
    external_id = metadata["payment"] if metadata
    return if external_id.blank?

    payment = Payment.processed_by(PayoutProcessorType::STRIPE).where(stripe_connect_account_id:).find_by_external_id(external_id)
    payment if payment&.was_created_in_split_mode?
  end

  def self.attention_message(payment, statuses)
    "Split payout #{payment.id} is incomplete (parts: #{statuses.join(', ')}). Reconcile it at Stripe by hand; " \
      "do not fail it or return its balances to unpaid while any part was delivered."
  end
  private_class_method :attention_message

  def self.alert(payment, message)
    payment.user.add_payout_note(content: "[PAYOUT][SPLIT] #{message}".truncate(1000), seller_visible: false,
                                 idempotency_key: "split-payout-#{payment.id}-#{Digest::SHA256.hexdigest(message)}")
    ErrorNotifier.notify(message, payment_id: payment.id, user_id: payment.user_id)
  end
  private_class_method :alert

  def self.update_part(payment, index, attributes)
    parts = payment.split_payments_info.map(&:dup)
    parts[index].merge!(attributes)
    payment.split_payments_info = parts
    payment.save!
  end
  private_class_method :update_part
end
