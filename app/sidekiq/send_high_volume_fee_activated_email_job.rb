# frozen_string_literal: true

# Tells a seller once that the high-volume rate is on their account (gp#4931). Enqueued by
# User#refresh_high_volume_fee_eligibility!, which runs on every sale while the seller is below the
# threshold and nightly for everyone else, so most enqueues find the seller already told: the job
# re-reads the debt instead of trusting its caller.
class SendHighVolumeFeeActivatedEmailJob
  include Sidekiq::Job
  # Keyed on the seller: the marker is written after the send, so without the lock two queued copies
  # could both find it blank and mail the seller twice.
  sidekiq_options queue: :low, lock: :until_executed

  def perform(seller_id)
    seller = User.find_by(id: seller_id)
    return if seller.nil?

    # Claim before sending, so a slow SMTP call cannot let a second job through.
    claimed = seller.with_lock do
      next false unless seller.high_volume_fee_activated_email_owed?

      seller.high_volume_fee_notified_at = Time.current.iso8601
      seller.save!(validate: false)
      true
    end
    return unless claimed

    release_claim(seller_id) unless deliver(seller_id)
  end

  private
    def deliver(seller_id)
      CreatorMailer.high_volume_fee_activated(seller_id).deliver_now.is_a?(Mail::Message)
    end

    # A mailer that declines (blank or invalid address) or a transport error spent nothing, so the
    # news stays owed and the next sale or nightly run tries again.
    def release_claim(seller_id)
      seller = User.find_by(id: seller_id)
      return if seller.nil?

      seller.with_lock do
        seller.high_volume_fee_notified_at = nil
        seller.save!(validate: false)
      end
    end
end
