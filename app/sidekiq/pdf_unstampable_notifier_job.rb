# frozen_string_literal: true

class PdfUnstampableNotifierJob
  include Sidekiq::Job
  sidekiq_options queue: :default, retry: 5

  SUMMARY_DELAY = 5.minutes
  SUMMARY_CLAIM_TTL = 7.days

  # +backfill_enqueued+ is set when the save that scheduled this job already enqueued a
  # backfill for the product (ProductFile#stamp_existing_pdfs_if_needed), so one edit
  # starts one chain. A newly added file fires no such callback, so it stays false.
  # A bulk flip requests one backfill if any enabled PDF proves stampable, including
  # files checked by an earlier attempt of this job.
  def perform(product_id, backfill_enqueued = false, backfill_requested = false, run_id = nil)
    product = Link.find(product_id)

    total_files_checked = 0
    total_unstampable_files = 0

    product.product_files.alive.pdf.pdf_stamp_enabled.where(stampable_pdf: nil).find_each do |product_file|
      total_files_checked += 1
      is_stampable = PdfStampingService.can_stamp_file?(product_file:)
      product_file.update!(stampable_pdf: is_stampable)
      total_unstampable_files += 1 if !is_stampable
    end

    return if total_files_checked == 0 && !backfill_requested

    if run_id
      if product.product_files.alive.pdf.pdf_stamp_enabled.exists?(stampable_pdf: false)
        schedule_summary(product.user_id, run_id)
      end
    elsif total_unstampable_files > 0
      ContactingCreatorMailer.unstampable_pdf_notification(product.id).deliver_later(queue: "critical")
    end

    # A retry can find no unchecked files after an earlier attempt marked some stampable.
    # For bulk flips, decide from stored state rather than only this attempt's checks.
    should_backfill = if backfill_requested
      product.product_files.alive.pdf.pdf_stamp_enabled.where(stampable_pdf: true).exists?
    else
      total_files_checked > total_unstampable_files
    end
    return unless should_backfill

    # if some files have been newly marked as stampable, we need to stamp them for existing sales
    BackfillPdfStampsJob.perform_async(product.id) unless backfill_enqueued
  end

  private
    def schedule_summary(seller_id, run_id)
      # Let the other products finish their checks before the mailer reads the affected files.
      key = RedisKey.pdf_stamping_summary(seller_id, run_id)
      return unless $redis.set(key, "1", nx: true, ex: SUMMARY_CLAIM_TTL.to_i)

      begin
        ContactingCreatorMailer.account_pdf_stamping_failures(seller_id).deliver_later(queue: "critical", wait: SUMMARY_DELAY)
      rescue StandardError
        $redis.del(key)
        raise
      end
    end
end
