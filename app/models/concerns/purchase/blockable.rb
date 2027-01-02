# frozen_string_literal: true

module Purchase::Blockable
  extend ActiveSupport::Concern

  included do
    include AttributeBlockable

    attr_blockable :browser_guid
    attr_blockable :ip_address
    attr_blockable :email
    attr_blockable :paypal_email, object_type: :email
    attr_blockable :gifter_email, object_type: :email
    attr_blockable :charge_processor_fingerprint
    attr_blockable :purchaser_email, object_type: :email
    attr_blockable :recent_stripe_fingerprint, object_type: :charge_processor_fingerprint
    attr_blockable :email_domain
    attr_blockable :paypal_email_domain, object_type: :email_domain
    attr_blockable :gifter_email_domain, object_type: :email_domain
    attr_blockable :purchaser_email_domain, object_type: :email_domain

    delegate :email, to: :purchaser, prefix: true, allow_nil: true
  end

  # Max number of failed purchase card fingerprints before a buyer's browser guid gets banned
  MAX_NUMBER_OF_FAILED_FINGERPRINTS = 4

  # Not private, unlike the other card-testing settings below: Onetime::ClearMistakenBuyerBlocks
  # has to reproduce these two velocity checks exactly, so that a one-off cleanup never clears a
  # block row that a velocity rule also wanted. Reading the same constant is what keeps the two
  # from drifting apart.
  CARD_TESTING_WATCH_PERIOD = 7.days

  CARD_TESTING_IP_ADDRESS_WATCH_PERIOD = 1.day

  CARD_TESTING_IP_ADDRESS_BLOCK_DURATION = 7.days
  private_constant :CARD_TESTING_IP_ADDRESS_BLOCK_DURATION

  IGNORED_ERROR_CODES = [PurchaseErrorCode::PERCEIVED_PRICE_CENTS_NOT_MATCHING,
                         PurchaseErrorCode::NOT_FOR_SALE,
                         PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT,
                         PurchaseErrorCode::BLOCKED_CHARGE_PROCESSOR_FINGERPRINT,
                         PurchaseErrorCode::BLOCKED_CUSTOMER_EMAIL_ADDRESS,
                         PurchaseErrorCode::BLOCKED_CUSTOMER_CHARGE_PROCESSOR_FINGERPRINT,
                         PurchaseErrorCode::EXCEEDING_OFFER_CODE_QUANTITY]
  private_constant :IGNORED_ERROR_CODES

  # Failures the buyer had no part in, so they cannot be evidence of card testing: our call to
  # the processor never completed, so the card was never contacted, or the processor rejected the
  # seller (payee) rather than the buyer's funding source. Counting these lets a processor
  # incident or one restricted seller manufacture fraud evidence against everyone who retried.
  #
  # These codes land in `error_code`; a card decline lands in `stripe_error_code` and leaves
  # `error_code` NULL (#failure_code reads `stripe_error_code || error_code`).
  CARD_TESTING_UNCOUNTED_ERROR_CODES = [
    PurchaseErrorCode::STRIPE_UNAVAILABLE,
    PurchaseErrorCode::PAYPAL_UNAVAILABLE,
    PurchaseErrorCode::PROCESSING_ERROR,
    PurchaseErrorCode::PROCESSOR_INVALID_REQUEST,
    PurchaseErrorCode::PROCESSOR_MERCHANT_CANNOT_RECEIVE_TRANSFERS,
    PurchaseErrorCode::PAYPAL_PAYEE_COMPLIANCE_VIOLATION,
  ].freeze
  private_constant :CARD_TESTING_UNCOUNTED_ERROR_CODES

  # Card errors carrying no signal about the card, spelled the way StripeErrorHandler composes
  # them ("card_declined" + "_" + decline_code), plus Braintree's own network code.
  #
  # Issuer declines stay counted, insufficient_funds included: the issuer accepted the number,
  # expiry and CVC, and that validity signal is exactly what a tester is buying — the attacker
  # picks the amount, so exempting it turns this rule's blind spot into a card-validation
  # oracle. It would not help the stranded buyer either: one person retrying one card is one
  # fingerprint and can never reach a four-card threshold.
  CARD_TESTING_UNCOUNTED_DECLINE_CODES = [
    "card_declined_processing_error",
    "processing_error",
    "3000", # Braintree: Processor Network Unavailable - Try Again
    PurchaseErrorCode::PAYPAL_MERCHANT_ACCOUNT_RESTRICTED, # PayPal refused the seller, not the buyer's wallet
    PurchaseErrorCode::INDIA_CARD_MANDATE_PENDING, # We stopped the charge before Stripe contacted the card
  ].freeze
  private_constant :CARD_TESTING_UNCOUNTED_DECLINE_CODES

  MAX_BUYER_CHARGEBACKS_BEFORE_BLOCK = 5

  # After a support unblock, the velocity rule leaves the buyer's email and browser alone for this long.
  UNBLOCK_GRACE_PERIOD = 24.hours

  class_methods do
    # Shared with Onetime::ClearMistakenBuyerBlocks, which must reproduce these rules exactly: if
    # it counts differently it clears a block a live rule still wants, switching enforcement off
    # for that identifier.
    def countable_card_testing_failures
      Purchase.failed.with_stripe_fingerprint
              .where(charge_processor_id: [StripeChargeProcessor.charge_processor_id,
                                           PaypalChargeProcessor.charge_processor_id])
              .where("(stripe_error_code NOT IN (?) OR stripe_error_code IS NULL)", CARD_TESTING_UNCOUNTED_DECLINE_CODES)
              .where("(error_code NOT IN (?) OR error_code IS NULL)", CARD_TESTING_UNCOUNTED_ERROR_CODES)
    end

    # PayPal writes a per-transaction billing-agreement token into stripe_fingerprint, so one
    # wallet mints a fresh "card" on every attempt and four retries on a single funding source
    # would trip a four-card rule. Collapse each PayPal wallet to one unit of evidence, while
    # Stripe fingerprints stay one card each.
    #
    # Key on card_visual (the payer email PayPal attested), NOT purchases.email: the buyer types
    # that one, so keying on it would let an attacker cycle any number of stolen wallets under a
    # single checkout email and count as one forever. A wallet with no attested payer is not
    # provably the same wallet as any other, so it counts on its own token.
    #
    # Stops at MAX_NUMBER_OF_FAILED_FINGERPRINTS, the only figure callers compare against, which
    # is what bounds the scan (the guid rule has no time window and this runs inside the purchase
    # state-machine transition). Deduplicate in SQL before that cap — capping newest-N rows first
    # made the count depend on retry order, so a tester could flush an older card out of the
    # window by retrying fewer cards more often.
    def distinct_card_count(relation)
      paypal_id = ActiveRecord::Base.connection.quote(PaypalChargeProcessor.charge_processor_id)
      identity = <<~SQL.squish
        CASE WHEN charge_processor_id = #{paypal_id}
             THEN CONCAT('wallet:', COALESCE(NULLIF(card_visual, ''), CONCAT('token:', stripe_fingerprint)))
             ELSE CONCAT('card:', stripe_fingerprint)
        END
      SQL
      relation.distinct.limit(MAX_NUMBER_OF_FAILED_FINGERPRINTS).pluck(Arel.sql(identity)).size
    end

    # Purchase => the downcased addresses Purchase::Risk#check_for_past_fraudulent_ips resolves
    # buyer accounts from, preloaded so a batch costs a fixed number of queries.
    def checkout_ip_lookup_emails(purchases)
      ActiveRecord::Associations::Preloader.new(records: purchases, associations: [:purchaser, :gift_given, :gift_received]).call
      purchases.index_with { |purchase| purchase.send(:blockable_emails_if_fraudulent_transaction).map(&:downcase) }
    end

    # Downcased email => the account IPs checkout matches for it. Report-only: these are
    # shared-radius values, and one reached through a typed third-party address says nothing about
    # which of the buyer's identifiers are safe to clear.
    def checkout_account_ips_by_email(emails)
      return {} if emails.empty?

      User.where(email: emails).pluck(:email, *Purchase::Risk::ACCOUNT_IP_COLUMNS).each_with_object({}) do |(email, *ips), by_email|
        (by_email[email.downcase] ||= []).concat(ips.compact_blank)
      end
    end
  end

  # How many of the buyer's other purchases #unblock_buyer! collects identifiers from. An admin
  # click has to stay bounded, and past a few hundred rows a buyer stops contributing new browser
  # guids, addresses or cards — the largest stranded buyer in gumroad-private#1648 had 231
  # purchases and 85 distinct guids.
  MAX_SIBLING_PURCHASES_FOR_UNBLOCK = 500

  # How many settled purchases a buyer needs behind them before a fraud-flavoured decline from
  # their card issuer stops being treated as a fraud signal about the person. Three is well above
  # what a card tester accumulates and well below what an ordinary repeat customer or a membership
  # subscriber has.
  MIN_SUCCESSFUL_PURCHASES_FOR_CLEAN_HISTORY = 3

  # Purchases only start counting towards clean history once they are this old. A card tester whose
  # stolen card went through today has a "successful" purchase; what they do not have is a purchase
  # old enough for the cardholder to have noticed and disputed it. Comfortably longer than the usual
  # dispute-notification lag, and no obstacle to a real customer, who by definition bought before.
  MIN_PURCHASE_AGE_FOR_CLEAN_HISTORY = 60.days

  MAX_PURCHASER_AGE_FOR_SUSPENSION = 6.hours
  private_constant :MAX_PURCHASER_AGE_FOR_SUSPENSION

  def buyer_blocked?
    blocked_by_browser_guid? ||
      blocked_by_email? ||
      blocked_by_paypal_email? ||
      blocked_by_gifter_email? ||
      blocked_by_purchaser_email? ||
      blocked_by_ip_address? ||
      blocked_by_charge_processor_fingerprint? ||
      blocked_by_recent_stripe_fingerprint?
  end

  def block_buyer!(blocking_user_id: nil, comment_content: nil, idempotency_key: nil)
    block_by_browser_guid!(by_user_id: blocking_user_id)
    block_by_email!(by_user_id: blocking_user_id)
    block_by_paypal_email!(by_user_id: blocking_user_id)
    block_by_gifter_email!(by_user_id: blocking_user_id)
    block_by_purchaser_email!(by_user_id: blocking_user_id)
    block_by_ip_address!(by_user_id: blocking_user_id, expires_in: PlatformBlock::IP_ADDRESS_BLOCKING_DURATION_IN_MONTHS.months)
    block_by_charge_processor_fingerprint!(by_user_id: blocking_user_id)
    block_by_recent_stripe_fingerprint!(by_user_id: blocking_user_id)

    blocking_user = User.find_by(id: blocking_user_id) if blocking_user_id.present?
    update!(is_buyer_blocked_by_admin: true) if blocking_user&.is_team_member?

    create_blocked_buyer_comments!(blocking_user:, comment_content:, idempotency_key:)
  end

  # Unblocking is scoped to the BUYER, not to this purchase row. The purchase an agent opens to
  # press Unblock is almost never the purchase the block was written from — a buyer browses from
  # several devices over the years — so the old single-row unblock cleared guid A while the block
  # sat on guid B. That round trip still looked fine (the acting row's block is gone,
  # `buyer_blocked?` is an OR, the response is `success: true`) while the buyer stayed blocked,
  # and a stranded guid block never lapses: `PlatformBlock.add!` takes `expires_in` only for
  # ip_address (gumroad-private#1648).
  #
  # IP addresses are deliberately NOT widened across rows: an IP is shared behind a NAT or a
  # carrier pool and gets reallocated, so clearing every IP this buyer ever checked out from
  # would lift blocks earned by other people — and it expires on its own. The identifiers widened
  # here are the ones that identify this buyer specifically: their browser, their emails, their
  # cards.
  #
  # Returns the PlatformBlocks that are STILL active afterwards, so a caller can tell the agent
  # the truth instead of reporting an unqualified success. Non-empty means something outside this
  # buyer's identifiers is holding them (an email-domain block, a shared IP).
  def unblock_buyer!
    # Grace first: a Redis failure aborts before any block is cleared, and no decline can land unguarded.
    start_unblock_grace!
    unblock_by_ip_address!

    buyer_blockable_values.each do |object_type, values|
      PlatformBlock.where(object_type:, object_value: values).find_each(&:unblock!)
    end
    @blocked_by_attributes = nil

    update!(is_buyer_blocked_by_admin: false) if is_buyer_blocked_by_admin?

    surviving_buyer_blocks
  end

  # Every active block that still holds this buyer after an unblock. Same identifier set
  # `buyer_blocked?` asks about, but resolved across the buyer's purchases and returning the rows
  # rather than a boolean, so the caller can name what survived.
  #
  # Also reports blocks on same-email guest rows that failed the corroboration bar in
  # #corroborated_guest_purchases: the unblock refused to clear those because the row may be
  # somebody else's, and surfacing the refusal lets the agent judge it instead of reading a full
  # success while the buyer may still be held (gumroad-private#1648).
  def surviving_buyer_blocks
    scopes = buyer_blockable_values.map { |object_type, values| PlatformBlock.active.where(object_type:, object_value: values) }
    if checkout_ip_exempt?
      # Checkout never IP-checks this row, so only the ip_address row the unblock itself targets.
      scopes << PlatformBlock.active.ip_address.where(object_value: ip_address) if ip_address.present?
    else
      ip_values = checkout_ip_values
      scopes << PlatformBlock.active.where(object_value: ip_values) if ip_values.any?
    end
    blockable_values_for(same_email_guest_purchases - sibling_buyer_purchases).each do |object_type, values|
      scopes << PlatformBlock.active.where(object_type:, object_value: values)
    end
    # The typed-in addresses on sibling rows, which the unblock deliberately does not clear (see
    # #blockable_values_for). Reported for the same reason as the uncorroborated guest rows: a
    # refusal the caller cannot see reads as a successful unblock while the buyer is still held.
    withheld_sibling_emails = blockable_values_for(sibling_buyer_purchases)[PlatformBlock::TYPES[:email]].to_a -
                              buyer_blockable_values[PlatformBlock::TYPES[:email]].to_a
    scopes << PlatformBlock.active.email.where(object_value: withheld_sibling_emails) if withheld_sibling_emails.any?
    return PlatformBlock.none if scopes.empty?

    scopes.reduce { |combined, scope| combined.or(scope) }
  end

  # Checkout matches IPs by value regardless of stored type; this lookup is report-only.
  # Free purchases and recurring charges never run the IP check.
  def checkout_ip_holds
    return PlatformBlock.none if checkout_ip_exempt?

    ip_values = checkout_ip_values
    ip_values.any? ? PlatformBlock.active.where(object_value: ip_values) : PlatformBlock.none
  end

  # How far back to look for the buyer's latest processor attempt. Radar's own velocity predicates
  # run over 24h, so an older charge says nothing about whether a rule is holding them now.
  PROCESSOR_REFUSAL_WINDOW = 24.hours

  # Radar value lists that back our own PlatformBlocks. A refusal on a rule whose predicate reads
  # one of these is the block support just cleared, not an independent limit.
  PLATFORM_BLOCK_VALUE_LISTS = %w[gumroad_blocked_emails gumroad_blocked_cards].freeze

  # An informational read on an admin request that has already committed its unblock, so it gets a
  # tight budget and never retries: a slow processor must not turn a done unblock into a timeout.
  #
  # Passed as a StripeClient, never as per-request opts: stripe-ruby forwards any opts key outside
  # `Util::OPTS_USER_SPECIFIED` as an HTTP header, so an Integer timeout raises `NoMethodError:
  # undefined method 'strip' for an instance of Integer` before the request leaves the process —
  # which the rescue below then reports as "could not read the processor outcome" on every call.
  PROCESSOR_REFUSAL_READ_OPTS = { read_timeout: 5, open_timeout: 2, max_network_retries: 0 }.freeze

  # A refusal can sit behind newer attempts that failed for unrelated reasons (an issuer decline, a
  # card the buyer mistyped), so the newest attempt alone is not enough. These bound the scan: the
  # buyer in gumroad-private#1739 made 16 attempts in the window, and an unblock that has already
  # committed cannot spend that many round trips.
  PROCESSOR_REFUSAL_MAX_READS = 4
  PROCESSOR_REFUSAL_TIME_BUDGET = 8.seconds

  # Rows to pull before picking the ones to read. A card-testing email can have thousands of attempts
  # in the window, and loading them all to learn "more than four" is wasted work on a request whose
  # unblock has already committed. Hitting this bound counts as capped: there may be more behind it.
  PROCESSOR_REFUSAL_MAX_SCAN = 40

  # Both timeout phases spend the same budget, so a read needs a second for each of them to be worth
  # starting; with less left than this the attempt is counted unread instead.
  PROCESSOR_REFUSAL_MIN_READ_SECONDS = 2

  # Whether the PROCESSOR is still refusing this buyer on one of our own risk rules, read from the
  # processor rather than inferred from our rows.
  #
  # It has to come from Stripe: a refusal on a Radar VELOCITY predicate is computed over Stripe's
  # own view of the last 24h, so there is no value-list item to delete and clearing every
  # PlatformBlock leaves it standing. Our purchase rows cannot stand in for it — an attempt that
  # dies before the card is authorised stores no `stripe_fingerprint` at all, so a buyer cycling
  # four payment methods can look like one card to us (gumroad-private#1739).
  #
  # `reason == "rule"` alone cannot carry the message: our email/card PlatformBlocks are ALSO
  # enforced at Stripe as user-defined value-list rules and refuse with the identical type/reason
  # pair, so the rule's predicate decides which of the two stories the agent is told (see `:kind`).
  #
  # Only platform-account charges are considered: a refusal on a creator's own Connect account came
  # from THEIR Radar rules, which we neither set nor can lift.
  #
  # Returns nil only when the whole window was read and nothing is holding them; a scan that ran out
  # of reads or budget returns `incomplete` instead, because a nil there is indistinguishable from
  # "clean" to the callers and that silence is the bug this method exists to end.
  def processor_rule_refusal
    scanned = Purchase.where(email:)
                      .where(created_at: PROCESSOR_REFUSAL_WINDOW.ago..)
                      .where(charge_processor_id: StripeChargeProcessor.charge_processor_id)
                      .where.not(stripe_transaction_id: nil)
                      .order(created_at: :desc)
                      .limit(PROCESSOR_REFUSAL_MAX_SCAN)
                      .includes(:merchant_account)
                      .to_a
    eligible = scanned.reject { |purchase| purchase.merchant_account&.is_a_stripe_connect_account? }
    candidates = eligible.first(PROCESSOR_REFUSAL_MAX_READS)

    # A full scan may be hiding eligible rows behind the bound, so it counts as capped too.
    capped = eligible.size > candidates.size || scanned.size == PROCESSOR_REFUSAL_MAX_SCAN

    # Ordered before the empty-candidates exit: a page that is entirely Connect rows leaves every
    # eligible attempt behind the bound, and a bare nil there is the truncated-scan-reads-as-clean
    # silence this method exists to end.
    if candidates.empty?
      return { incomplete: true, truncated_by: :read_cap } if capped

      return
    end

    ran_out_of_time = false
    deadline = Time.current + PROCESSOR_REFUSAL_TIME_BUDGET

    candidates.each do |candidate|
      # Checked BEFORE the call, not after: each read carries its own timeout, so a post-call check
      # lets the budget overrun by a whole read on a request whose unblock has already committed.
      remaining = (deadline - Time.current).floor
      if remaining < PROCESSOR_REFUSAL_MIN_READ_SECONDS
        ran_out_of_time = true
        break
      end

      # Clamped together, because a connect and a read both spend this budget: leaving open_timeout
      # at its default lets a late read outlive the deadline by the whole connect phase.
      open_timeout = [PROCESSOR_REFUSAL_READ_OPTS[:open_timeout], remaining - 1].min
      read_client = Stripe::StripeClient.new(
        PROCESSOR_REFUSAL_READ_OPTS.merge(
          open_timeout:,
          read_timeout: [PROCESSOR_REFUSAL_READ_OPTS[:read_timeout], remaining - open_timeout].min
        )
      )
      charge = Stripe::Charge.retrieve({ id: candidate.stripe_transaction_id, expand: %w[outcome.rule] },
                                       { client: read_client })
      outcome = charge["outcome"] || {}

      # A later authorised attempt means the buyer already got through, so an earlier refusal in the
      # window is spent — stop rather than warning about a rule that is no longer holding them.
      return if outcome["type"] == "authorized"

      if outcome["type"] == "blocked" && outcome["reason"] == "rule"
        rule = outcome["rule"]
        predicate = rule.is_a?(String) ? nil : rule&.[]("predicate")

        return {
          kind: value_list_predicate?(predicate) ? :platform_block : :velocity_rule,
          charge_id: candidate.stripe_transaction_id,
          network_status: outcome["network_status"],
          risk_level: outcome["risk_level"],
          seller_message: outcome["seller_message"],
          predicate:,
          attempted_at: candidate.created_at,
        }
      end
    end

    # Reads left unmade mean an older refusal in the window may still stand. The two exits get
    # different copy because the agent's next move differs: a capped scan has attempts we never
    # looked at, a timed-out one may have nothing left to look at and just needs re-running.
    #
    # Time-out wins when a slow scan hits both, because then reads were also left unmade and a
    # re-run really can read further — and that copy already tells the agent to check Stripe too,
    # so it loses nothing the cap copy would have said.
    return { incomplete: true, truncated_by: :time_budget } if ran_out_of_time
    return { incomplete: true, truncated_by: :read_cap } if capped

    nil
  rescue StandardError => e
    # The unblock has already committed, so this read must never raise: report that the check could
    # not run rather than either failing the unblock or returning a nil that reads as "not blocked".
    Rails.logger.info("processor_rule_refusal: could not read charge for purchase #{id}: #{e.message}")
    { error: "could not read the processor outcome" }
  end

  # Copy for the two admin surfaces, kept here so they cannot drift apart.
  def processor_rule_refusal_note(refusal)
    return if refusal.blank?
    return "Could not check whether Stripe is still refusing this buyer — retry the check before promising anything." if refusal[:error].present?
    if refusal[:incomplete].present?
      if refusal[:truncated_by] == :time_budget
        return "Checked the buyer's most recent Stripe attempts and none of them was refused by our " \
               "rules, but the check ran out of time before reading them all — re-run it, and if the " \
               "buyer still fails, inspect their recent charges in Stripe before promising anything."
      end

      return "Checked the buyer's most recent Stripe attempts and none of them was refused by our " \
             "rules, but there were more attempts in the last day than this check reads — if the " \
             "buyer still fails, inspect their recent charges in Stripe before promising anything."
    end

    case refusal[:kind]
    when :platform_block
      "Stripe's latest refusal (#{refusal[:charge_id]}) was the block just cleared, not a separate " \
        "limit. Radar picks the removal up within a few minutes — have the buyer retry shortly."
    else
      "Stripe is still refusing this buyer on one of our risk rules (charge #{refusal[:charge_id]}, " \
        "#{refusal[:network_status]}), and there is nothing left for us to lift: it clears on its " \
        "own about a day after their first attempt, so do not promise an immediate retry."
    end
  end

  private def value_list_predicate?(predicate)
    return false if predicate.blank?

    PLATFORM_BLOCK_VALUE_LISTS.any? { |list| predicate.include?(list) }
  end

  # The same early returns as Purchase::Risk#check_for_past_fraudulent_ips.
  def checkout_ip_exempt?
    is_recurring_subscription_charge || free_purchase?
  end

  # The seller's IPs are left out on purpose: checkout never declines a buyer on a seller-only match.
  private def checkout_ip_values
    account_ips = self.class.checkout_account_ips_by_email(blockable_emails_if_fraudulent_transaction.map(&:downcase)).values.flatten
    [ip_address.presence, *account_ips].compact.uniq
  end

  private def buyer_blockable_values
    @_buyer_blockable_values ||= blockable_values_for([self, *sibling_buyer_purchases], extra_fingerprints: [recent_stripe_fingerprint], widened_emails: false)
  end

  # `widened_emails: false` keeps a sibling row's typed-in addresses out of the unblock set, and
  # is the default for anything that CLEARS blocks. A checkout, PayPal or gifter email is
  # unauthenticated text on a row — the buyer can put anyone's address there, and a gift row
  # legitimately carries the recipient's — and siblings are selected by `purchaser_id`, so
  # widening those would let an unblock deactivate a PlatformBlock earned by a different person.
  # Only `purchaser_email` is account-owned (it is delegated to the purchaser record), so that is
  # the one a sibling contributes; the acting row's own addresses stay in scope because the admin
  # is acting on it.
  #
  # Guids and card fingerprints ARE widened from siblings: they name a browser and a physical card,
  # not a string somebody typed. A browser can still be shared, so clearing a sibling guid can lift
  # a block a co-user earned — accepted deliberately, because the co-user's person-bound blocks
  # (email, card) stay put, renewed abuse re-earns the guid block via the velocity checks (once
  # the 24h support-unblock grace lapses), and withholding sibling guids is the never-expiring
  # stranded-block problem this widening fixes.
  private def blockable_values_for(purchases, extra_fingerprints: [], widened_emails: true)
    guids = Set.new
    emails = Set.new
    fingerprints = Set.new

    purchases.each do |purchase|
      guids << purchase.browser_guid
      emails.merge(
        if widened_emails || purchase == self
          [purchase.email, purchase.paypal_email, purchase.gifter_email, purchase.purchaser_email]
        else
          [purchase.purchaser_email]
        end
      )
      fingerprints << purchase.charge_processor_fingerprint
    end
    fingerprints.merge(extra_fingerprints)

    {
      PlatformBlock::TYPES[:browser_guid] => guids.compact_blank.to_a,
      PlatformBlock::TYPES[:email] => emails.compact_blank.to_a,
      PlatformBlock::TYPES[:charge_processor_fingerprint] => fingerprints.compact_blank.to_a,
    }.reject { |_, values| values.empty? }
  end

  # The buyer's other purchases, this one excluded: rows that resolved to the same account, plus
  # guest rows a second identifier ties to the buyer (see #corroborated_guest_purchases). Newest
  # first and capped per branch — a buyer with thousands of rows contributes no new identifiers
  # past the first few hundred, and an admin click must not turn into an unbounded scan.
  # Deliberately not memoized: #block_buyer! reads #recent_stripe_fingerprint through the
  # attr-blockable machinery, so a memo taken then would still be live at unblock time and hide
  # any purchase the buyer made in between.
  private def sibling_buyer_purchases
    account_purchases =
      if purchaser_id.present?
        Purchase.where(purchaser_id:).where.not(id:).order(id: :desc).limit(MAX_SIBLING_PURCHASES_FOR_UNBLOCK).to_a
      else
        []
      end

    account_purchases + corroborated_guest_purchases(account_purchases)
  end

  # The buyer's guest checkouts: same-email rows that resolved to no account at all. A checkout
  # email is unauthenticated — anyone can type anyone's address, and card testers do exactly that —
  # so sharing the email is NOT enough to call a guest row this buyer's: a tester checked out under
  # this buyer's address would otherwise get their own browser and card unblocked whenever an admin
  # unblocks the buyer. A guest row only counts when its card fingerprint matches a row we already
  # trust (this one, or an account-bound sibling): the fingerprint is derived from a physical card
  # in the buyer's hands, so it is the one corroborating identifier that is itself buyer-bound. A
  # browser guid match deliberately does NOT corroborate — a guid names a browser, and browsers are
  # shared. One hop only: a corroborated guest row does not corroborate further rows. Rows that
  # fail the bar contribute nothing here; #surviving_buyer_blocks surfaces them for a human.
  #
  # Same-email rows that resolved to a DIFFERENT account are excluded outright, corroborated or
  # not — those identifiers belong to that account's blocks, not this buyer's.
  private def corroborated_guest_purchases(account_purchases)
    trusted_fingerprints = [self, *account_purchases].map(&:charge_processor_fingerprint).compact_blank.to_set

    same_email_guest_purchases.select do |candidate|
      trusted_fingerprints.include?(candidate.charge_processor_fingerprint)
    end
  end

  private def same_email_guest_purchases
    return [] if email.blank?

    Purchase.where(email:, purchaser_id: nil).where.not(id:).order(id: :desc).limit(MAX_SIBLING_PURCHASES_FOR_UNBLOCK).to_a
  end

  def charge_processor_fingerprint
    stripe_charge_processor? ? stripe_fingerprint : card_visual
  end

  # Email and account are the buyer's own labels and reset with every alias or guest checkout, so
  # the card and browser are counted across every email and account too. IP stays out of the count:
  # it is shared behind NATs and carrier pools.
  def block_buyer_based_on_chargeback_count!
    chargebacked = Purchase.excluding_paypal_processor.where.not(chargeback_date: nil)

    email_cb_count = chargebacked.where(email: email).count
    purchaser_cb_count = purchaser_id.present? ? chargebacked.where(purchaser_id: purchaser_id).count : 0
    chargeback_count = [email_cb_count, purchaser_cb_count].max

    if chargeback_count >= MAX_BUYER_CHARGEBACKS_BEFORE_BLOCK && !buyer_blocked?
      return block_buyer!(
        blocking_user_id: GUMROAD_ADMIN_ID,
        comment_content: "Auto-blocked: buyer has #{chargeback_count} chargebacks (#{email_cb_count} by email, #{purchaser_cb_count} by account)"
      )
    end

    # A dispute also charges back the gift receiver row and bundle child rows, which share the
    # browser guid, so count only the charged purchase, not its gift or bundle legs.
    disputed_purchases = chargebacked.not_is_gift_receiver_purchase.not_is_bundle_product_purchase
    # Off Stripe, charge_processor_fingerprint is the masked card_visual, not the counted fingerprint.
    card_cb_count = stripe_charge_processor? && stripe_fingerprint.present? ? disputed_purchases.where(stripe_fingerprint:).count : 0
    guid_cb_count = browser_guid.present? ? disputed_purchases.where(browser_guid:).count : 0
    card_tripped = card_cb_count >= MAX_BUYER_CHARGEBACKS_BEFORE_BLOCK && !blocked_by_charge_processor_fingerprint?
    guid_tripped = guid_cb_count >= MAX_BUYER_CHARGEBACKS_BEFORE_BLOCK && !blocked_by_browser_guid?
    return unless card_tripped || guid_tripped

    block_by_charge_processor_fingerprint!(by_user_id: GUMROAD_ADMIN_ID) if card_tripped
    block_by_browser_guid!(by_user_id: GUMROAD_ADMIN_ID) if guid_tripped

    blocked = [("card" if card_tripped), ("browser" if guid_tripped)].compact.join(" and ")
    create_blocked_buyer_comments!(
      comment_content: "Auto-blocked #{blocked}: #{card_cb_count} chargebacks on this card, #{guid_cb_count} on this browser, across all emails and accounts"
    )
  end

  def pause_payouts_for_seller_based_on_chargeback_rate!
    return unless seller.present?
    outranking_sources = [User::PAYOUT_PAUSE_SOURCE_ADMIN, User::PAYOUT_PAUSE_SOURCE_SYSTEM]
    return if outranking_sources.include?(seller.payouts_paused_by_source)

    chargeback_stats = seller.lost_chargebacks_for_payout_gate
    chargeback_volume_percentage = chargeback_stats[:volume]
    return if chargeback_volume_percentage == "NA"

    volume_rate = chargeback_volume_percentage.to_f
    return warn_seller_about_chargeback_rate!(chargeback_volume_percentage) if volume_rate <= User::MAX_CHARGEBACK_RATE_ALLOWED_FOR_PAYOUTS

    # Flag and comment must land together — see the same note in Payment. Both automatic checks
    # write source "system", so the comment is the only thing that says which one holds this
    # account, and a gap between the two writes is a window where the hold is misattributed.
    #
    # The rate aggregate is slow enough for an admin to pause the account meanwhile, so re-check
    # the source on the locked row: relabelling that pause "system" would let
    # ReleaseChargebackRatePayoutPauseForSellerJob lift it once the rate recovers.
    hold_comment = seller.with_lock do
      next if outranking_sources.include?(seller.payouts_paused_by_source)

      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      seller.comments.create(
        content: "Payouts automatically paused due to chargeback rate (#{chargeback_volume_percentage}) exceeding #{User::MAX_CHARGEBACK_RATE_ALLOWED_FOR_PAYOUTS}% volume over the last #{User::PAYOUT_CHARGEBACK_RATE_WINDOW.inspect}.",
        comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
        author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
      )
    end
    return if hold_comment.nil? || !email_seller_about_chargeback_rate?

    # Most holds start without a warning: one dispute can take a small account far over the limit.
    ContactingCreatorMailer.chargeback_rate_hold_started(seller.id, chargeback_volume_percentage).deliver_later
  end

  # Called when a dispute (chargeback) lands on one of this seller's purchases.
  # If the seller's lifetime dispute rate — unique buyers with a standing chargeback
  # divided by unique buyers with settled successful purchases — crosses 1%, we force a
  # buyer-friendly refund policy on their
  # account: their seller-level refund policy is bumped to at least a 30-day money-back
  # guarantee and they can no longer pick "No refunds allowed" (the guard lives in
  # RefundPolicy's validation) until an admin clears the enforcement with
  # User#clear_refund_policy_enforcement!.
  #
  # Why: a large share of disputes are "credit_not_processed" — buyers who asked for a
  # refund, were stonewalled by a no-refunds policy, and went to their bank instead.
  # Forcing a refund path is cheaper for everyone than eating the chargeback + fee.
  def enforce_refund_policy_for_seller_based_on_dispute_rate!
    return unless seller.present?
    # Idempotent: once enforcement is on, a later dispute shouldn't re-bump the policy
    # or spam duplicate admin comments.
    return if seller.refund_policy_enforced?

    stats = seller.dispute_rate_stats
    # Volume gates: don't act on statistical noise from small accounts. Settled purchases
    # gate sales volume; the dispute gate counts distinct disputing buyers, so one buyer
    # disputing several installments of the same purchase can't clear it alone.
    return if stats[:settled_count] < User::MIN_SETTLED_PURCHASES_FOR_REFUND_POLICY_ENFORCEMENT
    return if stats[:disputing_buyers_count] < User::MIN_DISPUTING_BUYERS_FOR_REFUND_POLICY_ENFORCEMENT

    dispute_count_rate = stats[:rate]
    return if dispute_count_rate.nil? || dispute_count_rate <= User::MAX_DISPUTE_COUNT_RATE_ALLOWED_FOR_CUSTOM_REFUND_POLICY

    # All three writes happen together or not at all. If the flag were saved first and the
    # policy bump or audit comment then failed, the seller would be stuck marked as enforced
    # (the guard above skips retries) without the promised policy change or paper trail.
    # The chargeback pause shares users.flags and can land during the aggregate above.
    enforcement_comment = seller.with_lock do
      next if seller.refund_policy_enforced?

      seller.update!(refund_policy_enforced: true)

      # A "No refunds allowed" (0-day) policy is the one that drives buyers to their bank,
      # so bump it to the enforced minimum. Longer periods the seller already offers are fine.
      refund_policy = seller.refund_policy
      if refund_policy.present? && refund_policy.max_refund_period_in_days.zero?
        refund_policy.update!(
          max_refund_period_in_days: User::ENFORCED_MIN_REFUND_PERIOD_IN_DAYS,
          fine_print: nil,
        )
      end

      seller.comments.create!(
        content: "Refund policy enforcement applied: dispute rate #{format("%.1f%%", dispute_count_rate)} " \
                 "(#{stats[:disputing_buyers_count]} disputing buyers / #{stats[:settled_buyers_count]} unique buyers) exceeded " \
                 "#{User::MAX_DISPUTE_COUNT_RATE_ALLOWED_FOR_CUSTOM_REFUND_POLICY}% by count. Seller-level refund policy " \
                 "is now at least a #{User::ENFORCED_MIN_REFUND_PERIOD_IN_DAYS}-day money-back guarantee and " \
                 "\"No refunds allowed\" is unavailable until an admin clears the enforcement.",
        comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
        author_name: User::REFUND_POLICY_ENFORCEMENT_COMMENT_AUTHOR
      )
    end

    # Let the creator know their refund policy changed and why — a silent policy
    # change would be confusing and unfair. Enqueued after the transaction block
    # so the email can't go out if the enforcement writes roll back.
    ContactingCreatorMailer.refund_policy_enforced_notification(seller.id).deliver_later if enforcement_comment
  end

  # True when the person behind this purchase has a payment record that speaks for itself: several
  # settled purchases they actually paid for, none refunded, none under a standing dispute, and old
  # enough that a defrauded cardholder would have complained by now.
  #
  # Free purchases are excluded on purpose. They always succeed, so counting them would let anybody
  # mint the history that exempts them from the block below by downloading three free products.
  #
  # Whose history counts is the delicate part, and it is deliberately NOT "whoever this purchase
  # says it belongs to".
  #
  # The only identity we accept here is the card itself: a Stripe fingerprint is derived from the
  # card number, so a run of settled, undisputed purchases on it proves THIS CARD has paid us before
  # and nobody complained, and nothing a buyer types at checkout gets them somebody else's
  # fingerprint.
  #
  # Email addresses and accounts are not accepted, on a renewal either. An unauthenticated checkout
  # supplies its own email address, and purchase creation resolves an account from it
  # (Purchase::CreateService#set_purchaser_for) without ever proving the person owns it — an
  # unproven identity a subscription then persists as its own (`subscription.user`) and copies onto
  # every later charge (Subscription#build_purchase). So "this came from our records, not from this
  # request" is true of a renewal and still says nothing about who the buyer is: somebody can start
  # a membership under an established customer's address today and have a later renewal on a stolen
  # card inherit that customer's clean record. The card is the only provenance we have.
  #
  # The subscriber this exemption exists for — a long-standing member whose bank reissued their
  # card (gumroad-private#1480) — is still covered: the card on file that just declined is the
  # same card their previous renewals settled on, so its own history clears them.
  def buyer_has_clean_payment_history?
    return false if stripe_fingerprint.blank?

    Purchase.successful.non_free.not_fully_refunded.not_chargedback_or_chargedback_reversed
            .where(created_at: ..MIN_PURCHASE_AGE_FOR_CLEAN_HISTORY.ago)
            .where.not(id:)
            .where(stripe_fingerprint:)
            .limit(MIN_SUCCESSFUL_PURCHASES_FOR_CLEAN_HISTORY)
            .count >= MIN_SUCCESSFUL_PURCHASES_FOR_CLEAN_HISTORY
  end

  # Whether this refusal is the guest-side of #free_product_ip_address_is_not_blocked, the only
  # TEMPORARILY_BLOCKED_PRODUCT refusal that the seller signing in lifts. It cannot tell a guest
  # from a signed-in buyer: a guest who types an existing account's email still gets that account as
  # `purchaser` (Purchase::CreateService#set_purchaser_for). Callers must also require that the
  # request is unauthenticated, and must not key that on the typed-in email or `purchaser`, so the
  # response discloses nothing about who owns the product. Gift rows are left out: the receiver's
  # row never carries the seller's id, so signing in would not clear them.
  def owner_sign_in_lifts_product_block?
    error_code == PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT &&
      free_purchase? && !is_gift_sender_purchase? && !is_gift_receiver_purchase?
  end

  private
    # The caller passes the rate it just read: on a large catalog the aggregate takes too long to run twice.
    def warn_seller_about_chargeback_rate!(chargeback_volume_percentage)
      return if chargeback_volume_percentage.to_f < User::CHARGEBACK_RATE_WARNING_THRESHOLD
      return unless email_seller_about_chargeback_rate?

      warning_comment = seller.with_lock do
        next if seller.warned_about_chargeback_rate_since?(User::CHARGEBACK_RATE_WARNING_INTERVAL.ago)

        seller.comments.create!(
          content: "Warned by email: chargeback rate (#{chargeback_volume_percentage}) is close to the #{User::MAX_CHARGEBACK_RATE_ALLOWED_FOR_PAYOUTS}% volume limit over the last #{User::PAYOUT_CHARGEBACK_RATE_WINDOW.inspect}.",
          comment_type: Comment::COMMENT_TYPE_NOTE,
          author_name: User::CHARGEBACK_RATE_WARNING_COMMENT_AUTHOR
        )
      end

      ContactingCreatorMailer.chargeback_rate_warning(seller.id, chargeback_volume_percentage).deliver_later if warning_comment
    end

    # Card sales of a seller with Stripe Connect go straight to their own Stripe account, so a hold on
    # Gumroad payouts does not touch them.
    def email_seller_about_chargeback_rate?
      seller.account_active? && !seller.has_stripe_account_connected?
    end

    def recent_stripe_fingerprint
      [self, *sibling_buyer_purchases].select { |purchase| purchase.stripe_fingerprint.present? }.max_by(&:id)&.stripe_fingerprint
    end

    def blockable_emails_if_fraudulent_transaction
      [purchaser_email, paypal_email, email, gifter_email].compact_blank.uniq
    end

    [:purchaser_email, :paypal_email, :gifter_email, :email].each do |email_attribute|
      define_method("#{email_attribute}_domain") do
        send(email_attribute).presence && Mail::Address.new(send(email_attribute)).domain
      end
    end

    def blocked_by_email_domain_if_fraudulent_transaction?
      blocked_by_email_domain? || blocked_by_paypal_email_domain? || blocked_by_gifter_email_domain? || blocked_by_purchaser_email_domain?
    end

    def ban_fraudulent_buyer_browser_guid!
      return unless stripe_fingerprint

      recent_failures = countable_card_testing_failures.where(browser_guid:)
      return if distinct_card_count(recent_failures) < MAX_NUMBER_OF_FAILED_FINGERPRINTS
      return if buyer_has_clean_checkout_history?
      return if unblock_grace_active_for?(PlatformBlock::TYPES[:browser_guid], browser_guid)

      PlatformBlock.add!(object_type: PlatformBlock::TYPES[:browser_guid], object_value: browser_guid)
    end

    # A single fraud-flavoured decline from the card issuer used to platform-block everything we
    # knew about the person who attempted the payment: browser, emails, IP address and card. That is
    # the right response to somebody testing a stolen card; it is the wrong response to a
    # long-standing customer whose bank reissued their card, which is what the "lost card" and
    # "pickup card" codes almost always mean — and because we blocked the email and browser too,
    # those customers could not pay us with a replacement card either, so a renewal that should have
    # recovered by itself turned into a lost membership (gumroad-private#1480).
    #
    # Two guards stand in front of the block now:
    #
    #   1. Only the codes where the issuer is actually reporting card misuse count
    #      (PurchaseErrorCode::AUTO_BLOCK_ERROR_CODES). Lost/pickup declines still fail the charge,
    #      they just do not brand the buyer.
    #   2. A buyer with real successful payment history behind them is not blocked at all
    #      (#buyer_has_clean_payment_history?). Whatever the issuer reports, the right outcome is
    #      that they can put a new card in and carry on.
    #
    # And when we do block, we block the payment method only — see #block_buyer_payment_method!.
    def ban_buyer_on_fraud_related_error_code!
      failure_code = stripe_error_code || error_code
      return if PurchaseErrorCode::AUTO_BLOCK_ERROR_CODES.exclude?(failure_code)
      return if buyer_has_clean_payment_history?

      block_buyer_payment_method!
    end

    # Blocks the card this decline came in on, and — on a renewal, where the card is ours to look
    # up rather than the buyer's to claim — the card on file for the subscriber.
    #
    # Deliberately narrower than #block_buyer!: blocking the buyer's email, browser and IP takes
    # away the only route they have to fix the problem themselves (add a different card, pay
    # through PayPal), and there is no version of "your card was reported stolen" where we want to
    # stop the actual human from paying with a card that is fine. Somebody spraying many stolen
    # cards at us is still caught by the card-testing velocity checks (#ban_card_testers!,
    # #ban_fraudulent_buyer_browser_guid!), which do block the browser and the email once several
    # distinct cards have failed — unless that browser/email pair has clean checkout history
    # (#buyer_has_clean_checkout_history?), where only the per-card, IP and per-product limits apply.
    #
    # A renewal does not always carry a fingerprint of its own — a charge can fail before we ever
    # record one — so for a recurring charge we also block the card that renewal was charged on,
    # when we can prove which card that was (#subscription_card_fingerprint); when there is no
    # proof, we block nothing beyond the failed charge's own fingerprint.
    #
    # That card is deliberately NOT looked up from the email or the account on the purchase — see
    # #buyer_has_clean_payment_history? for why that identity cannot be trusted. Both
    # #recent_stripe_fingerprint and Subscription#credit_card_to_charge fall back to the account
    # owner's card, which can be a bystander's working card that a fingerprint-less renewal would
    # then get blocked platform-wide.
    def block_buyer_payment_method!
      block_by_charge_processor_fingerprint!
      block_by_subscription_card_fingerprint! if is_recurring_subscription_charge
    end

    # The fingerprint of the card this failed renewal was charged on — but only when the
    # subscription's own purchase records prove that card was already paying for it before this
    # attempt. Nil otherwise, including when there is no subscription.
    #
    # Read from this purchase's own `credit_card_id`, not from the subscription row: that column is
    # a snapshot taken when the renewal was built and charged, and nothing rewrites it afterwards,
    # while `subscription.credit_card_id` moves. A charge held for Strong Customer Authentication
    # can fail up to a quarter of an hour after it was attempted, so by the time this failure
    # callback runs the subscription row can already point at a different card — reading that would
    # block a card this charge never touched and leave the one that actually declined alone.
    #
    # The snapshot is not proof on its own either, because of where it can come from: when the
    # subscription holds no card of its own, both Subscription#build_purchase and
    # Purchase#load_chargeable_for_charging fall back to the card on the purchaser's account, and
    # that account can belong to somebody else (see #buyer_has_clean_payment_history?). So we also
    # require that an earlier purchase of this same subscription was charged successfully on the
    # same card — the subscription itself having paid us with it, in purchase rows nobody edits
    # later. A card appearing for the first time on the failed attempt gets no fallback block: a
    # genuine card-testing attempt records its own fingerprint anyway, and erring the other way
    # blocks a bystander's working card platform-wide.
    #
    # That earlier purchase must also be one money actually moved for. A renewal whose price came
    # out at zero — covered by a discount or credit — is still `successful` and still carries
    # whichever card was on file, though nothing was charged to it, so counting it would hand
    # provenance to a card that never paid us. `non_free` keeps the proof to charges that settled.
    def subscription_card_fingerprint
      return if credit_card_id.blank?
      return if subscription.blank?
      return unless subscription.purchases.successful.non_free.where.not(id:).exists?(credit_card_id:)

      credit_card&.stripe_fingerprint
    end

    def block_by_subscription_card_fingerprint!
      fingerprint = subscription_card_fingerprint
      return if fingerprint.blank?

      PlatformBlock.add!(object_type: PlatformBlock::TYPES[:charge_processor_fingerprint], object_value: fingerprint)
    end

    def suspend_buyer_on_fraudulent_card_decline!
      return if Feature.inactive?(:suspend_fraudulent_buyers)

      failure_code = stripe_error_code || error_code
      return unless failure_code == PurchaseErrorCode::CARD_DECLINED_FRAUDULENT
      return unless purchaser.present?
      return if purchaser.created_at < MAX_PURCHASER_AGE_FOR_SUSPENSION.ago
      return if purchaser.suspended?

      purchaser.flag_for_fraud!(author_name: "fraudulent_purchases_blocker") if purchaser.can_flag_for_fraud?
      purchaser.suspend_for_fraud!(author_name: "fraudulent_purchases_blocker") if purchaser.can_suspend_for_fraud?
    end

    def ban_card_testers!
      return unless stripe_fingerprint
      return if Feature.inactive?(:ban_card_testers)

      block_buyer_based_on_recent_failures!
      block_ip_address_based_on_recent_failures!
    end

    def block_buyer_based_on_recent_failures!
      recent_failures = countable_card_testing_failures
                          .where("email = ? or browser_guid = ?", email, browser_guid)
                          .where(created_at: CARD_TESTING_WATCH_PERIOD.ago..)

      return if distinct_card_count(recent_failures) < MAX_NUMBER_OF_FAILED_FINGERPRINTS
      return if buyer_has_clean_checkout_history?

      if unblock_grace_active?
        block_buyer_outside_unblock_grace!
        return
      end

      block_buyer!
    end

    # A support clear hands the buyer one clean retry, so the velocity rule leaves the values
    # support cleared alone and still blocks the ones it did not. The IP and card rules always fire.
    def block_buyer_outside_unblock_grace!
      block_by_ip_address!(expires_in: PlatformBlock::IP_ADDRESS_BLOCKING_DURATION_IN_MONTHS.months)
      block_by_charge_processor_fingerprint!
      block_by_recent_stripe_fingerprint!

      kept = { browser_guid: :browser_guid, email: :email, paypal_email: :email, gifter_email: :email, purchaser_email: :email }.filter_map do |attribute, object_type|
        value = public_send(attribute)
        next value if unblock_grace_active_for?(PlatformBlock::TYPES[object_type], value)

        send("block_by_#{attribute}!")
        nil
      end

      create_blocked_buyer_comments!(comment_content: "Buyer blocked; the #{UNBLOCK_GRACE_PERIOD.inspect} grace after a support unblock kept #{kept.uniq.compact_blank.join(", ")} unblocked")
    end

    # Grace is per identifier, never per buyer: support cleared specific values, so only those
    # values are left alone. A browser or email support did not clear still earns its block.
    def unblock_grace_key(object_type, value)
      "purchase_unblock_grace:#{object_type}:#{value.downcase}"
    end

    def unblock_grace_active_for?(object_type, value)
      return false if value.blank?

      $redis.exists?(unblock_grace_key(object_type, value))
    end

    def start_unblock_grace!
      values = buyer_blockable_values
      [PlatformBlock::TYPES[:email], PlatformBlock::TYPES[:browser_guid]].each do |object_type|
        values[object_type].to_a.each do |value|
          next if value.blank?

          $redis.setex(unblock_grace_key(object_type, value), UNBLOCK_GRACE_PERIOD.to_i, "1")
        end
      end
    end

    def unblock_grace_active?
      unblock_grace_active_for?(PlatformBlock::TYPES[:browser_guid], browser_guid) ||
        blockable_emails_if_fraudulent_transaction.any? { |address| unblock_grace_active_for?(PlatformBlock::TYPES[:email], address) }
    end

    # The velocity rules count DISTINCT fingerprints as a proxy for "how many different cards has
    # this person tried". Signal-free failures break that proxy: see CARD_TESTING_UNCOUNTED_*.
    #
    # The two lists are matched against different columns — a card decline writes
    # stripe_error_code and leaves error_code NULL, while our own outage codes write error_code
    # (see #failure_code, which reads `stripe_error_code || error_code`). Both comparisons must
    # survive NULL: `col NOT IN (...)` evaluates to NULL, not TRUE, when col is NULL, which would
    # silently drop every real decline from the count.
    #
    # Deliberately NOT scoped to Stripe: PayPal rows still count toward the buyer and IP rules,
    # which are the only thing standing between us and somebody cycling stolen PayPal accounts.
    # Their per-transaction token problem is fixed by counting them per wallet, not by hiding them.
    #
    # Restricted to the two processors that write a fingerprint we understand. A row with no
    # charge_processor_id is not evidence about any card, and counting it made ordinary test and
    # legacy rows trip the rule.
    def countable_card_testing_failures
      Purchase.countable_card_testing_failures
    end

    def distinct_card_count(relation)
      Purchase.distinct_card_count(relation)
    end

    # The velocity rules' version of #buyer_has_clean_payment_history?, which cannot be reused here:
    # the trigger IS several never-seen cards failing, so card-keyed history is empty by
    # construction. Provenance comes from the browser and the email together — either alone is
    # claimable, since an unauthenticated checkout types whatever address it likes and a guid is a
    # cookie a shared or reset device hands to the next person.
    def buyer_has_clean_checkout_history?
      return false if email.blank? || browser_guid.blank?

      Purchase.successful.non_free.not_fully_refunded.not_chargedback_or_chargedback_reversed
              .where(created_at: ..MIN_PURCHASE_AGE_FOR_CLEAN_HISTORY.ago)
              .where.not(id:)
              .where(email:, browser_guid:)
              .limit(MIN_SUCCESSFUL_PURCHASES_FOR_CLEAN_HISTORY)
              .count >= MIN_SUCCESSFUL_PURCHASES_FOR_CLEAN_HISTORY
    end

    def flag_seller_based_on_recent_failures!
      return if Feature.inactive?(:block_seller_based_on_recent_failures)
      return if IGNORED_ERROR_CODES.include?(error_code)
      return if seller.verified?

      failed_seller_purchases_watch_minutes,
      max_seller_failed_purchases_price_cents,
      seller_age_threshold_days = $redis.mget(
        RedisKey.failed_seller_purchases_watch_minutes,
        RedisKey.max_seller_failed_purchases_price_cents,
        RedisKey.seller_age_threshold_days
      )

      seller_age_threshold_days = seller_age_threshold_days.try(:to_i) || 730 # 2 years
      return if seller.created_at < seller_age_threshold_days.days.ago

      failed_seller_purchases_watch_minutes = failed_seller_purchases_watch_minutes.try(:to_i) || 60 # 1 hour
      max_seller_failed_purchases_price_cents = max_seller_failed_purchases_price_cents.try(:to_i) || 200_000 # $2000

      failed_seller_purchases = seller.sales.failed.with_stripe_fingerprint
                                       .where(created_at: failed_seller_purchases_watch_minutes.minutes.ago..)

      failed_price_cents = failed_seller_purchases.sum(:price_cents)
      if failed_price_cents > max_seller_failed_purchases_price_cents
        # NOTE (2026-07-01, Sahil): do NOT pause the seller's payouts here. A failed-purchase
        # burst is almost always an EXTERNAL card-tester spraying stolen cards at a popular
        # checkout — the seller is the VICTIM, and freezing their money is a terrible UX that
        # punishes the wrong party. Keep the detection, but make it purely INFORMATIONAL:
        # post to the #risk room (relayed to Telegram) for a human/agent to review, and leave
        # payouts untouched. A genuine self-funding seller is caught by the risk-queue review
        # flow (per-card buyer spread + seller-IP intersection), not by this blunt volume trip.
        #
        # Dedup guard: this runs on EVERY failed purchase, so once the cumulative volume crosses
        # the threshold every subsequent failure in the same window would re-fire. Skip if we've
        # already flagged this seller within the watch window — one comment + one #risk post per
        # burst, not one per failed charge.
        return if seller.comments.where(
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:recent_failed_purchases],
          created_at: failed_seller_purchases_watch_minutes.minutes.ago..
        ).exists?

        failed_price_amount = MoneyFormatter.format(failed_price_cents, :usd, no_cents_if_whole: true, symbol: true)

        seller.comments.create(
          content: "High volume of failed purchases (#{failed_price_amount} USD in #{failed_seller_purchases_watch_minutes} minutes) — flagged for review (payouts NOT paused).",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:recent_failed_purchases]
        )

        InternalNotificationWorker.perform_async(
          "risk",
          "Card-testing watch",
          "Seller #{seller.username || seller.external_id} (#{seller.email}) had #{failed_price_amount} in failed purchases in #{failed_seller_purchases_watch_minutes} minutes. Payouts were NOT paused — review for genuine self-funding vs. an external card-testing spray. Admin: #{seller.external_id}"
        )
      end
    end

    def block_ip_address_based_on_recent_failures!
      return if PlatformBlock.ip_address.active.find_by(object_value: ip_address).present?

      # Excludes the seller testing their own paid flow (gumroad-private#1755): several
      # self-purchases on new cards is the documented way to verify checkout, and it should not
      # arm a threshold meant for a stranger card-testing the storefront. Only a confirmed
      # `purchaser_id` match proves the seller made the purchase — a guest checkout's typed-in
      # email is unauthenticated and a card tester can set it to the seller's own address to
      # dodge the threshold entirely, so email alone must never exempt a row.
      recent_failures = countable_card_testing_failures
                          .where("ip_address = ?", ip_address)
                          .where(created_at: CARD_TESTING_IP_ADDRESS_WATCH_PERIOD.ago..)
                          .where("purchaser_id IS NULL OR purchaser_id != ?", seller.id)

      return if distinct_card_count(recent_failures) < MAX_NUMBER_OF_FAILED_FINGERPRINTS

      PlatformBlock.add!(
        object_type: PlatformBlock::TYPES[:ip_address],
        object_value: ip_address,
        expires_in: CARD_TESTING_IP_ADDRESS_BLOCK_DURATION,
      )
    end

    def block_purchases_on_product!
      return if Feature.inactive?(:block_purchases_on_product)
      return if IGNORED_ERROR_CODES.include?(error_code)

      card_testing_product_watch_minutes,
      max_number_of_failed_purchases,
      card_testing_product_block_hours,
      max_number_of_failed_purchases_in_a_row,
      failed_purchases_in_a_row_watch_days = $redis.mget(
        RedisKey.card_testing_product_watch_minutes,
        RedisKey.card_testing_product_max_failed_purchases_count,
        RedisKey.card_testing_product_block_hours,
        RedisKey.card_testing_max_number_of_failed_purchases_in_a_row,
        RedisKey.card_testing_failed_purchases_in_a_row_watch_days
      )

      card_testing_product_watch_minutes = card_testing_product_watch_minutes.try(:to_i) || 10
      max_number_of_failed_purchases = max_number_of_failed_purchases.try(:to_i) || 60
      card_testing_product_block_hours = card_testing_product_block_hours.try(:to_i) || 6
      max_number_of_failed_purchases_in_a_row = max_number_of_failed_purchases_in_a_row.try(:to_i) || 10
      failed_purchases_in_a_row_watch_days = failed_purchases_in_a_row_watch_days.try(:to_i) || 2

      countable_failures = link.sales
                               .failed
                               .not_subscription_or_original_purchase
                               .where("price_cents > 0")
                               .where("error_code NOT IN (?) OR error_code IS NULL", IGNORED_ERROR_CODES)
      failed_purchase_attempts_count = countable_failures.where(created_at: card_testing_product_watch_minutes.minutes.ago..).count

      recent_purchases_failed_in_a_row = record_product_failure_streak!(failed_purchases_in_a_row_watch_days)

      burst_tripped = failed_purchase_attempts_count >= max_number_of_failed_purchases
      streak_tripped = recent_purchases_failed_in_a_row >= max_number_of_failed_purchases_in_a_row
      return unless burst_tripped || streak_tripped

      # Skip only when every tripped count is one buyer on one card. A second email or fingerprint
      # still blocks. The streak's buyers are recorded as each failure is counted and cleared with it.
      return if sole_product_block?(
        countable_failures,
        burst_tripped:,
        streak_tripped:,
        watch_minutes: card_testing_product_watch_minutes
      )

      PlatformBlock.add!(
        object_type: PlatformBlock::TYPES[:product],
        object_value: link_id,
        expires_in: card_testing_product_block_hours.hours,
      )
    end

    def block_fraudulent_free_purchases!
      return if total_transaction_cents.nonzero?

      free_purchases_watch_hours,
      max_allowed_free_purchases_of_same_product,
      fraudulent_free_purchases_block_hours = $redis.mget(
        RedisKey.free_purchases_watch_hours,
        RedisKey.max_allowed_free_purchases_of_same_product,
        RedisKey.fraudulent_free_purchases_block_hours
      )

      free_purchases_watch_hours = free_purchases_watch_hours&.to_i || 4
      max_allowed_free_purchases_of_same_product = max_allowed_free_purchases_of_same_product&.to_i || 2
      fraudulent_free_purchases_block_hours = fraudulent_free_purchases_block_hours&.to_i || 24 # 1 day

      # Mirror the self-purchase exemption in #block_ip_address_based_on_recent_failures!: creators
      # download their own $0 product to check delivery. Only a confirmed `purchaser_id` match exempts
      # a row — a guest checkout's typed-in email does not prove ownership.
      recent_free_purchases_of_same_product = link.sales
                                                  .successful
                                                  .not_subscription_or_original_purchase
                                                  .where(total_transaction_cents: 0)
                                                  .where(ip_address:)
                                                  .where(created_at: free_purchases_watch_hours.hours.ago..)
                                                  .where("purchaser_id IS NULL OR purchaser_id != ?", link.user_id).count

      return if recent_free_purchases_of_same_product <= max_allowed_free_purchases_of_same_product

      # Keep the velocity stop on the repeated free-download source without denying unrelated paid
      # checkout for the seller, the product, or everyone sharing the guest's IP.
      PlatformBlock.add!(
        object_type: PlatformBlock::TYPES[:product_ip_address],
        object_value: free_product_ip_address_block_value,
        expires_in: fraudulent_free_purchases_block_hours.hours,
      )
    end

    def free_product_ip_address_is_not_blocked
      return unless free_purchase?
      return if link_id.blank? || ip_address.blank?
      # Mirror the counting exemption in #block_fraudulent_free_purchases!: a confirmed `purchaser_id`
      # match is the seller checking their own delivery. Their rows never arm this block, so a block
      # guests earned on the seller's own network must not hold the signed-in seller either.
      return if purchaser_id.present? && purchaser_id == link.user_id
      return if PlatformBlock.product_ip_address.active.find_by(object_value: free_product_ip_address_block_value).blank?
      # A gift receiver's row is $0 only because the gifter's row carries the payment. That row is
      # checked on its own (a 100%-off gift is still refused there), so a paid gift has no free
      # download here to stop, and refusing it would fail a paid checkout.
      return if receiver_row_of_a_paid_gift?

      self.error_code = PurchaseErrorCode::TEMPORARILY_BLOCKED_PRODUCT
      errors.add :base, "The transaction could not complete."
    end

    # A fresh query, deliberately not `gift_received.gifter_purchase`: loading it would cache the
    # still-in_progress gifter on the Gift that Purchase::CreateService shares with the charge path,
    # and Gift#everything_successful? would then halt after the buyer had been charged.
    def receiver_row_of_a_paid_gift?
      return false unless is_gift_receiver_purchase

      gifter_purchase_id = gift_received&.gifter_purchase_id
      return false if gifter_purchase_id.blank?

      gifter_purchase = Purchase.find_by(id: gifter_purchase_id)
      gifter_purchase.present? && !gifter_purchase.free_purchase?
    end

    def free_product_ip_address_block_value
      "#{link_id}:#{ip_address}"
    end

    def sole_buyer_failures?(failures)
      failures.distinct.limit(2).pluck(:email).size < 2 &&
        distinct_card_count(failures.with_stripe_fingerprint) < 2
    end

    def sole_product_block?(countable_failures, burst_tripped:, streak_tripped:, watch_minutes:)
      sole = true
      if burst_tripped
        sole &&= sole_buyer_failures?(countable_failures.where(created_at: watch_minutes.minutes.ago..))
      end
      sole &&= @product_streak_sole_buyer == true if streak_tripped
      sole
    end

    # One script so a concurrent success clears the count and identities together. An old host's bare
    # INCR leaves recorded behind count, or rebuilds count with its own EXPIRE; the sets are trusted
    # only while counters and deadlines match, and the deadline sits 1ms off so no EXPIRE can copy it.
    PRODUCT_STREAK_RECORD_SCRIPT = <<~LUA
      local count_key, emails_key, cards_key, recorded_key = KEYS[1], KEYS[2], KEYS[3], KEYS[4]
      local email, card = ARGV[1], ARGV[2]
      local ttl = tonumber(ARGV[3])
      local count = redis.call("INCR", count_key)
      local recorded
      if count == 1 then
        redis.call("DEL", emails_key, cards_key)
        redis.call("SET", recorded_key, 1)
        recorded = 1
      elseif redis.call("PEXPIRETIME", count_key) ~= redis.call("PEXPIRETIME", recorded_key) then
        redis.call("DEL", emails_key, cards_key)
        redis.call("SET", recorded_key, 0)
        recorded = 0
      else
        recorded = redis.call("INCR", recorded_key)
      end
      if redis.call("SCARD", emails_key) < 2 then
        redis.call("SADD", emails_key, email)
      end
      if card ~= "" and redis.call("SCARD", cards_key) < 2 then
        redis.call("SADD", cards_key, card)
      end
      local time = redis.call("TIME")
      local deadline = tonumber(time[1]) * 1000 + math.floor(tonumber(time[2]) / 1000) + ttl * 1000 - 1
      for _, key in ipairs(KEYS) do
        redis.call("PEXPIREAT", key, deadline)
      end
      return {count, recorded, redis.call("SCARD", emails_key), redis.call("SCARD", cards_key)}
    LUA

    PRODUCT_STREAK_CLEAR_SCRIPT = <<~LUA
      return redis.call("DEL", unpack(KEYS))
    LUA

    def record_product_failure_streak!(watch_days)
      count, recorded, emails, cards = failed_purchases_count_redis_namespace.eval(
        PRODUCT_STREAK_RECORD_SCRIPT,
        product_streak_redis_keys,
        [product_streak_email_identity, product_streak_card_identity.to_s, watch_days.days.to_i]
      ).map(&:to_i)
      @product_streak_sole_buyer = recorded == count && emails < 2 && cards < 2
      count
    end

    # Mirrors sole_buyer_failures?: emails compare case-insensitively like the column, and a PayPal
    # wallet is one card however many billing-agreement tokens it produced.
    def product_streak_email_identity
      "email:#{email.to_s.strip.downcase}"
    end

    def product_streak_card_identity
      return if stripe_fingerprint.blank?

      if charge_processor_id == PaypalChargeProcessor.charge_processor_id
        "wallet:#{card_visual.to_s.strip.downcase.presence || "token:#{stripe_fingerprint}"}"
      else
        "card:#{stripe_fingerprint}"
      end
    end

    def delete_failed_purchases_count
      failed_purchases_count_redis_namespace.eval(PRODUCT_STREAK_CLEAR_SCRIPT, product_streak_redis_keys, [])
    end

    def product_streak_redis_keys
      base = failed_purchases_count_redis_key
      [base, "#{base}:emails", "#{base}:cards", "#{base}:recorded"]
    end

    def failed_purchases_count_redis_key
      "product_#{link_id}"
    end

    def failed_purchases_count_redis_namespace
      @_failed_purchases_count_redis_namespace ||= Redis::Namespace.new(:failed_purchases_count, redis: $redis)
    end

    def create_blocked_buyer_comments!(blocking_user: nil, comment_content:, idempotency_key: nil)
      comment_params = { content: comment_content, comment_type: "note", author_id: blocking_user&.id || GUMROAD_ADMIN_ID }

      if comment_params[:content].blank?
        if blocking_user&.is_team_member?
          comment_params[:content] = "Buyer blocked by Admin (#{blocking_user.email})"
        elsif blocking_user.present?
          comment_params[:content] = "Buyer blocked by #{blocking_user.email}"
        else
          comment_params[:content] = "Buyer blocked"
        end
      end

      purchaser.comments.create!(comment_params.merge(purchase: self)) if purchaser.present?
      if idempotency_key
        comment_params[:idempotency_key] = idempotency_key
        comment_params[:radar_block_ids] = blocked_by_attributes.values.compact.filter_map do |block|
          block.id if Radar::ValueListSyncService.syncs?(block.object_type)
        end.uniq
      end
      comments.create!(comment_params)
    end
end
