# frozen_string_literal: true

# Backstop for disputes that Stripe has decided but we still hold as open.
#
# The outcome arrives in one webhook. When that event fails all its retries, nothing else ever looks at the
# dispute again: it stays formalized, and a creator who won it never gets the money back. This job reads the
# outcome from Stripe and runs the missed event again through the normal handler.
class RecordMissedStripeDisputeOutcomesJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low, lock: :until_executed
  include RecurringLockTtl
  recurring_lock_ttl max_attempt: 1.hour

  # Older disputes are left alone on purpose: correcting those ledgers needs a person's decision.
  LOOKBACK = 120.days

  # HandleStripeEventWorker gives up after roughly five hours, so by then no retry is coming.
  RETRIES_GRACE = 1.day

  def perform
    Dispute.where(state: "formalized", charge_processor_id: StripeChargeProcessor.charge_processor_id)
           .where(event_created_at: LOOKBACK.ago..RETRIES_GRACE.ago)
           .where.not(charge_processor_dispute_id: nil)
           .find_each do |dispute|
      record_missed_outcome(dispute)
    rescue => e
      ErrorNotifier.notify("RecordMissedStripeDisputeOutcomesJob: could not check dispute #{dispute.id}: #{e.class} #{e.message}")
    end
  end

  private
    def record_missed_outcome(dispute)
      # Only purchases and charges credit a creator.
      return unless dispute.disputable.is_a?(Purchase) || dispute.disputable.is_a?(Charge)
      # The money of these disputes never passes through Gumroad.
      return if dispute.disputable.merchant_account&.is_a_stripe_connect_account?

      stripe_dispute = Stripe::Dispute.retrieve({ id: dispute.charge_processor_dispute_id, expand: %w[charge balance_transactions] })
      event_type = missed_event_type(stripe_dispute)
      return if event_type.nil?

      ErrorNotifier.notify("RecordMissedStripeDisputeOutcomesJob: Stripe decided dispute #{dispute.id} (#{stripe_dispute.status}) but we never recorded it. Running #{event_type} again.")
      HandleStripeEventWorker.perform_async(
        {
          "id" => "missed_outcome_#{stripe_dispute.id}",
          "object" => "event",
          "type" => event_type,
          "created" => Time.current.to_i,
          "data" => {
            "object" => {
              "id" => stripe_dispute.id,
              "object" => "dispute",
              "charge" => stripe_dispute.charge.id,
              "status" => stripe_dispute.status
            }
          }
        }
      )
    end

    # The event the handler needs to record this outcome, or nil when Stripe has not decided or its own event may
    # still be retrying.
    def missed_event_type(stripe_dispute)
      balance_transactions = Array(stripe_dispute.balance_transactions)
      return if balance_transactions.any? { |transaction| transaction.created > RETRIES_GRACE.ago.to_i }

      case stripe_dispute.status
      when "lost"
        "charge.dispute.closed"
      when "won"
        # Without the reversal the disputed money is not back yet, so there is nothing to credit.
        return if balance_transactions.none? { |transaction| transaction.description.to_s.start_with?("Chargeback reversal") }

        stripe_dispute.charge.destination.present? ? "charge.dispute.funds_reinstated" : "charge.dispute.closed"
      end
    end
end
