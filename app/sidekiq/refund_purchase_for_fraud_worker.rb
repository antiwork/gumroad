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
# The worker blocks a buyer after a successful refund. When PayPal refuses the refund, or the
# retries run out, the buyer is blocked without it.
class RefundPurchaseForFraudWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  # A block that deadlocks against a concurrent fraud-refund run on platform_blocks is retried
  # here for the refusal note, and inside BlockFraudBuyerJob where that job opens its own
  # transaction (Sentry GUMROAD-2KT family). InnoDB rolls the whole transaction back, so the
  # retry wraps the transaction rather than a statement inside it.
  DEADLOCK_RETRIES = 2
  DEADLOCK_BASE_BACKOFF = 0.05

  sidekiq_retries_exhausted do |job, _exception|
    purchase_id, admin_user_id, block_buyers = job.fetch("args")
    next unless block_buyers

    # Apply the block now, before support can clear it. Sidekiq does not retry the callback.
    args = [purchase_id, admin_user_id, job.fetch("jid")]
    begin
      BlockFraudBuyerJob.new.perform(*args)
    rescue StandardError => e
      begin
        BlockFraudBuyerJob.perform_async(*args)
      ensure
        ErrorNotifier.notify(e)
      end
    end
  end

  def perform(purchase_id, admin_user_id, block_buyers = false)
    purchase = Purchase.find(purchase_id)
    refusal_key = "paypal-fraud-refusal-#{jid}" if jid && purchase.paypal_charge_processor?
    if refusal_key && purchase.comments.exists?(idempotency_key: refusal_key)
      BlockFraudBuyerJob.new.perform(purchase.id, admin_user_id, jid) if block_buyers
      return
    end

    block_job_id = jid || SecureRandom.hex(12) if block_buyers
    options = { skip_already_refunded: true }
    options[:block_job_id] = block_job_id if block_buyers
    # Only the Orders API uses PayPal-Request-Id. Express Checkout keeps its existing retry behavior.
    options[:paypal_request_id] = "fraud-#{jid}" if jid && purchase.paypal_charge_processor? && purchase.paypal_order_id.present?
    result = purchase.refund_for_fraud!(admin_user_id, **options)
    if block_buyers && (result == true || (result.nil? && purchase.refunded_by_fraud_job?(block_job_id)))
      BlockFraudBuyerJob.new.perform(purchase.id, admin_user_id, block_job_id)
    end

    # nil means there was nothing left to refund (already refunded elsewhere) — a
    # clean skip. false means the refund failed with a purchase error; raise so the
    # failure is visible in Sentry and Sidekiq retries it.
    if result == false
      return record_paypal_refusal!(purchase, admin_user_id, block_job_id, refusal_key) if purchase.paypal_charge_processor? && purchase.refund_refused?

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
    def record_paypal_refusal!(purchase, admin_user_id, block_job_id, refusal_key)
      reason = purchase.errors.full_messages.to_sentence
      reason += " PayPal code: #{purchase.refund_refusal_code}." if purchase.refund_refusal_code
      instruction = if purchase.refund_refusal_code == "TRANSACTION_DISPUTED"
        "Check the dispute in PayPal before you issue a refund."
      else
        "Check PayPal for prior refunds on this purchase. Refund only the amount still due to the buyer through PayPal."
      end
      # Commit both writes together. A retry must not undo a later support unblock.
      deadlock_attempts = 0
      begin
        purchase.reload.with_lock do
          next if purchase.stripe_refunded?
          next if refusal_key && purchase.comments.exists?(idempotency_key: refusal_key)

          BlockFraudBuyerJob.new.perform(purchase.id, admin_user_id, block_job_id) if block_job_id
          purchase.comments.create!(
            content: "Gumroad could not issue this fraud refund and will not retry it. " \
                     "#{instruction} Reason: #{reason}",
            comment_type: Comment::COMMENT_TYPE_NOTE,
            author_id: admin_user_id,
            idempotency_key: refusal_key
          )
        end
      rescue ActiveRecord::Deadlocked
        deadlock_attempts += 1
        # Inside a caller's transaction the deadlock already rolled that transaction back, so a
        # retry here could commit half of it. Sidekiq's retry reaches the note again.
        raise if Purchase.connection.current_transaction.joinable? || deadlock_attempts > DEADLOCK_RETRIES

        sleep(DEADLOCK_BASE_BACKOFF * (2**(deadlock_attempts - 1)) * (0.5 + Kernel.rand))
        retry
      end
    end
end
