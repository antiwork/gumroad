# frozen_string_literal: true

require "spec_helper"

describe FindUnknownLuluPrintJobsJob do
  let(:api) { instance_double(Lulu::Api) }

  before do
    allow(Lulu::Api).to receive(:new).and_return(api)
    allow(ErrorNotifier).to receive(:notify)
  end

  it "tells the team about each job at Lulu that we did not record", :freeze_time do
    known = create(:lulu_print_job, :sent)
    searched = create(:lulu_print_job, status: "submitting", submitted_at: Time.current)
    query = { created_after: 2.days.ago.utc.iso8601, page_size: 100 }
    allow(api).to receive(:print_jobs).with(**query, page: 1).and_return(
      "next" => "page 2", "results" => [{ "id" => 901, "external_id" => known.external_id }, { "id" => known.lulu_id.to_i, "external_id" => known.external_id }]
    )
    allow(api).to receive(:print_jobs).with(**query, page: 2).and_return(
      "next" => nil, "results" => [{ "id" => 902, "external_id" => searched.external_id }, { "id" => 903, "external_id" => nil }]
    )

    described_class.new.perform

    expect(ErrorNotifier).to have_received(:notify).once.with("Lulu has print jobs that we did not record", lulu_ids: %w[901 903])
  end

  it "says nothing when we recorded them all, also when a sale waited before we sent it" do
    known = create(:lulu_print_job, :sent, created_at: 5.days.ago)
    allow(api).to receive(:print_jobs).and_return("next" => nil, "results" => [{ "id" => known.lulu_id.to_i, "external_id" => known.external_id }])

    described_class.new.perform

    expect(api).to have_received(:print_jobs).once
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  it "tells the team when Lulu charges more than the sellers paid" do
    jobs = create_list(:lulu_print_job, 2, :sent)
    rejected = create(:lulu_print_job, :sent)
    results = ->(*costs) do
      jobs.zip(costs).map { |job, cost| { "id" => job.lulu_id.to_i, "external_id" => job.external_id, "costs" => { "total_cost_incl_tax" => cost } } } +
        [{ "id" => rejected.lulu_id.to_i, "external_id" => rejected.external_id, "costs" => nil }]
    end
    allow(api).to receive(:print_jobs).and_return({ "next" => nil, "results" => results.("14.50", "15.18") }, { "next" => nil, "results" => results.("14.50", "15.19") })

    described_class.new.perform
    expect(ErrorNotifier).not_to have_received(:notify)

    described_class.new.perform
    expect(ErrorNotifier).to have_received(:notify).once.with("Lulu costs more than the sellers paid", charged_cents: 29_69, paid_cents: 29_68)
  end

  it "does not ask Lulu when we sold no copies" do
    described_class.new.perform

    expect(Lulu::Api).not_to have_received(:new)
  end
end
