# frozen_string_literal: true

# Refunds a single purchase for fraud as part of a bulk RefundAllForFraudWorker run.
#
# block_buyers: false (seller-fraud case) refunds without touching the buyer;
# true (buyer-fraud case) also blocks the buyer platform-wide. Already-refunded
# purchases (a race with a concurrent refund) return nil from the refund primitives
# and are treated as a clean skip — no blocking, no subscription side effects.
# Failures are reported to ErrorNotifier and re-raised so Sidekiq retries them.
#
# PayPal takes a refund from the seller's own connected account, and a fraud ring can empty or
# disconnect that account. A retry does not clear such a refusal, so it is noted on the purchase
# for a manual refund instead of raised.
#
# The refund primitives block the buyer only after the refund succeeds. When PayPal refuses the
# refund, or the retries run out, the buyer is blocked without it.
class RefundPurchaseForFraudWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  sidekiq_retries_exhausted do |job, _exception|
    purchase_id, admin_user_id, block_buyers = job.fetch("args")
    Purchase.find(purchase_id).block_buyer!(blocking_user_id: admin_user_id) if block_buyers
  end

  def perform(purchase_id, admin_user_id, block_buyers = false)
    purchase = Purchase.find(purchase_id)

    result =
      if block_buyers
        purchase.refund_for_fraud_and_block_buyer!(admin_user_id, skip_already_refunded: true)
      else
        purchase.refund_for_fraud!(admin_user_id, skip_already_refunded: true)
      end

    # nil means there was nothing left to refund (already refunded elsewhere) — a
    # clean skip. false means the refund failed with a purchase error; raise so the
    # failure is visible in Sentry and Sidekiq retries it.
    if result == false
      return record_paypal_refusal!(purchase, admin_user_id, block_buyers) if purchase.paypal_charge_processor? && purchase.refund_refused?

      raise "Bulk fraud refund failed for purchase #{purchase.external_id_numeric}: " \
            "#{purchase.errors.full_messages.presence&.to_sentence || "refund was not processed"}"
    end
  rescue StandardError => e
    ErrorNotifier.notify(e) do |event|
      event.add_metadata(:refund_all_for_fraud, {
                           purchase_id:,
                           admin_user_id:,
                           block_buyers:,
                         })
    end
    raise
  end

  private
    # Blocks before noting: if either write fails the job retries, and the note must not repeat.
    def record_paypal_refusal!(purchase, admin_user_id, block_buyers)
      reason = purchase.errors.full_messages.to_sentence
      purchase.block_buyer!(blocking_user_id: admin_user_id) if block_buyers
      purchase.comments.create!(
        content: "Fraud refund not made: PayPal refused it and it will not be retried. " \
                 "The buyer's money has to be returned in PayPal. Reason: #{reason}",
        comment_type: Comment::COMMENT_TYPE_NOTE,
        author_id: admin_user_id
      )
    end
end
