# frozen_string_literal: true

require "spec_helper"

describe AlertOnStalledGrmcTranscodesJob, :freeze_time do
  def create_grmc_transcodes(count, state:, created_at: 4.hours.ago)
    count.times { create(:transcoded_video, via_grmc: true, job_id: SecureRandom.uuid, state:, created_at:) }
  end

  it "alerts when five jobs stall just after a successful job" do
    create_grmc_transcodes(1, state: "completed", created_at: 4.hours.ago - 5.minutes)
    create_grmc_transcodes(5, state: "processing")

    described_class.new.perform

    expect(InternalNotificationWorker).to have_enqueued_sidekiq_job(
      "internals_log",
      "GRMC transcodes stalled",
      "5 videos have waited at least 3 hours for a GRMC callback. MediaConvert takes over after 24 hours."
    )
  end

  it "does not treat a copy of a completed video as recovery" do
    file = create(:streamable_video)
    create(:transcoded_video, streamable: file, via_grmc: true, state: "completed", created_at: 6.hours.ago)
    create_grmc_transcodes(5, state: "processing")
    ProductDuplicatorService.new(file.link_id).duplicate

    described_class.new.perform

    expect(InternalNotificationWorker.jobs.size).to eq(1)
  end

  it "excludes failed jobs that already triggered MediaConvert" do
    create_grmc_transcodes(4, state: "processing")
    create_grmc_transcodes(1, state: "error")

    described_class.new.perform

    expect(InternalNotificationWorker.jobs).to be_empty
  end

  it "stops alerting as soon as a newer job finishes" do
    create_grmc_transcodes(5, state: "processing")
    create_grmc_transcodes(1, state: "completed", created_at: 1.minute.ago)

    described_class.new.perform

    expect(InternalNotificationWorker.jobs).to be_empty
  end

  it "does not alert while GRMC still finishes some of them" do
    create_grmc_transcodes(5, state: "processing")
    create_grmc_transcodes(1, state: "completed")

    described_class.new.perform

    expect(InternalNotificationWorker.jobs).to be_empty
  end

  it "counts copies of the same job only once" do
    create_list(:transcoded_video, 5, via_grmc: true, job_id: "shared", state: "processing", created_at: 4.hours.ago)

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
