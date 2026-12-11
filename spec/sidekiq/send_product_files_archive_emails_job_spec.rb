# frozen_string_literal: true

require "spec_helper"

describe SendProductFilesArchiveEmailsJob do
  let(:archive) { create(:product_files_archive) }
  let(:url_redirects) { create_list(:url_redirect, 2) }

  before { url_redirects.each { archive.add_to_email_waitlist(_1) } }

  it "emails everyone waiting a link once the ZIP is ready, and only once" do
    archive.mark_in_progress!
    archive.mark_ready!

    expect do
      2.times { described_class.new.perform(archive.id) }
    end.to have_enqueued_mail(CustomerMailer, :zip_ready).exactly(2).times
      .and have_enqueued_mail(CustomerMailer, :zip_ready).with(url_redirects.first.id)
      .and have_enqueued_mail(CustomerMailer, :zip_ready).with(url_redirects.last.id)
  end

  it "retries the same buyers if the mail queue fails" do
    archive.mark_too_large!
    attempts = 0
    allow(MailDeliveryJob.queue_adapter).to receive(:enqueue).and_wrap_original do |original, job|
      attempts += 1
      raise ActiveJob::EnqueueError, "Queue unavailable" if attempts == 2

      original.call(job)
    end

    expect do
      expect { described_class.new.perform(archive.id) }.to raise_error(ActiveJob::EnqueueError)
      described_class.new.perform(archive.id)
    end.to have_enqueued_mail(CustomerMailer, :zip_failed).exactly(2).times
      .and have_enqueued_mail(CustomerMailer, :zip_failed).with(url_redirects.first.id)
      .and have_enqueued_mail(CustomerMailer, :zip_failed).with(url_redirects.last.id)
  end

  it "queues another batch for the remaining buyers" do
    stub_const("SendProductFilesArchiveEmailsJob::BATCH_SIZE", 1)
    archive.mark_too_large!

    described_class.new.perform(archive.id)
    expect(archive.waiting_buyer_ids(3).size).to eq(1)
    expect(described_class).to have_enqueued_sidekiq_job(archive.id)
    expect { described_class.drain }.to have_enqueued_mail(CustomerMailer, :zip_failed).once
    expect(archive.waiting_buyer_ids(3)).to be_empty
  end

  it "delivers through the scheduled check when the finished build cannot queue the mail job" do
    archive.mark_in_progress!
    checks = described_class.jobs.select { _1["args"] == [archive.id, true] }
    expect(checks.size).to eq(1)
    expect { described_class.perform_one }.not_to have_enqueued_mail(CustomerMailer)
    expect(described_class.jobs.map { _1["args"] }).to eq([[archive.id, true]])

    archive.mark_ready!
    allow(described_class).to receive(:perform_async).and_return(nil)
    expect(archive.email_waitlist_later).to eq(false)
    expect { described_class.perform_one }.to have_enqueued_mail(CustomerMailer, :zip_ready).exactly(2).times
  end

  it "keeps the remaining buyers eligible for retry if Sidekiq rejects the next batch" do
    stub_const("SendProductFilesArchiveEmailsJob::BATCH_SIZE", 1)
    archive.mark_too_large!
    allow(described_class).to receive(:perform_async).and_return(nil)

    expect { described_class.new.perform(archive.id) }.to raise_error(/next ZIP email batch/)
    expect(archive.waiting_buyer_ids(2).size).to eq(1)
    allow(described_class).to receive(:perform_async).and_call_original
    expect { described_class.new.perform(archive.id) }.to have_enqueued_mail(CustomerMailer, :zip_failed).once
  end

  it "tells everyone waiting when the ZIP failed or is too large" do
    archive.mark_too_large!

    expect do
      described_class.new.perform(archive.id)
    end.to have_enqueued_mail(CustomerMailer, :zip_failed).with(url_redirects.first.id)
      .and have_enqueued_mail(CustomerMailer, :zip_failed).with(url_redirects.last.id)
  end

  it "keeps the waitlist while the build is running or waiting for a Sidekiq retry" do
    archive.mark_in_progress!
    described_class.new.perform(archive.id)
    $redis.del(UpdateProductFilesArchiveWorker.progress_key(archive.id))
    described_class.new.perform(archive.id)

    expect(archive.waiting_buyer_ids(3)).to match_array(url_redirects.map(&:id))
  end
end
