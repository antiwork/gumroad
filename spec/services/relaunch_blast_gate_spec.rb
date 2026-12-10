# frozen_string_literal: true

require "spec_helper"

describe RelaunchBlastGate do
  let(:seller) { create(:named_user) }
  let(:post) { create(:audience_post, :published, seller:) }
  let(:blast) { create(:blast, post:) }
  let(:wave_key) { RedisKey.blast_relaunch_wave(blast.id) }
  let(:members_key) { RedisKey.blast_relaunch_wave_members(blast.id) }

  # The gate's own keys outlive a flaky example; each one is removed so a rerun starts from a blast
  # with no state, which is what "first wave" means here.
  after do
    $redis.unlink(wave_key, members_key, RedisKey.blast_relaunch_wave_partition(blast.id),
                  RedisKey.installment_email_complaints(post.id),
                  RedisKey.installment_email_complaints_seen(post.id))
  end

  def member(id, email) = AudienceMember.new(id:, email:)

  describe ".first_wave" do
    it "takes the configured share of the audience" do
      members = (1..100).map { member(_1, "person#{_1}@example.com") }

      expect(described_class.first_wave(members).size).to eq(15)
      expect(described_class.first_wave_size(7)).to eq(2)
    end

    it "rounds up, so a small audience still gets a non-empty wave" do
      expect(described_class.first_wave_size(1)).to eq(1)
      expect(described_class.first_wave_size(0)).to eq(0)
    end

    it "picks the same members every time, and not simply the lowest ids" do
      members = (1..200).map { member(_1, "person#{_1}@example.com") }

      first = described_class.first_wave(members)
      expect(described_class.first_wave(members.shuffle).map(&:id)).to eq(first.map(&:id))
      expect(first.map(&:id)).not_to eq(members.first(first.size).map(&:id))
    end
  end

  describe "state" do
    it "reads a blast with no state as a first wave" do
      expect(described_class.initial?(blast)).to be(true)
      expect(described_class.state(blast)).to be_nil
      expect(described_class.awaiting_gate?(blast)).to be(false)
      expect(described_class.released?(blast)).to be(false)
    end

    it "holds the wave's members and books the gate before anything is sent" do
      wave = [member(1, "a@example.com"), member(2, "b@example.com")]

      freeze_time do
        described_class.hold_for_gate!(blast, members: wave)

        expect(described_class.initial?(blast)).to be(false)
        expect(described_class.awaiting_gate?(blast)).to be(true)
        expect(described_class.read_at(blast)).to eq(described_class::GATE_DELAY.from_now)
        expect(described_class.first_wave_member_ids(blast)).to eq(Set.new(%w[1 2]))
        expect(RelaunchBlastGateJob).to have_enqueued_sidekiq_job(blast.id).at(described_class::GATE_DELAY.from_now)
      end
    end

    it "replaces the wave's members rather than adding to them" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])
      described_class.hold_for_gate!(blast, members: [member(2, "b@example.com")])

      expect(described_class.first_wave_member_ids(blast)).to eq(Set.new(%w[2]))
    end

    it "treats an unreadable value as state, never as a first wave" do
      $redis.set(wave_key, "not json")

      expect(described_class.initial?(blast)).to be(false)
      expect(described_class.awaiting_gate?(blast)).to be(false)
      expect(described_class.released?(blast)).to be(false)
    end

    it "releases the remainder and forgets the wave" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])

      described_class.release!(blast)

      expect(described_class.released?(blast)).to be(true)
      expect(described_class.awaiting_gate?(blast)).to be(false)
      expect($redis.exists?(members_key)).to be(false)
    end

    it "keeps a held gate out of the released and first-wave answers" do
      described_class.hold!(blast, report: described_class::Report.new(delivered: 10, sent: 10, bounced: 1, complained: 0), why: "Between.")

      expect(described_class.awaiting_gate?(blast)).to be(true)
      expect(described_class.held?(blast)).to be(true)
      expect(described_class.released?(blast)).to be(false)
      expect(described_class.initial?(blast)).to be(false)
      expect(InternalNotificationWorker).to have_enqueued_sidekiq_job("payments", "Relaunch send held", anything, "red")
    end

    it "books another look while the wave is still handing off" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])

      freeze_time do
        expect(described_class.rehold!(blast)).to eq(1)
        expect(described_class.read_at(blast)).to eq(described_class::RECHECK_DELAY.from_now)
        expect(RelaunchBlastGateJob).to have_enqueued_sidekiq_job(blast.id).at(described_class::RECHECK_DELAY.from_now)
      end
    end

    it "counts a wave as in flight only while it owes a provider" do
      expect(described_class.wave_in_flight?(blast)).to be(false)

      $redis.set(RedisKey.blast_pending_recipients(blast.id), 3)
      expect(described_class.wave_in_flight?(blast)).to be(true)

      $redis.set(RedisKey.blast_pending_recipients(blast.id), 0)
      expect(described_class.wave_in_flight?(blast)).to be(false)
    ensure
      $redis.del(RedisKey.blast_pending_recipients(blast.id))
    end
  end

  describe ".report_for" do
    it "counts deliveries from the blast and bounces and complaints separately" do
      blast.update!(delivery_count: 40)
      create_list(:creator_contacting_customers_email_info, 3, installment: post, state: "bounced")
      create_list(:creator_contacting_customers_email_info, 7, installment: post, state: "delivered")
      $redis.set(RedisKey.installment_email_complaints(post.id), 2)

      report = described_class.report_for(blast)

      expect(report.delivered).to eq(40)
      expect(report.sent).to eq(10)
      expect(report.bounced).to eq(3)
      expect(report.complained).to eq(2)
      expect(report.bounce_rate).to be_within(0.0001).of(0.3)
      expect(report.complaint_rate).to be_within(0.0001).of(0.05)
    end

    it "reads no rate rather than a division by zero with nothing sent" do
      report = described_class::Report.new(delivered: 0, sent: 0, bounced: 0, complained: 0)

      expect(report.bounce_rate).to eq(0.0)
      expect(report.complaint_rate).to eq(0.0)
    end
  end

  describe ".decision_for" do
    def decision_with(delivered:, sent:, bounced:, complained:)
      report = described_class::Report.new(delivered:, sent:, bounced:, complained:)
      allow(described_class).to receive(:report_for).with(blast).and_return(report)
      described_class.decision_for(blast)
    end

    it "releases a clean wave" do
      expect(decision_with(delivered: 1_000, sent: 1_000, bounced: 5, complained: 0)).to eq(:release)
    end

    it "stops a wave over the bounce ceiling" do
      expect(decision_with(delivered: 1_000, sent: 1_000, bounced: 50, complained: 0)).to eq(:pause)
    end

    it "stops a wave over the complaint ceiling" do
      expect(decision_with(delivered: 1_000, sent: 1_000, bounced: 0, complained: 5)).to eq(:pause)
    end

    it "asks a person when the rates fall between the two" do
      expect(decision_with(delivered: 1_000, sent: 1_000, bounced: 25, complained: 1)).to eq(:hold)
    end

    it "asks a person when the wave reached nobody" do
      expect(decision_with(delivered: 0, sent: 0, bounced: 0, complained: 0)).to eq(:hold)
    end
  end

  describe ".pause!" do
    it "stops the send and keeps what already went out" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])
      blast.update!(delivery_count: 12)

      expect(described_class.pause!(blast)).to eq(1)

      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_RELAUNCH_GATE)
      expect(blast.delivery_count).to eq(12)
      expect(blast.delivery_status).to eq("paused")
      expect(described_class.state(blast)).to be_nil
    end
  end

  describe "a Redis failure" do
    it "raises out of report_for instead of reporting a healthy wave" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])
      allow($redis).to receive(:get).with(RedisKey.installment_email_complaints(post.id)).and_raise(RedisClient::Error, "connection lost")

      expect { described_class.report_for(blast) }.to raise_error(RedisClient::Error)
    end

    it "raises on a write path rather than reading the gate as absent" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])
      allow($redis).to receive(:get).with(wave_key).and_raise(RedisClient::Error, "connection lost")

      expect { described_class.awaiting_gate!(blast) }.to raise_error(RedisClient::Error)
    end

    it "still answers the read path without raising" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])
      allow($redis).to receive(:get).with(wave_key).and_raise(RedisClient::Error, "connection lost")

      expect(described_class.awaiting_gate?(blast)).to be(false)
    end
  end

  describe "a held gate" do
    it "is not due for another look" do
      described_class.hold!(blast, report: described_class::Report.new(delivered: 10, sent: 10, bounced: 0, complained: 0), why: "Between the thresholds.")

      expect(described_class.gate_due?(blast)).to be(false)
      expect(described_class.awaiting_gate?(blast)).to be(true)
    end

    it "books no further look once a wave has been rechecked the most times allowed" do
      described_class.hold_for_gate!(blast, members: [member(1, "a@example.com")])
      described_class::MAX_WAVE_RECHECKS.times { described_class.rehold!(blast) }
      booked = RelaunchBlastGateJob.jobs.count { _1["args"] == [blast.id] }

      expect(described_class.rehold!(blast)).to eq(described_class::MAX_WAVE_RECHECKS + 1)
      expect(RelaunchBlastGateJob.jobs.count { _1["args"] == [blast.id] }).to eq(booked)
    end
  end
end
