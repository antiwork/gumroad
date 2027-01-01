# frozen_string_literal: true

# Blocks a buyer platform-wide after a fraud refund, for the buyer-fraud case of
# RefundAllForFraudWorker. Idempotent per refund job id: a replay with the block's note
# already present re-enqueues the Radar adds of the blocks the note names instead of
# blocking again.
#
# block_buyer! writes several PlatformBlock rows under the purchase lock, and a second
# fraud-refund run for the same buyer can deadlock with it on the platform_blocks unique
# index (Sentry GUMROAD-2KT family). InnoDB rolls the whole transaction back, so the retry
# wraps the transaction and not one statement inside it.
class BlockFraudBuyerJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  DEADLOCK_RETRIES = 2
  DEADLOCK_BASE_BACKOFF = 0.05

  def perform(purchase_id, admin_user_id, refund_job_id)
    # A deadlock rolls back the caller's whole transaction, so retrying is only safe when
    # this job owns the transaction it opens. Inside a caller's transaction (the PayPal
    # refusal note holds `purchase.reload.with_lock`) the failure goes to Sidekiq, whose
    # retry reaches this job on its own.
    retriable = !Purchase.connection.current_transaction.joinable?
    deadlock_attempts = 0
    begin
      Purchase.transaction do
        purchase = Purchase.lock.find_by(id: purchase_id)
        next if purchase.nil?

        # A replay must not undo a support unblock. A new request gets a new job ID.
        key = "fraud-refund-block-#{refund_job_id}"
        note = purchase.comments.find_by(idempotency_key: key)
        if note
          # The block can commit before its Radar enqueue fails. The buyer's email may have changed since then.
          AfterCommitEverywhere.after_commit do
            PlatformBlock.active.where(id: note.radar_block_ids).pluck(:id).each { |id| Radar::AddValueListItemJob.perform_async(id) }
          end
          next
        end

        # Another refund can finish between the last attempt and this job.
        next if (purchase.stripe_refunded? || purchase.stripe_transaction_id.blank? || purchase.amount_refundable_cents <= 0) && !purchase.refunded_by_fraud_job?(refund_job_id)

        purchase.block_buyer!(blocking_user_id: admin_user_id, idempotency_key: key)
      end
    rescue ActiveRecord::Deadlocked
      deadlock_attempts += 1
      raise if !retriable || deadlock_attempts > DEADLOCK_RETRIES

      # Jittered so two bulk runs retrying against each other don't line up again.
      sleep(DEADLOCK_BASE_BACKOFF * (2**(deadlock_attempts - 1)) * (0.5 + Kernel.rand))
      retry
    end
  end
end
