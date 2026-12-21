# frozen_string_literal: true

class PdfUnstampableNotifierJob
  include Sidekiq::Job
  sidekiq_options queue: :default, retry: 5

  sidekiq_retries_exhausted do |job, _exception|
    product_id, _, _, seller_id, run_id = job.fetch("args")
    Product::PdfStampingRun.new(seller_id, run_id).finish(product_id, failed: true) if run_id
  end

  # +backfill_enqueued+ is set when the save that scheduled this job already enqueued a
  # backfill for the product (ProductFile#stamp_existing_pdfs_if_needed), so one edit
  # starts one chain. A newly added file fires no such callback, so it stays false.
  # A bulk flip requests one backfill if any enabled PDF proves stampable, including
  # files checked by an earlier attempt of this job.
  def perform(product_id, backfill_enqueued = false, backfill_requested = false, seller_id = nil, run_id = nil)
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

    if total_unstampable_files > 0 && !run_id
      ContactingCreatorMailer.unstampable_pdf_notification(product.id).deliver_later(queue: "critical")
    end

    # A retry can find no unchecked files after an earlier attempt marked some stampable.
    # For bulk flips, decide from stored state rather than only this attempt's checks.
    should_backfill = if backfill_requested
      product.product_files.alive.pdf.pdf_stamp_enabled.where(stampable_pdf: true).exists?
    else
      total_files_checked > total_unstampable_files
    end
    BackfillPdfStampsJob.perform_async(product.id) if should_backfill && !backfill_enqueued

    if run_id
      failed = product.product_files.alive.pdf.pdf_stamp_enabled.exists?(stampable_pdf: false)
      Product::PdfStampingRun.new(seller_id, run_id).finish(product.id, failed:)
    end
  end
end
