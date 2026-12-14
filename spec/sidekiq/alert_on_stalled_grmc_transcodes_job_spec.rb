# frozen_string_literal: true

require "spec_helper"

describe AlertOnStalledGrmcTranscodesJob, :freeze_time do
  def create_grmc_transcodes(count, state:, created_at: 4.hours.ago)
    create_list(:transcoded_video, count, via_grmc: true, state:, created_at:)
  end

  it "alerts when none of the videos GRMC accepted hours ago has finished" do
    create_grmc_transcodes(4, state: "processing")
    create_grmc_transcodes(1, state: "error")

    described_class.new.perform

    expect(InternalNotificationWorker).to have_enqueued_sidekiq_job(
      "internals_log",
      "GRMC transcodes stalled",
      "None of the 5 videos GRMC accepted 3 hours to 24 hours ago has finished (error: 1, processing: 4). " \
      "Each goes to MediaConvert a day after GRMC accepted it."
    )
  end

  it "does not alert while GRMC still finishes some of them" do
    create_grmc_transcodes(5, state: "processing")
    create_grmc_transcodes(1, state: "completed")

    described_class.new.perform

    expect(InternalNotificationWorker.jobs).to be_empty
  end

  it "does not alert about too few videos to tell an outage from a few dropped jobs" do
    create_grmc_transcodes(described_class::MIN_VIDEOS - 1, state: "processing")

    described_class.new.perform

    expect(InternalNotificationWorker.jobs).to be_empty
  end

  it "ignores videos GRMC accepted too recently to have called back, or long enough ago to have gone to MediaConvert" do
    create_grmc_transcodes(5, state: "processing", created_at: 1.hour.ago)
    create_grmc_transcodes(5, state: "processing", created_at: 2.days.ago)

    described_class.new.perform

    expect(InternalNotificationWorker.jobs).to be_empty
  end

  it "ignores videos that went to MediaConvert" do
    create_list(:transcoded_video, 5, state: "processing", created_at: 4.hours.ago)

    described_class.new.perform

    expect(InternalNotificationWorker.jobs).to be_empty
  end

  it "is registered on the schedule so it actually runs" do
    schedule = YAML.load_file(Rails.root.join("config", "sidekiq_schedule.yml"))
    expect(schedule.values.map { |entry| entry["class"] }).to include(described_class.name)
  end

  it "sends to a room that resolves to a real recipient" do
    mail = InternalNotificationMailer.notify(room_name: "internals_log", sender: "spec", message_text: "hello")

    expect(mail.to).to be_present
  end
end
