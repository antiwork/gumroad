# frozen_string_literal: true

require "spec_helper"

describe RelaunchBlastGateJob do
  let(:seller) { create(:named_user) }
  let(:post) { create(:audience_post, :published, seller:) }
  let(:blast) { create(:blast, post:, delivery_count: 100) }

  def stage!(report:)
    RelaunchBlastGate.hold_for_gate!(blast, members: [])
    allow(RelaunchBlastGate).to receive(:report_for).with(blast).and_return(report)
  end

  after do
    $redis.unlink(RedisKey.blast_relaunch_wave(blast.id), RedisKey.blast_relaunch_wave_members(blast.id),
                  RedisKey.installment_email_complaints(post.id), RedisKey.installment_email_complaints_seen(post.id))
  end

  it "releases the remainder through the same sender" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 100, sent: 100, bounced: 0, complained: 0))

    described_class.new.perform(blast.id)

    expect(RelaunchBlastGate.released?(blast)).to be(true)
    expect(SendPostBlastEmailsJob).to have_enqueued_sidekiq_job(blast.id)
  end

  it "stops the send on bad numbers" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 100, sent: 100, bounced: 10, complained: 0))

    described_class.new.perform(blast.id)

    expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_RELAUNCH_GATE)
    expect(SendPostBlastEmailsJob).not_to have_enqueued_sidekiq_job(blast.id)
  end

  it "asks a person when the numbers fall between the two" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 100, sent: 100, bounced: 2, complained: 0))

    described_class.new.perform(blast.id)

    expect(RelaunchBlastGate.held?(blast)).to be(true)
    expect(blast.reload.expired_at).to be_nil
    expect(InternalNotificationWorker).to have_enqueued_sidekiq_job("payments", "Relaunch send held", anything, "red")
    expect(SendPostBlastEmailsJob).not_to have_enqueued_sidekiq_job(blast.id)
  end

  it "looks again while the first wave is still handing off" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 1, sent: 1, bounced: 0, complained: 0))
    $redis.set(RedisKey.blast_pending_recipients(blast.id), 5)

    described_class.new.perform(blast.id)

    expect(RelaunchBlastGate.held?(blast)).to be(false)
    expect(RelaunchBlastGate.released?(blast)).to be(false)
    expect(RelaunchBlastGate.awaiting_gate?(blast)).to be(true)
    expect(described_class).to have_enqueued_sidekiq_job(blast.id)
    expect(InternalNotificationWorker).not_to have_enqueued_sidekiq_job("payments", "Relaunch send held", anything, anything)
  ensure
    $redis.del(RedisKey.blast_pending_recipients(blast.id))
  end

  it "asks a person when the wave never finishes handing off" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 0, sent: 0, bounced: 0, complained: 0))
    $redis.set(RedisKey.blast_pending_recipients(blast.id), 5)
    allow(RelaunchBlastGate).to receive(:rehold!).and_return(RelaunchBlastGate::MAX_WAVE_RECHECKS + 1)

    described_class.new.perform(blast.id)

    expect(RelaunchBlastGate.held?(blast)).to be(true)
    expect(InternalNotificationWorker).to have_enqueued_sidekiq_job("payments", "Relaunch send held", anything, "red")
  ensure
    $redis.del(RedisKey.blast_pending_recipients(blast.id))
  end

  it "does nothing for a blast that already ended" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 100, sent: 100, bounced: 0, complained: 0))
    blast.update!(completed_at: Time.current)

    described_class.new.perform(blast.id)

    expect(RelaunchBlastGate.released?(blast)).to be(false)
    expect(SendPostBlastEmailsJob).not_to have_enqueued_sidekiq_job(blast.id)
  end

  it "leaves a held blast for the person who answered for it" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 100, sent: 100, bounced: 2, complained: 0))
    described_class.new.perform(blast.id)
    expect(RelaunchBlastGate.held?(blast)).to be(true)

    # A job booked before the hold fires on the held blast with a healthy reading.
    allow(RelaunchBlastGate).to receive(:report_for).with(blast)
      .and_return(RelaunchBlastGate::Report.new(delivered: 100, sent: 100, bounced: 0, complained: 0))
    described_class.new.perform(blast.id)

    expect(RelaunchBlastGate.held?(blast)).to be(true)
    expect(RelaunchBlastGate.released?(blast)).to be(false)
    expect(SendPostBlastEmailsJob).not_to have_enqueued_sidekiq_job(blast.id)
  end

  it "makes one reading of the wave and decides on it" do
    stage!(report: RelaunchBlastGate::Report.new(delivered: 100, sent: 100, bounced: 0, complained: 0))

    described_class.new.perform(blast.id)

    expect(RelaunchBlastGate).to have_received(:report_for).with(blast).once
  end
end
