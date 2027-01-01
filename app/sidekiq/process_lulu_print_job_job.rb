# frozen_string_literal: true

class ProcessLuluPrintJobJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default

  # Without an id, starts a run for each print job that has something left to do.
  def perform(print_job_id = nil)
    return enqueue_all if print_job_id.nil?

    Lulu::PrintJobService.new(LuluPrintJob.find(print_job_id)).perform
  rescue Lulu::Api::TemporaryError
    # The next scheduled run goes on.
  end

  private
    def enqueue_all
      undone_sales = Purchase.where(stripe_refunded: true).or(Purchase.where.not(chargeback_date: nil))
      [
        LuluPrintJob.where(status: LuluPrintJob::PENDING),
        LuluPrintJob.where(status: LuluPrintJob::SUBMITTING, submitted_at: ..Lulu::PrintJobService::SEARCH_AFTER.ago),
        LuluPrintJob.cancelable.joins(:purchase).merge(undone_sales),
        # Lulu tells us about each change, but it can turn that off, so ask once a day too.
        LuluPrintJob.underway.where(updated_at: ..1.day.ago),
      ].each do |print_jobs|
        print_jobs.in_batches { self.class.perform_bulk(_1.ids.zip) }
      end
    end
end
