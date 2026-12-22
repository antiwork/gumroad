# frozen_string_literal: true

class BlockFraudBuyerJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(purchase_id, admin_user_id, refund_job_id)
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
  end
end
