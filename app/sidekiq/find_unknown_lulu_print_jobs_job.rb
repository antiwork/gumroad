# frozen_string_literal: true

# Lulu charges us for every job that it has, so one that we did not record is a book that nobody paid for.
class FindUnknownLuluPrintJobsJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :low

  # Longer than a day, so that a run that failed leaves no gap.
  PERIOD = 2.days
  PAGE_SIZE = 100

  def perform
    return unless LuluPrintJob.where(submitted_at: (PERIOD * 2).ago..).exists?

    api = Lulu::Api.new
    unknown_ids = []
    (1..).each do |page|
      answer = api.print_jobs(created_after: PERIOD.ago.utc.iso8601, page:, page_size: PAGE_SIZE)
      ids = answer.fetch("results").reject { waiting_for_search?(_1["external_id"]) }.map { _1.fetch("id").to_s }
      unknown_ids.concat(ids - LuluPrintJob.where(lulu_id: ids).pluck(:lulu_id))
      break if answer["next"].nil?
    end
    ErrorNotifier.notify("Lulu has print jobs that we did not record", lulu_ids: unknown_ids) if unknown_ids.any?
  end

  private
    # Lulu::PrintJobService searches for these on its own.
    def waiting_for_search?(external_id)
      LuluPrintJob.where(external_id:, status: LuluPrintJob::SUBMITTING, lulu_id: nil).exists?
    end
end
