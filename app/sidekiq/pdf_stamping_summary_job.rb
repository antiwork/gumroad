# frozen_string_literal: true

class PdfStampingSummaryJob
  include Sidekiq::Job
  sidekiq_options queue: :low, retry: 5

  CHECK_INTERVAL = 1.minute

  def perform(seller_id, run_id)
    run = Product::PdfStampingRun.new(seller_id, run_id)
    if run.pending?
      self.class.perform_in(CHECK_INTERVAL, seller_id, run_id)
      return
    end

    ids = run.failed_ids
    ContactingCreatorMailer.account_pdf_stamping_failures(seller_id, ids).deliver_later(queue: "critical") if ids.any?
  end
end
