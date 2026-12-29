# frozen_string_literal: true

require "spec_helper"

describe CheckLuluEditionJob do
  let(:edition) { create(:lulu_edition, :passed) }
  let(:service) { instance_double(Lulu::CheckEditionService) }

  before { allow(Lulu::CheckEditionService).to receive(:new).with(edition, edition.revision).and_return(service) }

  def perform = described_class.new.perform(edition.id, edition.revision)

  it "goes on until there is nothing more to do" do
    allow(service).to receive(:perform).and_return(true, false)

    perform
    expect(described_class).to have_enqueued_sidekiq_job(edition.id, edition.revision).in(5.seconds)

    described_class.clear
    perform
    expect(described_class.jobs).to be_empty
  end

  it "asks less often after a minute" do
    edition.update_column(:check_started_at, 2.minutes.ago)
    allow(service).to receive(:perform).and_return(true)

    perform

    expect(described_class).to have_enqueued_sidekiq_job(edition.id, edition.revision).in(20.seconds)
  end

  it "tries again later when Lulu has a limit or is down" do
    allow(service).to receive(:perform).and_raise(Lulu::Api::TemporaryError)

    perform

    expect(described_class).to have_enqueued_sidekiq_job(edition.id, edition.revision).in(20.seconds)
  end

  it "does nothing for an edition that is gone" do
    allow(Lulu::CheckEditionService).to receive(:new).and_call_original

    described_class.new.perform(0, "gone")

    expect(described_class.jobs).to be_empty
  end
end
