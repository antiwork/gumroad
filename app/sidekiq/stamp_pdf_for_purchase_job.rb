# frozen_string_literal: true

# Stamps PDF(s) for a purchase.
# Checkout enqueues this without notify; a download click enqueues it with notify.
# Those args must share one lock or both stamp the same file.
class StampPdfForPurchaseJob
  include Sidekiq::Job
  # until_executed holds the lock from enqueue until the stamp finishes, so a worker killed in
  # that window (deploy, SIGKILL) leaves the lock behind with no expiry and the gem's death
  # handler never runs. Every later enqueue for that purchase then returns a nil jid for good:
  # the buyer's page keeps saying the file is being prepared and no stamped PDF is ever written.
  # The lock has to expire on its own; the orphan reaper is off at our queue depth. An hour is
  # longer than a stamp takes, so a job still waiting on the low queue keeps its lock, and it is
  # also the longest a buyer waits after a kill before a click can enqueue a fresh stamp.
  LOCK_TTL = 1.hour

  # unique_across_queues: checkout enqueues on :long, a download click on :critical.
  # Without it the queue is part of the lock digest and both stamp the same file.
  sidekiq_options queue: :long, retry: 5, lock: :until_executed, unique_across_queues: true, lock_ttl: LOCK_TTL.to_i

  def self.lock_args(args)
    [args.first]
  end

  def perform(purchase_id, notify_buyer = false)
    purchase = Purchase.find(purchase_id)
    PdfStampingService.stamp_for_purchase!(purchase)

    if notify_buyer || PdfStampingService.buyer_notification_requested?(purchase_id)
      PdfStampingService.deliver_files_ready_notification!(purchase_id)
    end

    # The click that lands after the check above loses its enqueue to this lock.
    # The follower runs after the lock is released and sends if that flag is set.
    DeliverFilesReadyNotificationJob.perform_in(5.seconds, purchase_id)
  rescue PdfStampingService::Error => e
    Rails.logger.error("[#{self.class.name}.#{__method__}] Failed stamping for purchase #{purchase.id}: #{e.message}")
    # Swallowing this made retry: 5 dead. Checkout used to propagate the error from the
    # receipt job; the stamp worker has to re-raise or a transient failure never retries.
    raise
  end
end
