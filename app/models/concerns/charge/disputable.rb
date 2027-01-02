# frozen_string_literal: true

module Charge::Disputable
  extend ActiveSupport::Concern
  include CurrencyHelper

  included do
    has_one :dispute

    def charge_processor
      is_a?(Charge) ? processor : charge_processor_id
    end

    def charge_processor_transaction_id
      return stripe_transaction_id unless is_a?(Charge)
      return processor_transaction_id if processor_transaction_id.present?

      disputed_purchases.one? ? disputed_purchases.first.stripe_transaction_id : nil
    end

    def purchase_for_dispute_evidence
      @_purchase_for_dispute_evidence ||= if multiple_purchases?
        purchases_with_a_refund_policy = disputed_purchases.select { _1.purchase_refund_policy.present? }
        subscription_purchases = disputed_purchases.select { _1.subscription.present? }
        subscription_purchases_with_a_refund_policy = purchases_with_a_refund_policy & subscription_purchases

        selected_purchases = subscription_purchases_with_a_refund_policy.presence
        selected_purchases ||= if dispute&.normalized_reason == Dispute::REASON_SUBSCRIPTION_CANCELED
          subscription_purchases.presence || purchases_with_a_refund_policy.presence
        else
          purchases_with_a_refund_policy.presence || subscription_purchases.presence
        end

        selected_purchases ||= disputed_purchases

        # Break the amount tie on id: `disputed_purchases` comes off an unordered `purchases.to_a`
        # and sort_by is not stable, so a tie at the maximum picked an arbitrary row between runs —
        # and this choice decides which purchase's facts go to the card network on a submission we
        # only get to make once. `to_i` because the column is nullable and a nil in the old sort
        # raised rather than ranking.
        selected_purchases.min_by { [-_1.total_transaction_cents.to_i, _1.id] }
      else
        disputed_purchases.first
      end
    end

    def first_product_without_refund_policy
      disputed_purchases.find { !_1.link.product_refund_policy_enabled? }&.link
    end

    def disputed_amount_cents
      is_a?(Charge) ? amount_cents : total_transaction_cents
    end

    # What the processor actually disputed, in canonical USD at this sale's own presentment rate.
    # nil when no amount was recorded or it is in a currency the sale has no rate for.
    def dispute_amount_usd_cents
      amount = dispute&.processor_amount_cents
      return if amount.nil?

      currency = dispute.processor_currency.to_s.downcase
      return amount if currency == Currency::USD

      presentment_total_cents = presentment_refundable_amount_cents.to_i
      return unless currency == presentment_currency.to_s.downcase && presentment_total_cents.positive?

      (amount * disputed_amount_cents.to_r / presentment_total_cents).round
    end

    # The disputed amount as it appears to everyone outside Gumroad's own accounting.
    #
    # Consumers are all human-facing, not machine-parsed: the seller chargeback notice /
    # chargeback-won / no-refund-policy emails, the buyer's dispute notice, the admin
    # chargeback alert, and the seller-facing dispute evidence page
    # (`DisputeEvidencePagePresenter#formatted_display_price`). It is NOT part of the
    # evidence payload submitted to Stripe — `fight_chargeback` builds that separately — so
    # a format change here cannot affect what a card network sees.
    #
    # It still needs the buyer's currency: the buyer's own bank statement, and the seller's
    # mental model of the sale, are both in the currency actually charged. Showing only our
    # canonical USD figure makes a €18.74 dispute look like a $20 one to everybody reading
    # these emails. Show the presentment amount when this charge has one, keeping the
    # canonical figure alongside it so our books stay traceable (gumroad-private#1328 A5).
    def formatted_disputed_amount
      canonical = formatted_dollar_amount(disputed_amount_cents)
      presentment_cents = presentment_refundable_amount_cents
      currency = presentment_currency
      return canonical if presentment_cents.blank? || currency.blank?

      presentment = StripeChargeProcessor.format_charge_presentment_amount(presentment_cents, currency, no_cents_if_whole: false)
      "#{presentment} (#{canonical})"
    end

    # The processor's own disputed amount, formatted like formatted_disputed_amount, but only when it
    # differs from the sale's (a partial or rolled-up dispute). The contest minimum reads this amount.
    def formatted_processor_dispute_amount
      usd_cents = dispute_amount_usd_cents
      return if usd_cents.nil? || usd_cents == disputed_amount_cents

      canonical = formatted_dollar_amount(usd_cents)
      currency = dispute.processor_currency.to_s.downcase
      return canonical if currency == Currency::USD

      presentment = StripeChargeProcessor.format_charge_presentment_amount(dispute.processor_amount_cents, currency, no_cents_if_whole: false)
      "#{presentment} (#{canonical})"
    end

    def customer_email
      purchase_for_dispute_evidence.email
    end

    def disputed_purchases
      is_a?(Charge) ? purchases.to_a : [self]
    end

    # A combined charge can also hold free trials and preorder authorizations. The buyer paid
    # nothing for them, so a dispute must not move the seller's balance for them.
    def charged_in_dispute?(purchase)
      charged_purchases.any? { _1.id == purchase.id }
    end

    def multiple_purchases?
      disputed_purchases.count > 1
    end

    def dispute_balance_date
      purchase_for_dispute_evidence.succeeded_at.to_date
    end

    def mark_as_disputed!(disputed_at:)
      is_a?(Charge) ? update!(disputed_at:) : update!(chargeback_date: disputed_at)
    end

    def mark_as_dispute_reversed!(dispute_reversed_at:)
      is_a?(Charge) ? update!(dispute_reversed_at:) : update!(chargeback_reversed: true)
    end

    def mark_as_dispute_not_reversed!
      # Charge grain only: the Purchase grain is cleared inside the disputed_purchases loop, which
      # enforces the PayPal carve-out precedence this method does not know about. Anything that
      # later claws back the win's credits must run BEFORE that clear —
      # Purchase#seller_balance_update_eligible? requires the flag, so the debit API refuses the
      # purchase once it is false.
      update!(dispute_reversed_at: nil)
    end

    def disputed?
      is_a?(Charge) ? disputed_at.present? : chargeback_date.present?
    end

    def build_flow_of_funds(event_flow_of_funds, purchase)
      multiple_purchases? ?
          purchase.build_flow_of_funds_from_combined_charge(event_flow_of_funds) :
          event_flow_of_funds
    end
  end

  def handle_event_dispute_formalized!(event)
    unless disputed_purchases.any?(&:successful?)
      ErrorNotifier.notify("Invalid charge event received for failed #{self.class.name} #{external_id} - " \
                      "received reversal notification with ID #{event.charge_event_id}")
      return
    end

    # Read before the line below can fill it in with the full sale.
    processor_disputed_amount = event.flow_of_funds&.issued_amount
    if event.flow_of_funds.nil? && event.charge_processor_id != StripeChargeProcessor.charge_processor_id
      event.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -disputed_amount_cents)
    end

    dispute = find_or_build_dispute(event)

    if dispute.formalized? && dispute.formalized_side_effects_finished_at.nil?
      # The first webhook attempt marked the dispute formalized but crashed partway through
      # the side effects (balance decrement, payout pause, notifications). The processor
      # re-delivers the webhook; resume the remaining work instead of skipping it.
      # Every step inside is guarded so already-completed work is not applied twice.
      perform_dispute_formalized_side_effects!(event, dispute)
      return
    end

    if dispute.lost? && dispute.formalized_side_effects_finished_at.nil?
      # The close arrived before the withdrawal. Some networks (Discover is one) take the funds
      # only when the dispute is lost, so Stripe sends `charge.dispute.closed` and
      # `charge.dispute.funds_withdrawn` within the same second, and the close can be handled
      # first: it builds the dispute and moves it straight to lost. Without this branch the
      # withdrawal then reads as a replay and returns, so the processor keeps the money while
      # the seller's balance is never debited and the sale keeps no chargeback flag
      # (gumroad-private#2502: a $500 Discover sale, $434.70 short for ten months).
      book_withdrawal_for_lost_dispute!(event, dispute, processor_disputed_amount)
      return
    end

    unless dispute.initiated? || dispute.created?
      # The dispute is already past its initial state AND its side effects finished (or it has
      # since been won/lost), which means this event is a replay — the payment processor
      # re-delivers the webhook when an earlier attempt failed partway through. Refund-policy
      # enforcement is enqueued late in the first attempt (after the dispute is marked
      # formalized), so a failure at that point — say, a Redis outage during the Sidekiq
      # enqueue — would otherwise leave the seller's enforcement check unscheduled forever,
      # because the replay returns here without reaching that code. Re-enqueueing on every
      # replay is safe: the job no-ops once the seller is already enforced (or doesn't cross
      # the dispute-rate thresholds), so duplicates do nothing.
      disputed_purchases.each { |purchase| EnforceRefundPolicyForSellerJob.perform_async(purchase.id) }
      return
    end

    mark_as_disputed!(disputed_at: event.created_at)

    disputed_purchases.each do |purchase|
      # A replay that crashed after creating this event but before mark_formalized! re-enters
      # this normal path (the dispute is still in its initial state), so skip purchases that
      # already have their chargeback event to avoid duplicate analytics rows.
      next if Event.where(purchase_id: purchase.id, event_name: "chargeback").exists?

      purchase_event = Event.where(purchase_id: purchase.id, event_name: "purchase").last
      if purchase_event.present?
        Event.create(
          event_name: "chargeback",
          purchase_id: purchase_event.purchase_id,
          browser_fingerprint: purchase_event.browser_fingerprint,
          ip_address: purchase_event.ip_address
        )
      end
    end

    # The contest threshold reads this: a partial dispute is below the sale, a rolled-up one above it.
    if processor_disputed_amount.present? && eligible_for_dispute_evidence?
      dispute.processor_amount_cents = -processor_disputed_amount.cents
      dispute.processor_currency = processor_disputed_amount.currency
    end
    dispute.mark_formalized!

    perform_dispute_formalized_side_effects!(event, dispute)
  end

  def resolve_pending_dispute_evidence_if_any!(error_message)
    evidence = dispute.dispute_evidence
    return if evidence.nil? || evidence.resolved?

    evidence.update_as_resolved!(
      resolution: DisputeEvidence::RESOLUTION_REJECTED,
      error_message:
    )
  end

  def handle_event_dispute_won!(event)
    unless disputed_purchases.any?(&:successful?)
      ErrorNotifier.notify("Invalid charge event received for failed #{self.class.name} #{external_id} - " \
                      "received reversal won notification with ID #{event.charge_event_id}")
      return
    end

    unless disputed?
      ErrorNotifier.notify("Invalid charge event received for successful #{self.class.name} #{external_id} - " \
                      "received reversal won notification with ID #{event.charge_event_id} but was not disputed.")
      return
    end

    if event.flow_of_funds.nil? && event.charge_processor_id != StripeChargeProcessor.charge_processor_id
      event.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, disputed_amount_cents)
    end

    dispute = find_or_build_dispute(event)

    # One transaction for the dispute state, the flags and the seller's credit: by now the processor
    # has already paid the seller, and a raise after mark_won! had committed would make every
    # redelivery die on InvalidTransition, so the credit would never be booked.
    ActiveRecord::Base.transaction do
      # Two events can report the same returned money at once. The second one waits here, then finds the
      # dispute won and raises instead of crediting the seller again.
      dispute.lock! if dispute.persisted?
      dispute.mark_won!
      mark_as_dispute_reversed!(dispute_reversed_at: event.created_at)

      disputed_purchases.each do |purchase|
        purchase.update!(chargeback_reversed: true)
        purchase.mark_giftee_purchase_as_chargeback_reversed if purchase.is_gift_sender_purchase

        purchase.mark_product_purchases_as_chargeback_reversed!

        next if purchase.refunded?
        next unless charged_in_dispute?(purchase)

        flow_of_funds = build_flow_of_funds(event.flow_of_funds, purchase)
        purchase.create_credit_for_dispute_won!(flow_of_funds)
      end
    end

    # Runs after the commit: a failure to restart a membership must not undo the seller's credit.
    disputed_purchases.each do |purchase|
      # Read the purchase's own subscription: a seller converting a membership to a one-off flips
      # link.is_recurring_billing for every past sale, live ones included.
      #
      # Skip installment plans, and skip anything already ended: resubscribe! does not clear
      # ended_at, so it would announce a restart that leaves the subscription non-alive.
      #
      # Skip a dispute the buyer's bank decided for the buyer: returned money must not start charging them again.
      restart_allowed = !event.extras.try(:[], :returned_after_loss)
      subscription = Subscription.find_by(id: purchase.subscription_id)
      if restart_allowed && subscription.present? && !subscription.is_installment_plan? && !subscription.ended?
        logger.info("Chargeback event won; re-activating subscription: #{subscription.id}")
        terminated_or_scheduled_for_termination = subscription.termination_date.present?
        subscription.resubscribe!
        subscription.send_restart_notifications!(Subscription::ResubscriptionReason::PAYMENT_ISSUE_RESOLVED) if terminated_or_scheduled_for_termination
      end

      unless purchase.refunded?
        purchase.enqueue_update_sales_related_products_infos_job
        PostToPingEndpointsWorker.perform_in(5.seconds, purchase.id, purchase.url_parameters, ResourceSubscription::DISPUTE_WON_RESOURCE_NAME)
      end
    end

    ContactingCreatorMailer.chargeback_won(dispute.id).deliver_later unless disputed_purchases.all?(&:refunded?)

    resolve_pending_dispute_evidence_if_any!("Dispute closed (won) before evidence was submitted.")
  end

  def handle_event_dispute_lost!(event)
    dispute = find_or_build_dispute(event)

    # One transaction: a raise mid-loop must roll back mark_lost! too, otherwise the processor's
    # redelivery dies on InvalidTransition with sibling purchases only partially reconciled.
    ActiveRecord::Base.transaction do
      dispute.mark_lost!

      # PayPal can resolve a dispute as non-seller-favour while only partially refunding the buyer
      # (e.g. INCORRECT_AMOUNT settled with a partial refund). The purchase stays successful and
      # partially_refunded, so the chargeback flag set at formalization must be lifted to restore access.
      # Scoped to PayPal because Stripe-lost disputes pull the full disputed amount via the bank,
      # so a pre-dispute partial refund there does not mean the buyer is net-paying.
      disputed_purchases.each do |purchase|
        if paypal_partial_refund_carve_out?(purchase)
          purchase.update!(chargeback_reversed: true)
          purchase.mark_giftee_purchase_as_chargeback_reversed if purchase.is_gift_sender_purchase
          purchase.mark_product_purchases_as_chargeback_reversed!
          next
        end

        # A dispute can transition won => lost (the state machine permits it, and 727 rows in
        # production have taken that path). Nothing else clears the flag, so without this the
        # purchase keeps reading "the chargeback was reversed" after we lost: the buyer keeps
        # library access and the seller's payout skips the chargeback gate.
        next unless purchase.chargeback_reversed?

        purchase.update!(chargeback_reversed: false)
        purchase.mark_giftee_purchase_as_not_chargeback_reversed if purchase.is_gift_sender_purchase
        purchase.mark_product_purchases_as_not_chargeback_reversed!
      end

      mark_as_dispute_not_reversed! if is_a?(Charge) && dispute_reversed_at.present?

      resolve_pending_dispute_evidence_if_any!("Dispute closed (lost) before evidence was submitted.")
    end

    if Feature.active?(:lost_dispute_email, seller)
      ContactingCreatorMailer.chargeback_lost(dispute.id).deliver_later
    elsif first_product_without_refund_policy.present?
      ContactingCreatorMailer.chargeback_lost_no_refund_policy(dispute.id).deliver_later
    end
  end

  def paypal_partial_refund_carve_out?(purchase)
    purchase.charge_processor_id == PaypalChargeProcessor.charge_processor_id &&
      purchase.successful? &&
      !purchase.stripe_refunded &&
      purchase.stripe_partially_refunded
  end

  # Resolve the dispute for this event by the PROCESSOR's case identity first, falling back to
  # this disputable's has_one only when no such row exists.
  #
  # The has_one alone is not a stable identity. Charge::Chargeable.find_by_stripe_event resolves
  # a combined charge's processor transaction id to the Charge before the Purchase, so a case
  # formalized when the resolver returned the Purchase and closed after it returned the Charge
  # would find a nil has_one on the Charge and build a SECOND row for one processor case — the
  # original staying `formalized` forever while its twin went terminal. Anything keyed on the
  # local row (the formalized side-effect marker, the mailers, the evidence uniqueness index)
  # is bypassed the same way. Keying on the case makes the record an event updates independent
  # of which object the resolver happened to return.
  #
  # The found row is attached to the in-memory association only; its purchase_id / charge_id are
  # left alone, so this never reparents a historical dispute — it only makes `dispute` in this
  # request point at the row the event is actually about.
  def find_or_build_dispute(event)
    return dispute if dispute.present?

    existing = find_dispute_by_processor_case(event)
    if existing.present?
      association(:dispute).target = existing
      return existing
    end

    self.dispute = build_dispute(
      charge_processor_id: charge_processor,
      charge_processor_dispute_id: event.extras.try(:[], :charge_processor_dispute_id),
      reason: event.extras.try(:[], :reason),
      event_created_at: event.created_at,
    )
  end

  # Blank processor dispute ids cannot form a case key — every Braintree row and a block of
  # legacy PayPal rows have none — so they always fall through to the has_one.
  def find_dispute_by_processor_case(event)
    processor_dispute_id = event.extras.try(:[], :charge_processor_dispute_id)
    return if processor_dispute_id.blank?

    Dispute.where(charge_processor_id: charge_processor, charge_processor_dispute_id: processor_dispute_id)
           .where(purchase_id: disputed_purchase_ids)
           .order(:id)
           .first
  end

  # The purchases this disputable covers, plus — when it is a Charge — nothing else: a case's
  # older twin is always purchase-grain, hanging off one of the charge's own purchases. Scoping
  # to them keeps the lookup from matching an unrelated seller's row should a processor ever
  # reuse a dispute id.
  def disputed_purchase_ids
    disputed_purchases.map(&:id)
  end

  def create_dispute_evidence_if_needed!
    return dispute.dispute_evidence if dispute.dispute_evidence.present?
    return unless disputed?
    return unless eligible_for_dispute_evidence? || gumroad_responds_to_paypal_dispute?

    DisputeEvidence.create_from_dispute!(dispute)
  end

  def eligible_for_dispute_evidence?
    charge_processor == StripeChargeProcessor.charge_processor_id
  end

  # Reads the live case from PayPal, so ask only when about to open the seller's evidence window.
  def gumroad_responds_to_paypal_dispute?
    charge_processor == PaypalChargeProcessor.charge_processor_id && PaypalDisputeCase.new(dispute).can_respond?
  end

  def fight_chargeback
    dispute_evidence = dispute.dispute_evidence

    ChargeProcessor.fight_chargeback(charge_processor, charge_processor_transaction_id, dispute_evidence,
                                     merchant_account:)
  end

  private
    # Everything that must happen after a dispute is formalized: seller balance decrement,
    # subscription cancellation, chargeback flags, payout pause, buyer block, notifications.
    # Runs on the first delivery and again on webhook replay if a previous attempt crashed
    # before writing formalized_side_effects_finished_at, so each step is either guarded here
    # or idempotent on its own.
    def perform_dispute_formalized_side_effects!(event, dispute)
      apply_chargeback_to_disputed_purchases!(event, dispute)

      dispute_evidence = create_dispute_evidence_if_needed!
      # Claim rather than check-then-stamp: CreateMissingDisputeEvidenceJob opens the same window
      # once a formalization looks abandoned, and it backdates the stamp to beat the processor's
      # cutoff. Claiming keeps whichever window was opened first, so a re-delivery arriving after
      # that sweep cannot extend the seller's deadline past the point evidence is still accepted.
      dispute_evidence.claim_seller_contacted_window! if dispute_evidence.present?

      # Ask for the seller's side only while the form behind the notice would still take it, and
      # only while there are whole hours left to quote them: the notice's own body promises "in the
      # next N hours", so a window with none left would ask for information against a "0 hours"
      # deadline. The submitted and resolved conditions are the controller's; the hours test is not
      # — check_if_needs_redirect lets an elapsed window through until FightDisputesJob resolves the
      # row, and that imminent submission is what the notice must not invite a race with.
      #
      # All three shapes are reachable on a re-delivery, because losing the claim above does not
      # stop this path: CreateMissingDisputeEvidenceJob may have opened this window hours earlier
      # and backdated it past its own end, or had the evidence answered and submitted before the
      # re-delivery arrived. A dispute with no evidence row (PayPal, when the seller
      # answers it there) still gets the plain notice, as it always has.
      #
      # Read the columns rather than #reload: claim_seller_contacted_window! writes through
      # update_all and leaves this object stale, and reloading it here would reset the attachment
      # associations the evidence row was just built with.
      stamped_at, resolved_at =
        dispute_evidence && DisputeEvidence.where(id: dispute_evidence.id)
                                           .pick(:seller_contacted_at, :resolved_at)
      notice_worth_sending = DisputeEvidence.notice_worth_sending?(
        seller_contacted_at: stamped_at, resolved_at:
      )
      reminder_worth_scheduling = DisputeEvidence.accepting_evidence?(
        seller_contacted_at: stamped_at, resolved_at:
      )

      # No per-step guards from here down: the completion marker written at the end prevents
      # any re-delivery from reaching this code, except for a crash inside the tiny window
      # between these enqueues and the marker write — that degrades to at-least-once
      # email/webhook delivery, which is normal for crash-retry semantics.
      ContactingCreatorMailer.chargeback_notice(dispute.id).deliver_later if notice_worth_sending
      DisputeEvidence.schedule_due_soon_reminder(
        dispute_id: dispute.id,
        seller_contacted_at: stamped_at,
        resolved_at:
      ) if reminder_worth_scheduling
      AdminMailer.chargeback_notify(dispute.id).deliver_later
      CustomerLowPriorityMailer.chargeback_notice_to_customer(dispute.id).deliver_later(wait: 5.seconds)

      disputed_purchases.each do |purchase|
        # Check for low balance and put the creator on probation
        LowBalanceFraudCheckWorker.perform_in(5.seconds, purchase.id)

        PostToPingEndpointsWorker.perform_in(5.seconds, purchase.id, purchase.url_parameters, ResourceSubscription::DISPUTE_RESOURCE_NAME)
      end

      FightDisputeJob.perform_async(dispute.id) if dispute_evidence.present?

      # PayPal Connect: answer with our delivery record where PayPal lets us. A case often only
      # opens to supporting info once it moves to review, so look again a week later; the job's
      # own claim keeps the note to one submission.
      if charge_processor == PaypalChargeProcessor.charge_processor_id
        SubmitPaypalDisputeEvidenceJob.perform_in(10.minutes, dispute.id)
        SubmitPaypalDisputeEvidenceJob.perform_in(7.days, dispute.id)
      end

      # Completion marker: a replayed webhook only re-runs these side effects while this is nil.
      dispute.update!(formalized_side_effects_finished_at: Time.current)
    end

    # The ledger and flag half of formalization: seller balance decrement, subscription
    # cancellation, chargeback flags, refund-policy enforcement, buyer block, payout pause.
    # Every step is replay-safe on its own (see the comments inside).
    # A withdrawal for a dispute that is already lost books the money and the flags only. The
    # case is closed, so there is no evidence to gather, no window to offer the seller and nothing
    # for FightDisputeJob to submit; the lost handler already sent the closing mail. The state
    # stays `lost` (mark_formalized! does not leave a terminal state), so formalized_at is written
    # as a column to record when the funds left.
    def book_withdrawal_for_lost_dispute!(event, dispute, processor_disputed_amount)
      mark_as_disputed!(disputed_at: event.created_at) unless disputed?

      attributes = {}
      attributes[:formalized_at] = event.created_at if dispute.formalized_at.nil?
      if processor_disputed_amount.present? && eligible_for_dispute_evidence? && dispute.processor_amount_cents.nil?
        attributes[:processor_amount_cents] = -processor_disputed_amount.cents
        attributes[:processor_currency] = processor_disputed_amount.currency
      end
      dispute.update!(attributes) if attributes.any?

      apply_chargeback_to_disputed_purchases!(event, dispute)

      AdminMailer.chargeback_notify(dispute.id).deliver_later
      dispute.update!(formalized_side_effects_finished_at: Time.current)
    end

    def apply_chargeback_to_disputed_purchases!(event, dispute)
      disputed_purchases.each do |purchase|
        # Replay-safe without a guard here: decrement_balance_for_refund_or_chargeback! checks
        # seller_balance_update_eligible? internally and returns early once the purchase already
        # has a purchase_chargeback_balance, so a replay never debits the seller twice.
        if charged_in_dispute?(purchase)
          flow_of_funds = build_flow_of_funds(event.flow_of_funds, purchase)
          purchase.decrement_balance_for_refund_or_chargeback!(flow_of_funds, dispute:)
        end

        # Read the purchase's own subscription: a seller converting a membership to a one-off flips
        # link.is_recurring_billing for every past sale, live ones included.
        #
        # Installment plans must stay out: installment_plans_cannot_be_cancelled_by_buyer rejects
        # the by_buyer cancel below, and raising here would strand every later side effect
        # (payout pause, dispute evidence, FightDisputeJob) on every webhook redelivery.
        subscription = Subscription.find_by(id: purchase.subscription_id)
        subscription = nil if subscription&.is_installment_plan?
        # Only cancel a live subscription: re-cancelling one that a previous attempt already
        # deactivated would re-fire the cancellation webhooks and customer emails on replay.
        # The review exclusion stays inside this guard because it is tied to the cancellation.
        if subscription.present? && subscription.deactivated_at.nil?
          subscription.cancel_effective_immediately!(by_buyer: true)
          subscription.original_purchase.update!(should_exclude_product_review: true) if subscription.should_exclude_product_review_on_charge_reversal?
        end

        purchase.enqueue_update_sales_related_products_infos_job(false)
        purchase.mark_giftee_purchase_as_chargeback if purchase.is_gift_sender_purchase

        # No replay guard needed for these writes: the same event always carries the same
        # date and reason, so rewriting them is a no-op.
        purchase.chargeback_date = event.created_at
        purchase.chargeback_reason = event.extras.try(:[], :reason)
        purchase.save!

        purchase.mark_product_purchases_as_chargedback!

        # Enforcement runs as a background job rather than inline: the dispute was already
        # marked formalized above, so an inline failure here would otherwise be skipped on
        # webhook retry. The job gets its own Sidekiq retries and the enforcement method is
        # idempotent.
        EnforceRefundPolicyForSellerJob.perform_async(purchase.id)
        # Idempotent (it recomputes from current data and re-applies the same state), so a replay
        # can safely call it again.
        purchase.block_buyer_based_on_chargeback_count!
      end
    ensure
      # The gate reads a seller-level ratio whose trailing-window aggregate takes ~90s on a
      # large catalog: run it once per seller, after every purchase above is marked charged
      # back, rather than once per purchase. `ensure` so a purchase raising partway cannot
      # defer the hold behind the rest of this method.
      disputed_purchases.uniq(&:seller_id).each do |purchase|
        purchase.pause_payouts_for_seller_based_on_chargeback_rate!
      end
    end
end
