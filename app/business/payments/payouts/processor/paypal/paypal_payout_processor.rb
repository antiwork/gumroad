# frozen_string_literal: true

class PaypalPayoutProcessor
  # We would split up the payment into chunks of at most this size, only when necessary, in order to get around the MassPay API limitations.
  # See perform_payment_in_split_mode. This is a hack that should be replaced with a proper split payout mechanism that supports a single Balance being
  # split into separate Payments, since a single day's balance could be larger than the PayPal payout limit.
  MAX_SPLIT_PAYMENT_BY_CENTS = 20_000_00 # $20,000 since that's the maximum the MassPay API accepts as per PayPal support
  SPLIT_PAYMENT_TXN_ID = "split payment; see split_payments_info"
  SPLIT_PAYMENT_UNIQUE_ID_PREFIX = "SPLIT_"
  PAYPAL_API_PARAMS = {
    "USER" => PAYPAL_USER,
    "PWD" => PAYPAL_PASS,
    "SIGNATURE" => PAYPAL_SIGNATURE,
    "VERSION" => "90.0",
    "CURRENCYCODE" => "USD"
  }.freeze
  PAYOUT_RECIPIENTS_PER_JOB = 240 # Max recipients allowed in one API call is 250. Using 240 because I don't trust PayPal.
  PAYPAL_PAYOUT_FEE_PERCENT = 2
  PAYPAL_PAYOUT_FEE_EXEMPT_COUNTRY_CODES = [Compliance::Countries::BRA.alpha2, Compliance::Countries::IND.alpha2]
  # Safety valve against a stalled cursor, not a volume cap. The payout
  # account's two-week TransactionSearch can exceed 1,000 rows.
  TOPUP_SEARCH_PAGE_LIMIT = 100
  # MassPay error for a request that Gumroad's own PayPal balance cannot cover.
  INSUFFICIENT_FUNDS_ERROR_CODE = "10321"

  # Countries where a PayPal account registered there can RECEIVE a payout from us.
  # Ref: https://docs.paypal.ai/growth/payouts/reference/countries-supported-features
  #
  # Not the same question as "does PayPal operate there" — PayPal has a localised site for ~200
  # countries but only pays into accounts in these. Zambia is the case that taught us the
  # difference: PayPal is available, the account exists, and every payout to it comes back 3148.
  # PayPal's page codes China as C2; this list uses ISO alpha2, so it is CN.
  # Keep this list about RECEIVING only; sending/checkout support lives in
  # PaypalMerchantAccountManager::COUNTRY_CODES_NOT_SUPPORTED_BY_PCP.
  PAYOUT_RECEIVING_COUNTRY_CODES = %w[
    AD AE AR AT AU BE BG BH BM BR BS BW CA CH CL CN CO CR CY CZ DE DK DO EC EE ES
    FI FO FR GB GE GI GL GR GT HK HN HR HU ID IE IL IN IT JM JO JP KE KW KY KZ
    LI LS LT LU LV MA MC MD MT MU MX MY MZ NI NL NO NZ OM PA PE PH PL PT QA RE
    RO RS SA SE SG SI SK SM SN SV TR TW US UY VE VN ZA
  ].freeze

  # Public: Determines if it's possible for this processor to payout
  # the user by checking that the user has provided us with the
  # information we need to be able to payout with this processor.
  #
  # This payout processor can payout any user who has provided a PayPal address,
  # but will also opt to not payout users who have previous PayPal payouts that were incomplete
  # or if they've provided a bank account because it's possibe for users to have both
  # a payment address and a bank account and we prefer bank payouts.
  def self.is_user_payable(user, amount_payable_usd_cents, add_comment: false, from_admin: false, payout_type: Payouts::PAYOUT_TYPE_STANDARD)
    payout_date = Time.current.to_fs(:formatted_date_full_month)

    # Don't allow payout to PayPal if the user has given us a bank account.
    return false if user.active_bank_account

    # PayPal does not support instant payouts.
    return false if payout_type == Payouts::PAYOUT_TYPE_INSTANT

    # Don't allow payout to PayPal if the StripePayoutProcessor can handle it.
    return false if StripePayoutProcessor.is_user_payable(user, amount_payable_usd_cents)

    payout_email = user.paypal_payout_email

    # The "Payout via PayPal ... skipped" notes below are recorded for support only. The Payouts
    # page has always kept them out of its banner (it filtered them out by content), so they are
    # written with seller_visible: false to keep that behaviour now that visibility is explicit.

    # We emptied this on purpose, so the "no valid payment address" branch below would both describe
    # it wrongly and write a weekly note — and these sellers stay here indefinitely, so those rows
    # would bury the explanation out of the scanned window (see the comment further down).
    if payout_email.blank? && user.invalidated_paypal_payout_address.present?
      ensure_terminal_failure_explanation_visible(user) if add_comment
      return false
    end

    # User is payable on PayPal if they've provided an email address.
    if !EmailFormatValidator.valid?(payout_email)
      user.add_payout_note(content: "Payout via PayPal on #{payout_date} skipped because the account does not have a valid PayPal payment address", seller_visible: false) if add_comment
      return false
    end

    # Email address contains non-ascii characters
    unless payout_email.ascii_only?
      user.add_payout_note(content: "Payout via PayPal on #{payout_date} skipped because the PayPal payment address contains invalid characters", seller_visible: false) if add_comment
      return false
    end

    # User hasn't given us their compliance info.
    if user.alive_user_compliance_info.try(:legal_entity_name).blank? && !user.has_paypal_account_connected?
      user.add_payout_note(content: "Payout via PayPal on #{payout_date} skipped because the account does not have a valid name on record", seller_visible: false) if add_comment
      return false
    end

    # If a user's previous payment is still processing, don't allow for new payments.
    processing_payment_ids = user.payments.processing.ids
    if processing_payment_ids.any?
      user.add_payout_note(content: "Payout via PayPal on #{payout_date} skipped because there are already payouts (ID #{processing_payment_ids.join(', ')}) in processing", seller_visible: false) if add_comment
      return false
    end

    # Stop re-sending a payout PayPal has permanently refused for this address.
    #
    # A retry-blocking rejection (see Payment::FailureReason::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS)
    # is a fact about the destination PayPal account that the seller cannot change from inside it:
    # the country on that account's address cannot receive PayPal payments at all. Every weekly
    # batch that re-attempted it got the same rejection back. Rejections the seller CAN repair in
    # place are deliberately still retried — they get the same explanation, just not the block.
    # Sellers sat through dozens of identical failures with their balance frozen
    # and nothing but a generic "payouts were paused" note to go on (gumroad-private#1478).
    #
    # Deliberately no note is written here. The failure that ended the retries already recorded a
    # seller-facing note naming PayPal and the fix, and a weekly internal note would add another
    # row to the hundreds of automated comments these accounts already carry without telling the
    # seller anything new. Sellers who were already stuck before this check existed have no such
    # failure to have written one, so Onetime::ResolveTerminalPaypalPayoutFailures backfilled the
    # note for them.
    #
    # Staying silent is not on its own enough to keep that explanation in front of the seller: the
    # Payouts banner shows the newest note the seller may see, and a held account also gets a
    # weekly "payouts were paused" note from Payouts.is_user_payable. That note is suppressed from
    # the seller's view while the explanation is the newest one they can see, which is what keeps
    # the explanation from being buried.
    #
    # Three things lift the block on their own, so this is not a dead end: adding a bank account
    # (handled at the top of this method, and the fix we point sellers at), switching to a
    # different PayPal address (the check is keyed on the address, so a new one has no terminal
    # failure against it), and a support-issued payout from admin, which is how we pay someone
    # whose PayPal account has genuinely been fixed in place.
    if !from_admin && terminal_failure_for_payout_email?(user, payout_email)
      # Re-explain if the seller can no longer see the explanation.
      #
      # Silence assumes the note written by the failing payout is still on their Payouts page, and
      # for most sellers it is. But a note written for a different, true blocker can legitimately
      # take its place — "the account is under review", say, which Payouts.is_user_payable writes
      # seller-visible every week for a flagged account — and once that blocker clears, this path
      # is reached and says nothing, leaving the seller looking at a note about a review that is
      # over with no idea their PayPal account is what is holding the money now. Same for a seller
      # who was suspended when the one-time backfill ran and has since been reinstated: they never
      # had an explanation at all.
      #
      # So the explanation is restored, not repeated: nothing is written while one is already the
      # newest note they can see, which is the ordinary case and keeps this off the weekly-note
      # treadmill these accounts are already buried under.
      ensure_terminal_failure_explanation_visible(user) if add_comment

      return false
    end

    true
  end

  # Whether PayPal has already refused a payout to this address for this seller with one of
  # `reasons`. Scoped to failures since the seller's last completed payout to the same address, so
  # an account that was paid successfully after the rejection is not held back by the old row.
  #
  # The caller chooses the code set because the two questions differ. Refusing to retry is asked
  # about RETRY_BLOCKING_PAYPAL_FAILURE_REASONS only, since that is the claim needing proof the
  # seller cannot repair the account. Everything to do with EXPLAINING the block — the note, the
  # email, and not also pausing the account on top of it — is asked about the wider
  # EXPLAINED_PAYPAL_FAILURE_REASONS, because a seller we still retry deserves the explanation just
  # as much as one we have given up on.
  def self.terminal_failure_for_payout_email?(user, payout_email, reasons: Payment::FailureReason::TERMINAL_PAYPAL_FAILURE_REASONS)
    payouts_to_address = user.payments.where(processor: PayoutProcessorType::PAYPAL, payment_address: payout_email)
    terminal_failures = payouts_to_address.where(
      state: Payment::FAILED,
      failure_reason: reasons
    )
    # Check for a rejection before looking up the last completed payout. Almost every seller in the
    # weekly payout walk has never had one, and this method runs for each of them — the walk has
    # twice been slow enough to cause problems (gumroad-private#1021, #1284), so the second query
    # only runs for the rare seller who actually has a rejection on record.
    return false unless terminal_failures.exists?

    last_completed_at = payouts_to_address.completed.maximum(:created_at)
    return true if last_completed_at.nil?

    terminal_failures.where("created_at > ?", last_completed_at).exists?
  end

  # Whether this seller's payouts are stopped right now by a permanent PayPal refusal.
  #
  # The same question as the block above, asked about the seller rather than one address, for
  # callers outside the PayPal payout path: the payout pipeline uses it to decide whether the
  # explanation note is still the seller's live situation, and the one-time backfill uses it to
  # decide who to write that note to. Keeping it in one place is the point — a second copy would
  # drift from the block itself, and then we would be telling sellers things the code no longer
  # does.
  #
  # A seller with a bank account on file is not stopped by this, even with a PayPal address still
  # on record: the top of is_user_payable pays them by bank instead. Nor is a seller on Stripe
  # Connect, for the same reason one step further down — is_user_payable hands them to
  # StripePayoutProcessor, which pays a connected non-Brazilian account with no bank account at
  # all. Stripe payouts carry no payment_address, so they never clear the address-keyed rejection
  # below; without this check a seller paid weekly through Stripe Connect would still look stuck.
  #
  # `reasons` is which rejections count, and the default is the retry-blocking set because the
  # primary caller asks "are this seller's payouts stopped". Callers deciding what to TELL the
  # seller pass the wider explained set — see terminal_failure_for_payout_email? for why the two
  # questions differ.
  def self.terminal_failure_blocking_payouts?(user, reasons: Payment::FailureReason::TERMINAL_PAYPAL_FAILURE_REASONS)
    return false if user.active_bank_account.present?
    return false if StripePayoutProcessor.pays_user_via_stripe_connect?(user)

    # The address we took off the account counts, since every rejection is recorded against an
    # address and removing it is not the seller fixing anything — see
    # User#paypal_payout_email_for_failure_lookup.
    payout_email = user.paypal_payout_email_for_failure_lookup
    return false if payout_email.blank?

    terminal_failure_for_payout_email?(user, payout_email, reasons:)
  end

  # The rejection the seller has to act on, out of the ones standing against the address on file.
  #
  # Newest is the wrong pick when the rejections disagree with each other. 3148 stops the retries
  # and 14159 does not, so an address carrying both is held by the 3148 whichever of the two came
  # last. Quoting the newer 14159 would send the seller to add US dollars to an account whose
  # country cannot receive PayPal payments at all, and this processor would go on refusing the
  # payout after they had done it — the same dead end this change exists to remove, just better
  # worded. So a retry-blocking rejection outranks a newer one that is not.
  #
  # Rejections from before a payout that later succeeded are dropped: they are history rather than
  # the seller's situation. If that leaves nothing, the whole set is used instead, so a caller that
  # has already decided the seller is blocked cannot end up writing no explanation at all.
  def self.rejection_to_explain(user, payout_email = user.paypal_payout_email_for_failure_lookup)
    return nil if payout_email.blank?

    payouts_to_address = user.payments.where(processor: PayoutProcessorType::PAYPAL, payment_address: payout_email)
    failures = payouts_to_address
                 .where(state: Payment::FAILED, failure_reason: Payment::FailureReason::EXPLAINED_PAYPAL_FAILURE_REASONS)
                 .order(created_at: :desc, id: :desc)

    last_completed_at = payouts_to_address.completed.maximum(:created_at)
    standing = last_completed_at.nil? ? failures : failures.where("created_at > ?", last_completed_at)
    candidates = standing.to_a.presence || failures.to_a

    candidates.find(&:terminal_paypal_failure?) || candidates.first
  end

  # Put the terminal-PayPal explanation back in front of the seller if they can no longer see it.
  #
  # Called from two places that both leave a blocked seller with nothing to read otherwise: this
  # processor's block above, and the weekly "payouts were paused" note in Payouts.is_user_payable
  # for a seller who is also under an internal hold. That second caller matters because the hold is
  # checked first and returns before any processor runs, so a held seller never reaches the block
  # here — and holds are common in this population, since dozens of failed payouts trip the
  # automatic one (Payment#pause_payouts_after_repeated_failures).
  #
  # Writes nothing when the explanation of THIS rejection is already the newest note the seller can
  # see, so a seller who has one keeps the one they have rather than collecting a fresh copy every
  # payout run. Deliberately not "already has any terminal-PayPal explanation": a seller rejected
  # on one PayPal address and now blocked on another carries an explanation naming the address they
  # abandoned, and leaving that as the only thing they can read means a stale date and possibly the
  # wrong restriction of the two. Returns true when a note was written.
  def self.ensure_terminal_failure_explanation_visible(user)
    rejection = rejection_to_explain(user)
    return false if rejection.nil?

    return false if Payment::FailureReason.terminal_paypal_explanation_note_for?(
      user.latest_seller_visible_payout_note&.content, rejection
    )

    user.add_payout_note(content: rejection.terminal_paypal_failure_seller_note, seller_visible: true)
    true
  end

  def self.has_valid_payout_info?(user)
    payout_email = user.paypal_payout_email

    # User is payable on PayPal if they've provided an email address.
    return false unless EmailFormatValidator.valid?(payout_email)
    # Email address contains non-ascii characters
    return false unless payout_email.ascii_only?
    # User hasn't given us their compliance info.
    return false if user.alive_user_compliance_info.try(:legal_entity_name).blank? && user.paypal_connect_account.blank?

    true
  end

  # Public: Determines if the processor can payout the balance. Since
  # balances can be being held either by Gumroad or by specific processors
  # a balance may not be payable by a processor if the balance is not
  # being held by Gumroad.
  #
  # This payout processor can payout any balance that's held by Gumroad,
  # where the creator was a supplier and Gumroad was the merchant.
  def self.is_balance_payable(balance)
    balance.merchant_account.holder_of_funds == HolderOfFunds::GUMROAD && balance.holding_currency == Currency::USD
  end

  # Public: Takes the actions required to prepare the payment, that include:
  #   * Setting the currency.
  #   * Setting the amount_cents.
  # Returns an array of errors.
  def self.prepare_payment_and_set_amount(payment, balances)
    payment.currency = Currency::USD
    payment.amount_cents = balances.sum(&:holding_amount_cents)
    if payment.payout_type == Payouts::PAYOUT_TYPE_EARLY
      # Replaces the usual PayPal payout fee.
      payment.gumroad_fee_cents = EarlyPayoutsService.fee_cents(payment.amount_cents, PayoutProcessorType::PAYPAL)
      payment.amount_cents -= payment.gumroad_fee_cents
    elsif payment.user.charge_paypal_payout_fee?
      payment.gumroad_fee_cents = (payment.amount_cents * PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      payment.amount_cents -= payment.gumroad_fee_cents
    end
    []
  end

  def self.enqueue_payments(user_ids, date_string)
    user_ids.each_slice(PAYOUT_RECIPIENTS_PER_JOB).with_index do |ids, index|
      # Work around (unknown) rate-limits by introducing a delay
      PayoutUsersWorker.perform_in(index.minutes, date_string, PayoutProcessorType::PAYPAL, ids)
    end
  end

  def self.process_payments(payments)
    regular_payments = []
    split_mode_payments = []

    payments.each do |payment|
      user = payment.user

      if user.should_paypal_payout_be_split? && payment.amount_cents > split_payment_by_cents(user)
        split_mode_payments << payment
      else
        regular_payments << payment
      end
    end

    # Other sellers' split payouts can take several requests. Check each hold at dispatch.
    split_mode_payments.each do |payment|
      next if exclude_unresolved_stripe_debts([payment]).empty?

      perform_split_payment(payment)
    rescue => e
      Rails.logger.error "Error processing payment #{payment.id} => #{e.class.name}: #{e.message}"
      Rails.logger.error "Error processing payment #{payment.id} => #{e.backtrace.join("\n")}"
      ErrorNotifier.notify(e)
      next
    end

    regular_payments = exclude_unresolved_stripe_debts(regular_payments)
    perform_payments(regular_payments) if regular_payments.present?
  end

  def self.exclude_unresolved_stripe_debts(payments)
    blocked_sellers = Payment.uncached do
      Payment.stripe_debt_unresolved.where(user_id: payments.map(&:user_id)).distinct.pluck(:user_id).to_set
    end
    payments.reject do |payment|
      next false unless blocked_sellers.include?(payment.user_id)

      payment.mark_failed!(Payment::FailureReason::STRIPE_DEBT_PENDING) unless payment.correlation_id.present? || payment.was_created_in_split_mode?
      true
    end
  end
  private_class_method :exclude_unresolved_stripe_debts

  def self.perform_payments(payments)
    mass_pay_params = paypal_auth_params
    payment_index = 0
    user_ids = []

    payments.each do |payment|
      mass_pay_params["L_EMAIL#{payment_index}"] = payment.payment_address
      mass_pay_params["L_AMT#{payment_index}"] = payment.amount_cents / 100.0
      mass_pay_params["L_UNIQUEID#{payment_index}"] = payment.id
      mass_pay_params["L_NOTE#{payment_index}"] = note_for_paypal_payment(payment)

      user_ids << payment.user_id

      payment_index += 1
    end

    Rails.logger.info("PayPal payouts: posting #{LogRedactor.redact(mass_pay_params)} to #{PAYPAL_ENDPOINT} for user IDs #{user_ids}")
    paypal_response = HTTParty.post(PAYPAL_ENDPOINT, body: mass_pay_params)
    Rails.logger.info("PayPal payouts: received #{paypal_response} from #{PAYPAL_ENDPOINT} for user IDs #{user_ids}")

    parsed_paypal_response = Rack::Utils.parse_nested_query(paypal_response)
    ack_status = parsed_paypal_response["ACK"]
    transaction_succeeded = %w[Success SuccessWithWarning].include?(ack_status)
    correlation_id = parsed_paypal_response["CORRELATIONID"]

    payments.each { |payment| payment.update(correlation_id:) }
    unless transaction_succeeded
      failure_reason = failure_reason_for_parsed_paypal_response(parsed_paypal_response)
      payments.each { |payment| payment.mark_failed!(failure_reason) }
      PaypalPayoutBalance.record(payments.map(&:id).max, "short") if failure_reason == Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT
    end

    errors = errors_for_parsed_paypal_response(parsed_paypal_response) if ack_status != "Success"
    Rails.logger.info("PayPal payouts: Payout errors for user IDs #{user_ids}: #{errors.inspect}") if errors.present?
  rescue Socket::ResolutionError, Errno::ECONNREFUSED, Errno::ENETUNREACH, Errno::EHOSTUNREACH, Net::OpenTimeout => e
    # DNS / connect failures never handed MassPay to PayPal. A read timeout is NOT in this
    # list: PayPal may have accepted the request, and failing the slice would let a retry
    # send the same money twice.
    mark_payments_processor_unavailable!(payments, e)
  end

  # Public: Sends the money in `split_payment_by_cents(payment.user)` increments.
  def self.perform_split_payment(payment)
    payment.was_created_in_split_mode = true
    split_payment_cents = split_payment_by_cents(payment.user)

    errors = []

    number_of_split_payouts = (payment.amount_cents.to_f / split_payment_cents).ceil
    paid_so_far_amount_cents = 0
    (1..number_of_split_payouts).each do |payout_number|
      remaining_amount_cents = payment.amount_cents - paid_so_far_amount_cents
      split_payment_amount_cents = [remaining_amount_cents, split_payment_cents].min

      params = paypal_auth_params
      split_payment_unique_id = "#{SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-#{payout_number}" # According to PayPal this field has a 30 byte limit.
      params["L_EMAIL0"] = payment.payment_address
      params["L_AMT0"] = split_payment_amount_cents / 100.0
      params["L_UNIQUEID0"] = split_payment_unique_id
      params["L_NOTE0"] = note_for_paypal_payment(payment)

      Rails.logger.info("PayPal payouts: posting #{LogRedactor.redact(params)} to #{PAYPAL_ENDPOINT} for user ID #{payment.user.id}")
      paypal_response = HTTParty.post(PAYPAL_ENDPOINT, body: params)
      Rails.logger.info("PayPal payouts: received #{paypal_response} from #{PAYPAL_ENDPOINT} for user ID #{payment.user.id}")
      paid_so_far_amount_cents += split_payment_amount_cents

      parsed_paypal_response = Rack::Utils.parse_nested_query(paypal_response)
      ack_status = parsed_paypal_response["ACK"]
      transaction_succeeded = %w[Success SuccessWithWarning].include?(ack_status)
      correlation_id = parsed_paypal_response["CORRELATIONID"]
      errors << errors_for_parsed_paypal_response(parsed_paypal_response) if ack_status != "Success"
      split_payment_info = {
        state: transaction_succeeded ? "processing" : "failed",
        correlation_id:,
        amount_cents: split_payment_amount_cents,
        errors:
      }
      payment.split_payments_info.nil? ? payment.split_payments_info = [split_payment_info] : payment.split_payments_info << split_payment_info
      payment.correlation_id = correlation_id
      payment.save!

      # Mark it as failed and stop the payments only if the first transaction failed.
      first_part_refused = !transaction_succeeded && payout_number == 1
      payment.mark_failed!(failure_reason_for_parsed_paypal_response(parsed_paypal_response)) if first_part_refused
      PaypalPayoutBalance.record(payment.id, "short") if !transaction_succeeded && insufficient_funds_response?(parsed_paypal_response)
      break if first_part_refused
    end

    Rails.logger.info("Payouts: Split mode payout of #{payment.amount_cents} attempted for user with id: #{payment.user_id}")
    Rails.logger.info("Payouts: Split mode payout errors for user with id: #{payment.user_id} #{errors.inspect}") if errors.present?
  end

  def self.handle_paypal_event(paypal_event)
    Rails.logger.info("PayPal payouts: received IPN #{LogRedactor.redact(paypal_event)}")
    # https://developer.paypal.com/docs/api-basics/notifications/ipn/IPNandPDTVariables/#payment-information-variables

    payments_data = []
    paypal_event.each_pair do |k, v|
      next unless k =~ /.*_(\d+)$/

      payments_data[Regexp.last_match[1].to_i] ||= {}
      payments_data[Regexp.last_match[1].to_i][k.gsub(/_\d+$/, "")] = v
    end
    payments_data.compact!
    batch_denied = batch_denied_without_code?(paypal_event, payments_data)
    payments_data.each do |payment_information|
      payment_unique_id = payment_information["unique_id"].to_s
      if payment_unique_id.start_with?(SPLIT_PAYMENT_UNIQUE_ID_PREFIX)
        handle_paypal_event_for_split_payment(payment_unique_id, payment_information, batch_denied:)
      else
        handle_paypal_event_for_non_split_payment(payment_unique_id, payment_information, batch_denied:)
      end
    end
  end

  # "Denied" means PayPal never started the MassPay. A denial with a code is left out, because the
  # code can describe the seller's own account.
  def self.batch_denied_without_code?(paypal_event, payments_data)
    paypal_event["payment_status"] == "Denied" &&
      payments_data.all? { |payment| payment["status"] == "Failed" && payment["reason_code"].blank? }
  end

  def self.split_payment_by_cents(user)
    cents = user.split_payment_by_cents
    if cents.present? && cents <= MAX_SPLIT_PAYMENT_BY_CENTS
      cents
    else
      MAX_SPLIT_PAYMENT_BY_CENTS
    end
  end

  def self.paypal_auth_params
    PAYPAL_API_PARAMS.merge("METHOD" => "MassPay", "RECEIVERTYPE" => "EmailAddress")
  end

  def self.mark_payments_processor_unavailable!(payments, error)
    Rails.logger.error("PayPal payouts: MassPay never reached PayPal (#{error.class}: #{error.message}) for payment IDs #{payments.map(&:id)}")
    ErrorNotifier.notify(error)
    payments.each do |payment|
      payment.error_message = "#{error.class}: #{error.message}".truncate(1000)
      payment.mark_failed!(Payment::FailureReason::PROCESSOR_UNAVAILABLE)
    rescue => e
      # One bad row must not leave the rest of the slice stuck in processing.
      Rails.logger.error("PayPal payouts: could not mark payment #{payment.id} processor_unavailable (#{e.class}: #{e.message})")
      ErrorNotifier.notify(e)
    end
  end

  # nil when PayPal refused the request for any other reason.
  def self.failure_reason_for_parsed_paypal_response(parsed_paypal_response)
    Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT if insufficient_funds_response?(parsed_paypal_response)
  end

  def self.insufficient_funds_response?(parsed_paypal_response)
    parsed_paypal_response.any? { |key, value| key.start_with?("L_ERRORCODE") && value == INSUFFICIENT_FUNDS_ERROR_CODE }
  end

  def self.errors_for_parsed_paypal_response(parsed_paypal_response)
    errors = []
    error_index = 0
    while parsed_paypal_response["L_SHORTMESSAGE#{error_index}"].present?
      error_code = parsed_paypal_response["L_ERRORCODE#{error_index}"]
      short_message = parsed_paypal_response["L_SHORTMESSAGE#{error_index}"]
      long_message = parsed_paypal_response["L_LONGMESSAGE#{error_index}"]
      errors << "#{error_code} - #{short_message} - #{long_message}"
      error_index += 1
    end
    errors
  end

  def self.handle_paypal_event_for_non_split_payment(payment_unique_id, paypal_event, batch_denied: false)
    payment = Payment.find_by(id: payment_unique_id)
    if payment.nil?
      Rails.logger.warn "PayPal payouts: unique_id #{payment_unique_id} didn't correspond to a payment ID"
      return
    end

    return unless Payment::NON_TERMINAL_STATES.include?(payment.state)

    payment.with_lock do
      payment.txn_id = paypal_event["masspay_txn_id"]
      payment.processor_fee_cents = (paypal_event["mc_fee"].to_d * 100).to_i if paypal_event["mc_fee"]
      payment.save!
      new_payment_state = paypal_event["status"].try(:downcase)
      # PayPal is sending incorrect payment status ('Pending') in the IPN callback for some of the payments where the
      # actual status is either 'Unclaimed' or 'Completed'. Until the issue is resolved at PayPal, we get the actual
      # status using another API call to PayPal.
      # Ref: https://github.com/gumroad/web/issues/9474
      if new_payment_state == "pending"
        new_payment_state = get_latest_payment_state_from_paypal(payment.amount_cents,
                                                                 payment.txn_id,
                                                                 payment.created_at.beginning_of_day - 1.day,
                                                                 new_payment_state)
      end
      if new_payment_state == "pending"
        UpdatePayoutStatusWorker.perform_in(5.minutes, payment.id)
      elsif payment.state != new_payment_state
        if new_payment_state == "failed"
          failure_reason = if batch_denied
            Payment::FailureReason::PAYPAL_BATCH_DENIED
          elsif paypal_event["reason_code"].present?
            "PAYPAL #{paypal_event["reason_code"]}"
          else
            Payment::FailureReason::PAYPAL_PAYOUT_FAILED
          end
          payment.mark_failed!(failure_reason)
          PaypalPayoutBalance.record(payment.id, "short") if failure_reason == Payment::FailureReason::PAYPAL_SENDER_INSUFFICIENT_FUNDS
        else
          payment.mark!(new_payment_state)
        end
      end
    end
  end

  def self.handle_paypal_event_for_split_payment(payment_unique_id, paypal_event, batch_denied: false)
    payment_id_and_split_payment_number = payment_unique_id.split(SPLIT_PAYMENT_UNIQUE_ID_PREFIX)[1]
    payment_id, split_payment_number = payment_id_and_split_payment_number.split("-").map(&:to_i)
    payment = Payment.find_by(id: payment_id)
    if payment.nil?
      Rails.logger.warn "PayPal payouts: unique_id #{payment_unique_id} didn't correspond to a payment ID"
      return
    end

    payment.with_lock do
      split_payment_index = split_payment_number - 1 # split_payment_number is 1-based.
      split_payment_info = payment.split_payments_info[split_payment_index]
      return unless %w[processing pending].include?(split_payment_info["state"])

      split_payment_info["txn_id"] = paypal_event["masspay_txn_id"]
      split_payment_info["state"] = paypal_event["status"].try(:downcase)
      # Keep the rejection code PayPal sent for this part. Without it a split payout that PayPal
      # refuses is marked failed with no reason at all, which means none of the failure-reason
      # handling applies to it — no support-facing solution, and no way to tell a permanent
      # rejection from a retryable one, so a doomed split payout would be re-attempted every week
      # forever (gumroad-private#1478).
      split_payment_info["reason_code"] = paypal_event["reason_code"] if paypal_event["reason_code"].present?
      split_payment_info["batch_denied"] = true if batch_denied
      if split_payment_info["state"] == "failed" && "PAYPAL #{paypal_event["reason_code"]}" == Payment::FailureReason::PAYPAL_SENDER_INSUFFICIENT_FUNDS
        PaypalPayoutBalance.record(payment.id, "short")
      end
      payment.processor_fee_cents += 100 * paypal_event["mc_fee"].to_f if paypal_event["mc_fee"]
      payment.save!

      # PayPal is sending incorrect payment status ('Pending') in the IPN callback for some of the payments where the
      # actual status is either 'Unclaimed' or 'Completed'. Until the issue is resolved at PayPal, we get the actual
      # status using another API call to PayPal.
      # Ref: https://github.com/gumroad/web/issues/9474
      UpdatePayoutStatusWorker.perform_in(5.minutes, payment.id) if split_payment_info["state"] == "pending"

      update_split_payment_state(payment)
    end
  end

  def self.update_split_payment_state(payment)
    split_payment_states = payment.split_payments_info.map { |payment_info| payment_info["state"] }

    all_split_payments_completed = split_payment_states.all? { |state| state == "completed" }
    all_split_payments_failed = split_payment_states.all? { |state| state == "failed" }
    no_split_payments_are_processing = split_payment_states.none? { |state| %w[processing pending].include?(state) }

    if all_split_payments_completed
      payment.txn_id = SPLIT_PAYMENT_TXN_ID
      payment.mark_completed!
    elsif all_split_payments_failed
      payment.mark_failed!(split_payment_failure_reason(payment))
    elsif no_split_payments_are_processing
      # This means that no split payments are in the processing state. It also means that some of them have failed and some have succeeded.
      ErrorNotifier.notify("Payment id #{payment.id} was split and some of the split payments failed and some succeeded")
    end
  end

  # Why the whole split payout failed, in the same "PAYPAL <code>" form a single payout records.
  #
  # Every part of a split payout goes to the same PayPal address, so when they all fail they nearly
  # always fail for the same reason. Taking one code is enough to classify the payout, and it is
  # what lets a permanently-refused split payout stop retrying like any other.
  #
  # Only codes PayPal actually sent are considered: a part with no code contributes nothing rather
  # than forcing the generic reason, so one part reporting 3148 classifies the payout even if a
  # sibling part reported nothing. That is deliberate — the parts share one destination, so a
  # restriction on that account explains all of them.
  #
  # A retry-blocking code wins over any other code for the same reason, and this is the case worth
  # being careful about: a part rejected for the address's country (3148) and a part rejected for
  # the account's currencies (14159) are both true, but only the first says re-sending is pointless.
  # Choosing the generic reason there would leave a permanently unreachable address collecting a
  # weekly rejection forever. Falling back to the generic reason is only right when no code claims
  # the destination is unusable — then no single code describes the whole payout.
  def self.split_payment_failure_reason(payment)
    return Payment::FailureReason::PAYPAL_BATCH_DENIED if payment.split_payments_info.all? { |split_payment_info| split_payment_info["batch_denied"] }

    reasons = payment.split_payments_info
                     .filter_map { |split_payment_info| split_payment_info["reason_code"] }
                     .uniq
                     .map { |reason_code| "PAYPAL #{reason_code}" }

    reasons.find { |reason| Payment::FailureReason::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS.include?(reason) } ||
      (reasons.one? ? reasons.first : Payment::FailureReason::PAYPAL_PAYOUT_FAILED)
  end

  def self.get_latest_payment_state_from_paypal(amount_cents, transaction_id, start_date, current_state)
    params = PAYPAL_API_PARAMS.merge("METHOD" => "TransactionSearch", "TRANSACTIONCLASS" => "Sent")
    amt_str = format("%.2f", (amount_cents / 100.0).to_s)
    paypal_response = HTTParty.post(PAYPAL_ENDPOINT, body: params.merge("AMT" => amt_str,
                                                                        "TRANSACTIONID" => transaction_id,
                                                                        "STARTDATE" => start_date.iso8601))
    response = Rack::Utils.parse_nested_query(paypal_response.parsed_response)
    # Discard if the data we need is missing, or there is more than one search result, or the status is anything other than 'Unclaimed' or 'Completed'.
    if response["L_STATUS0"].blank? || response["L_AMT0"].blank? || response["L_TRANSACTIONID0"].blank? || response["L_FEEAMT0"].blank? ||
       response["L_TIMESTAMP1"].present? ||
       %w[unclaimed completed].exclude?(response["L_STATUS0"].downcase)
      current_state
    else
      response["L_STATUS0"].downcase
    end
  end

  def self.search_payment_on_paypal(amount_cents:, transaction_id: nil, payment_address: nil, start_date:, end_date: nil)
    return if transaction_id.blank? && payment_address.blank?

    params = PAYPAL_API_PARAMS.merge("METHOD" => "TransactionSearch", "TRANSACTIONCLASS" => "Sent")
    amt_str = format("%.2f", (amount_cents / 100.0).to_s)

    paypal_response = if transaction_id.present?
      HTTParty.post(PAYPAL_ENDPOINT, body: params.merge("TRANSACTIONID" => transaction_id,
                                                        "STARTDATE" => start_date.iso8601))
    else
      HTTParty.post(PAYPAL_ENDPOINT, body: params.merge("AMT" => amt_str,
                                                        "EMAIL" => payment_address,
                                                        "STARTDATE" => start_date.iso8601,
                                                        "ENDDATE" => end_date.iso8601))
    end

    response = Rack::Utils.parse_nested_query(paypal_response.parsed_response)

    # Fail closed: a non-Success ACK with no L_STATUS* looks identical to "not found", and treating
    # that as not-found marks the payout failed so the next batch can pay the same money twice.
    unless %w[Success SuccessWithWarning].include?(response["ACK"])
      raise "PayPal TransactionSearch failed (ACK=#{response["ACK"].inspect})"
    end

    if response["L_STATUS0"].present? && response["L_STATUS1"].present? && response["L_STATUS2"].blank? &&
      transaction_id.in?([response["L_TRANSACTIONID0"], response["L_TRANSACTIONID1"]]) &&
      Set.new([response["L_AMT0"], response["L_AMT1"]]) == Set.new([amt_str, "-#{amt_str}"])
      # If the transaction is reversed or returned or cancelled, PayPal returns both the original transaction
      # and the reversed/returned/cancelled transaction, when searched with the original transaction ID.
      # In that case, return proper reversed/returned/cancelled state.
      if Set.new([response["L_STATUS0"].downcase, response["L_STATUS1"].downcase]) == Set.new([Payment::COMPLETED, Payment::REVERSED])
        { state: Payment::REVERSED, transaction_id: response["L_TRANSACTIONID0"], correlation_id: response["CORRELATIONID"], paypal_fee: response["L_FEEAMT0"] }
      elsif Set.new([response["L_STATUS0"].downcase, response["L_STATUS1"].downcase]) == Set.new([Payment::COMPLETED, "canceled"])
        { state: Payment::CANCELLED, transaction_id: response["L_TRANSACTIONID0"], correlation_id: response["CORRELATIONID"], paypal_fee: response["L_FEEAMT0"] }
      elsif Set.new([response["L_STATUS0"].downcase, response["L_STATUS1"].downcase]) == Set.new([Payment::COMPLETED, Payment::RETURNED])
        { state: Payment::RETURNED, transaction_id: response["L_TRANSACTIONID0"], correlation_id: response["CORRELATIONID"], paypal_fee: response["L_FEEAMT0"] }
      else
        # If two transactions are returned and they are not original and reversed/returned/canceled, raise an error as this shouldn't happen.
        raise "Multiple PayPal transactions found for #{payment_address} with amount #{amt_str} between #{start_date} and #{end_date}"
      end
    elsif response["L_STATUS0"].present? && response["L_STATUS1"].present?
      # If multiple transactions are returned and they are not original and reversed/returned/canceled, raise an error as this shouldn't happen.
      raise "Multiple PayPal transactions found for #{payment_address} with amount #{amt_str} between #{start_date} and #{end_date}"
    elsif response["L_STATUS0"].present?
      # If only one transaction is returned, return that transaction's current state.
      { state: response["L_STATUS0"].downcase, transaction_id: response["L_TRANSACTIONID0"], correlation_id: response["CORRELATIONID"], paypal_fee: response["L_FEEAMT0"] }
    else
      # If we did not have a transaction ID and searched using payment address,
      # it's possible that the transaction was never made on PayPal.
      return if transaction_id.blank?
      # But if we had a transaction ID we should find a corresponding transaction on PayPal,
      # raise an error if that's not the case.
      raise "No PayPal transaction found for transaction ID #{transaction_id} and amount #{amt_str}"
    end
  end

  def self.note_for_paypal_payment(payment)
    user              = payment.user
    legal_entity_name = user.alive_user_compliance_info&.legal_entity_name.presence || user.name_or_username

    "#{legal_entity_name}, selling digital products / memberships"
  end

  def self.current_paypal_balance_cents
    paypal_response = HTTParty.post(PAYPAL_ENDPOINT, body: PAYPAL_API_PARAMS.merge("METHOD" => "GetBalance"))
    response = Rack::Utils.parse_nested_query(paypal_response.parsed_response)
    (response["L_AMT0"].to_d * 100).to_i
  end

  # PayPal's unfiltered TransactionSearch can leave rows out of a page without
  # any warning, so a complete page walk can still miss a top-up. Search the
  # small FundsAdded class as well and count each transfer found by either.
  def self.topup_amount_in_transit
    start_date = 2.weeks.ago
    uncleared_topups(start_date, "TRANSACTIONCLASS" => "FundsAdded")
      .merge(uncleared_topups(start_date))
      .values
      .sum(0.to_d)
  end

  # Returns { transaction ID => amount }. Do not send AMT: a top-up can be any
  # amount. Keep Transfer / Bank Account / Uncleared in Ruby. If PayPal
  # truncates (warning 11002), page older windows until the range is complete.
  def self.uncleared_topups(start_date, filters = {})
    seen = {}
    topups = {}
    end_date = nil
    truncated = false

    TOPUP_SEARCH_PAGE_LIMIT.times do
      params = PAYPAL_API_PARAMS.merge(
        "METHOD" => "TransactionSearch",
        "STARTDATE" => start_date.iso8601,
        **filters
      )
      params["ENDDATE"] = end_date.iso8601 if end_date
      paypal_response = HTTParty.post(PAYPAL_ENDPOINT, body: params)
      response = Rack::Utils.parse_nested_query(paypal_response.parsed_response)
      unless %w[Success SuccessWithWarning].include?(response["ACK"])
        # An unknown in-transit amount cannot safely clear the funding check.
        raise "PayPal TransactionSearch failed (ACK=#{response["ACK"].inspect})"
      end

      count = response.keys.count { _1.include?("L_TRANSACTIONID") }
      oldest_ts = nil
      new_ids = 0
      count.times do |i|
        txn_id = response["L_TRANSACTIONID#{i}"]
        ts = Time.iso8601(response["L_TIMESTAMP#{i}"]) if response["L_TIMESTAMP#{i}"].present?
        oldest_ts = ts if ts && (oldest_ts.nil? || ts < oldest_ts)
        next if txn_id.blank? || seen[txn_id]

        seen[txn_id] = true
        new_ids += 1
        next unless response["L_TYPE#{i}"] == "Transfer" &&
          response["L_NAME#{i}"] == "Bank Account" &&
          response["L_STATUS#{i}"] == "Uncleared"

        topups[txn_id] = response["L_AMT#{i}"].to_d
      end

      truncated = response.keys.any? { |k| k.start_with?("L_ERRORCODE") && response[k] == "11002" }
      break unless truncated
      if oldest_ts.blank? || oldest_ts <= start_date || new_ids.zero?
        raise "PayPal TransactionSearch truncated (11002); cannot page older than #{oldest_ts.inspect}"
      end

      # ENDDATE is inclusive. Keep the oldest returned timestamp so a
      # same-second row that did not fit on this page is not skipped;
      # seen[] drops the overlap.
      end_date = oldest_ts
    end
    if truncated
      raise "PayPal TransactionSearch truncated (11002); pagination budget exhausted"
    end
    topups
  end
  private_class_method :uncleared_topups
end
