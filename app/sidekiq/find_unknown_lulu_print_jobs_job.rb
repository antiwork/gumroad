# frozen_string_literal: true

# Lulu charges us for every job that it has. One that we did not record is a book that nobody paid for, and the sellers
# have to pay enough for the others.
class FindUnknownLuluPrintJobsJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :low

  # Longer than a day, so that a run that failed leaves no gap.
  PERIOD = 2.days
  PAGE_SIZE = 100

  def perform
    return unless LuluPrintJob.where(submitted_at: (PERIOD * 2).ago..).exists?

    costs = print_jobs_at_lulu.reject { waiting_for_search?(_1["external_id"]) }.to_h { [_1.fetch("id").to_s, _1.dig("costs", "total_cost_incl_tax")] }
    jobs = LuluPrintJob.where(lulu_id: costs.keys).to_a
    unknown_ids = costs.keys - jobs.map(&:lulu_id)
    ErrorNotifier.notify("Lulu has print jobs that we did not record", lulu_ids: unknown_ids) if unknown_ids.any?

    # Lulu names no cost for a job that it rejected.
    jobs.select! { costs[_1.lulu_id] }
    charged_cents = jobs.sum { (costs[_1.lulu_id].to_d * 100).round }
    paid_cents = jobs.sum(&:quoted_cost_cents)
    ErrorNotifier.notify("Lulu costs more than the sellers paid", charged_cents:, paid_cents:) if charged_cents > paid_cents
  end

  private
    def print_jobs_at_lulu
      api = Lulu::Api.new
      results = []
      (1..).each do |page|
        answer = api.print_jobs(created_after: PERIOD.ago.utc.iso8601, page:, page_size: PAGE_SIZE)
        results.concat(answer.fetch("results"))
        return results if answer["next"].nil?
      end
    end

    # Lulu::PrintJobService searches for these on its own.
    def waiting_for_search?(external_id)
      LuluPrintJob.where(external_id:, status: LuluPrintJob::SUBMITTING, lulu_id: nil).exists?
    end
end
