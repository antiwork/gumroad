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
    archive.mark_failed!
    $redis.set(UpdateProductFilesArchiveWorker.progress_key(archive.id), UpdateProductFilesArchiveWorker::RETRYING)
    described_class.new.perform(archive.id)

    expect(Array.new(3) { archive.pop_email_waitlist }).to contain_exactly(*url_redirects.map(&:id), nil)
  end

  it "moves the waitlist of a build whose bundle changed to the build of the new contents" do
    archive.mark_deleted!
    requested = []
    allow_any_instance_of(UrlRedirect).to receive(:request_bundle_archive) { |url_redirect| requested << url_redirect.id }

    described_class.new.perform(archive.id)

    expect(requested).to match_array(url_redirects.map(&:id))
    expect(archive.pop_email_waitlist).to be_nil
  end
end
