# frozen_string_literal: true

class FightDisputeJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default, lock: :until_executed

  CUSTOMER_COMMUNICATION_OMITTED_MESSAGE = "Submitted without the seller's customer communication file: it exceeds the processor's page limit."

  # Stripe charges $15 per evidence submission and returns it only when the dispute is won.
  MINIMUM_CONTESTED_AMOUNT_CENTS = 15_00

  # Below the minimum evidence is submitted only if the seller saved a response; seller-facing dispute copy reads this too.
  # An amount we cannot place in USD is contested, so a large dispute is never skipped on a guess.
  def self.below_contest_minimum?(disputable)
    amount = disputable.dispute_amount_usd_cents
    amount.present? && amount < MINIMUM_CONTESTED_AMOUNT_CENTS
  end

  def perform(dispute_id)
    dispute = Dispute.find(dispute_id)
    dispute_evidence = dispute.dispute_evidence
    return if dispute_evidence.resolved?
    # Exact comparison, not hours_left_to_submit_evidence or the rounded window: rounding closed
    # this gate up to 29 minutes before the real deadline. Nothing is forwarded before the window
    # closes even when the seller has already saved a statement: they keep the whole window to
    # revise it, and Stripe accepts one submission. The exception is a PayPal case whose own deadline
    # comes first: PayPal sets it only when it asks, after the seller's window has opened.
    return if DisputeEvidence.window_open?(dispute_evidence.seller_contacted_at) && !paypal_deadline_close?(dispute)

    disputable = dispute.disputable
    # A seller who saved their own evidence is always forwarded; only our default response is skipped.
    if self.class.below_contest_minimum?(disputable) && !dispute_evidence.seller_submitted?
      # Resolution first, email pushed before COMMIT (MailDeliveryJob does not wait for it): a failed resolution leaves no
      # email for the retry to repeat, and a push that raises rolls the resolution back. reliable_push! buffers a Redis
      # outage instead of raising, so that email is lost if the process dies before the buffer drains.
      DisputeEvidence.transaction do
        dispute_evidence.update_as_resolved!(
          resolution: DisputeEvidence::RESOLUTION_NOT_CONTESTED,
          error_message: "Not contested: disputed amount is below #{MINIMUM_CONTESTED_AMOUNT_CENTS / 100} USD and the seller supplied no evidence."
        )
        ContactingCreatorMailer.chargeback_not_contested(dispute.id).deliver_later
      end
      return
    end

    if disputable.charge_processor_transaction_id.blank?
      error_message = "Missing charge processor transaction ID on #{disputable.class.name}##{disputable.id}."
      ErrorNotifier.notify("FightDisputeJob: #{error_message} (dispute_id=#{dispute.id})")
      dispute_evidence.update_as_resolved!(
        resolution: DisputeEvidence::RESOLUTION_REJECTED,
        error_message:
      )
      return
    end

    omitted_fields = Array.wrap(disputable.fight_chargeback)
    if omitted_fields.include?(:customer_communication)
      dispute_evidence.update_as_resolved!(
        resolution: DisputeEvidence::RESOLUTION_SUBMITTED,
        error_message: CUSTOMER_COMMUNICATION_OMITTED_MESSAGE
      )
      ContactingCreatorMailer.chargeback_evidence_file_omitted(dispute.id).deliver_later
    else
      dispute_evidence.update_as_resolved!(resolution: DisputeEvidence::RESOLUTION_SUBMITTED)
    end
  rescue PaypalDisputeCase::NotAskedError => e
    # The row stays open, so FightDisputesJob comes back every hour until PayPal asks or the dispute ends.
    Rails.logger.info("FightDisputeJob: #{e.message} (dispute_id=#{dispute.id})")
  rescue PaypalDisputeCase::NotAcceptedError => e
    # We told the seller we would respond, so they hear at once that they have to. Same order as above:
    # a failed resolution leaves no email for the retry to repeat.
    DisputeEvidence.transaction do
      dispute_evidence.update_as_resolved!(
        resolution: DisputeEvidence::RESOLUTION_REJECTED,
        error_message: e.message.truncate(255)
      )
      ContactingCreatorMailer.paypal_dispute_response_not_sent(dispute.id).deliver_later if e.seller_must_respond?
    end
    ErrorNotifier.notify(e, context: { dispute_id: dispute.id }) if e.seller_must_respond?
  rescue ChargeProcessorInvalidRequestError => e
    if rejected?(e.message)
      dispute_evidence.update_as_resolved!(
        resolution: DisputeEvidence::RESOLUTION_REJECTED,
        error_message: e.message
      )
    elsif already_submitted?(e.message)
      # A retry after an update that reached Stripe but whose response never came back.
      dispute_evidence.update_as_resolved!(
        resolution: DisputeEvidence::RESOLUTION_SUBMITTED,
        error_message: e.message.truncate(255)
      )
      if e.omitted_evidence_fields.include?(:customer_communication)
        ContactingCreatorMailer.chargeback_evidence_file_omitted(dispute.id).deliver_later
      end
    else
      raise e
    end
  end

  private
    def paypal_deadline_close?(dispute)
      dispute.charge_processor_id == PaypalChargeProcessor.charge_processor_id && PaypalDisputeCase.new(dispute).deadline_close?
    end

    def rejected?(message)
      message.include?("This dispute is already closed")
    end

    def already_submitted?(message)
      message.include?("maximum number of evidence submissions")
    end
end
