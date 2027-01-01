# frozen_string_literal: true

require "spec_helper"

describe ProcessLuluPrintJobJob do
  it "starts when a print job is created" do
    print_job = create(:lulu_print_job)

    expect(described_class.jobs.map { _1["args"] }).to eq([[print_job.id]])
  end

  it "takes one print job a step further and leaves a failure that can pass to the next run" do
    print_job = create(:lulu_print_job)
    service = instance_double(Lulu::PrintJobService)
    allow(Lulu::PrintJobService).to receive(:new).with(print_job).and_return(service)
    expect(service).to receive(:perform).and_raise(Lulu::Api::TemporaryError)

    described_class.new.perform(print_job.id)
  end

  it "starts a run for each print job that has something left to do" do
    undone = ->(job, **attributes) { job.tap { _1.purchase.update!(**attributes) } }
    waiting = create(:lulu_print_job)
    lost = create(:lulu_print_job, status: "submitting", submitted_at: 31.minutes.ago)
    refunded = undone.(create(:lulu_print_job, :sent, submitted_at: 4.days.ago), stripe_refunded: true)
    disputed = undone.(create(:lulu_print_job, :sent, status: "production_delayed"), chargeback_date: Time.current)
    create(:lulu_print_job, status: "submitting", submitted_at: 29.minutes.ago)
    create(:lulu_print_job, :sent)
    undone.(create(:lulu_print_job, :sent, status: "in_production"), stripe_refunded: true)
    unread = create(:lulu_print_job, :sent, status: "in_production", updated_at: 25.hours.ago)
    create(:lulu_print_job, :sent, status: "shipped", updated_at: 25.hours.ago)
    create(:lulu_print_job, status: "refused", updated_at: 25.hours.ago)
    described_class.clear

    described_class.new.perform

    expect(described_class.jobs.map { _1["args"] }).to match_array([waiting, lost, refunded, disputed, unread].map { [_1.id] })
  end
end
