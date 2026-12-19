# frozen_string_literal: true

require "spec_helper"

RSpec.describe PostEmailBlast do
  let(:blast) { create(:post_email_blast) }

  describe ".aggregated", :freeze_time do
    before do
      create(:post_email_blast, requested_at: Time.current, started_at: nil, first_email_delivered_at: nil, last_email_delivered_at: nil, delivery_count: 0)
      create(:post_email_blast, requested_at: 1.day.ago, started_at: 1.day.ago + 30.seconds, first_email_delivered_at: 1.day.ago + 10.minutes, last_email_delivered_at: 1.day.ago + 20.minutes, delivery_count: 15)
      create(:post_email_blast, requested_at: 1.day.ago, started_at: 1.day.ago + 10.seconds, first_email_delivered_at: 1.day.ago + 20.minutes, last_email_delivered_at: 1.day.ago + 40.minutes, delivery_count: 25)
    end

    it "returns the aggregated data" do
      result = PostEmailBlast.aggregated.to_a

      expect(result.size).to eq(2)

      expect(result[0]).to have_attributes(
        date: Date.current,
        total: 1,
        total_delivery_count: 0,
        average_start_latency: nil,
        average_first_email_delivery_latency: nil,
        average_last_email_delivery_latency: nil,
        average_deliveries_per_minute: nil
      )

      expect(result[1]).to have_attributes(
        date: 1.day.ago.to_date,
        total: 2,
        total_delivery_count: 40, # 15 + 25
        average_start_latency: 20.0, # (30 seconds + 10 seconds) / 2
        average_first_email_delivery_latency: 15.minutes.to_f, # (10 minutes + 20 minutes) / 2
        average_last_email_delivery_latency: 30.minutes.to_f, # (20 minutes + 40 minutes) / 2
        average_deliveries_per_minute: 1.375 # (15 deliveries in 10 minutes + 25 deliveries in 20 minutes) / 2
      )
    end
  end

  describe "#delivery_status", :freeze_time do
    let(:post) { create(:installment) }

    it "is sent once completed, or once every recipient was handed off" do
      expect(create(:blast, post:, completed_at: 1.minute.ago).delivery_status).to eq("sent")

      handed_off = create(:blast, post:, requested_at: 2.days.ago, last_email_delivered_at: 2.days.ago, completed_at: nil)
      $redis.set(RedisKey.blast_pending_recipients(handed_off.id), 0)
      expect(handed_off.delivery_status).to eq("sent")
    ensure
      $redis.del(RedisKey.blast_pending_recipients(handed_off.id)) if handed_off
    end

    it "is waiting while a quota deferral is ahead, sending inside the activity threshold, incomplete past it" do
      deferred = create(:blast, :just_requested, post:, requested_at: 5.hours.ago)
      $redis.set(RedisKey.blast_quota_deferred_until(deferred.id), 1.hour.from_now.utc.iso8601)
      expect(deferred.delivery_status).to eq("waiting")

      expect(create(:blast, post:, requested_at: 1.hour.ago, last_email_delivered_at: 10.minutes.ago, completed_at: nil).delivery_status).to eq("sending")
      expect(create(:blast, post:, requested_at: 6.hours.ago, last_email_delivered_at: 45.minutes.ago, completed_at: nil).delivery_status).to eq("incomplete")
      expect(create(:blast, post:, requested_at: 2.days.ago, last_email_delivered_at: 2.days.ago, completed_at: nil).delivery_status).to eq("incomplete")
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(deferred.id)) if deferred
    end
  end

  describe "#delivery_status once a retired newsletter stopped it", :freeze_time do
    let(:post) { create(:audience_post) }

    it "is stopped after delivery began, keeps the delivered count, and isn't offered as never sent" do
      blast = create(:blast, post:, requested_at: 1.day.ago, first_email_delivered_at: 1.day.ago, delivery_count: 12, completed_at: nil)
      expect(PostEmailBlast.expire(blast.id, reason: PostEmailBlast::EXPIRY_NEWSLETTER_RETIRED)).to eq(0)

      expect(PostEmailBlast.stop_for_retired_newsletter(blast.id)).to eq(1)
      # A chunk that was mid-call settles into the cleared pending count afterwards.
      $redis.set(RedisKey.blast_pending_recipients(blast.id), -3)

      blast.reload
      expect(blast.delivery_status).to eq("stopped")
      expect(blast.ended_unsent?).to be(false)
      expect(blast.attributes.slice("delivery_count", "completed_at")).to eq("delivery_count" => 12, "completed_at" => nil)
      expect(PostEmailBlast.stop_for_retired_newsletter(blast.id)).to eq(0)
    ensure
      $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
    end
  end

  describe "#delivery_status once its post can no longer send", :freeze_time do
    let(:post) { create(:audience_post) }

    it "is expired from zero delivered, gives back the day's slot, and is re-sendable if the post comes back" do
      blast = create(:blast, :just_requested, post:)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)

      expect(PostEmailBlast.stop_for_removed_post(blast.id)).to eq(1)

      blast.reload
      expect(blast.attributes.slice("delivery_count", "completed_at")).to eq("delivery_count" => 0, "completed_at" => nil)
      expect(blast.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect(blast.delivery_status).to eq("expired")
      expect(blast.ended_unsent?).to be(true)
      expect($redis.exists?(slot_key)).to eq(false)
    ensure
      $redis.del(slot_key) if blast
    end

    it "keeps the delivered count, the day's slot and drops the deferral marker" do
      blast = create(:blast, post:, requested_at: 1.day.ago, first_email_delivered_at: 1.day.ago, delivery_count: 12, completed_at: nil)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.hour.ago.iso8601)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)

      expect(PostEmailBlast.stop_for_removed_post(blast.id)).to eq(1)

      blast.reload
      expect(blast.attributes.slice("delivery_count", "completed_at")).to eq("delivery_count" => 12, "completed_at" => nil)
      expect(blast.delivery_status).to eq("expired")
      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
      expect($redis.get(slot_key)).to eq("post_blast:#{blast.id}")
      expect(PostEmailBlast.stop_for_removed_post(blast.id)).to eq(0)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id), slot_key) if blast
    end

    it "keeps the day's slot when a provider handoff may already be in flight" do
      blast = create(:blast, :just_requested, post:)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)
      $redis.set(RedisKey.blast_pending_recipients(blast.id), 10_000)

      expect(PostEmailBlast.stop_for_removed_post(blast.id)).to eq(1)

      expect(blast.reload.first_email_delivered_at).to be_nil
      expect($redis.get(slot_key)).to eq("post_blast:#{blast.id}")
    ensure
      $redis.del(RedisKey.blast_pending_recipients(blast.id), slot_key) if blast
    end

    it "gives back the day's slot and reports the stop even when dropping the deferral marker fails" do
      blast = create(:blast, :just_requested, post:)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)
      allow($redis).to receive(:del).and_call_original
      allow($redis).to receive(:del).with(RedisKey.blast_quota_deferred_until(blast.id)).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)

      expect(PostEmailBlast.stop_for_removed_post(blast.id)).to eq(1)

      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect($redis.exists?(slot_key)).to eq(false)
      expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(Redis::CannotConnectError), blast_id: blast.id)
    ensure
      $redis.del(slot_key) if blast
    end

    it "keeps the day's slot and still drops the deferral marker when the pending count cannot be read" do
      blast = create(:blast, :just_requested, post:)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.hour.ago.iso8601)
      allow($redis).to receive(:exists?).and_call_original
      allow($redis).to receive(:exists?).with(RedisKey.blast_pending_recipients(blast.id)).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)

      expect(PostEmailBlast.stop_for_removed_post(blast.id)).to eq(1)

      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect($redis.get(slot_key)).to eq("post_blast:#{blast.id}")
      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
      expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(Redis::CannotConnectError), blast_id: blast.id).once
      expect(PostEmailBlast.stop_for_removed_post(blast.id)).to eq(0)
      expect($redis.get(slot_key)).to eq("post_blast:#{blast.id}")
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id), slot_key) if blast
    end
  end

  describe "#delivery_status once expired", :freeze_time do
    let(:post) { create(:installment) }

    it "is expired, not waiting, even while a stale deferral marker is still ahead" do
      blast = create(:blast, post:, requested_at: 3.days.ago, expired_at: 1.minute.ago, completed_at: nil)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.hour.from_now.utc.iso8601)

      expect(blast.delivery_status).to eq("expired")
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "is expired when the reason is the daily limit, and for a row written before reasons were recorded" do
      by_quota = create(:blast, post:, requested_at: 3.days.ago, expired_at: 1.minute.ago, expiry_reason: PostEmailBlast::EXPIRY_QUOTA, completed_at: nil)
      unrecorded = create(:blast, post:, requested_at: 3.days.ago, expired_at: 1.minute.ago, expiry_reason: nil, completed_at: nil)

      expect([by_quota, unrecorded].map(&:delivery_status)).to eq(%w[expired expired])
    end

    it "is abandoned, not expired, when its send job was lost" do
      blast = create(:blast, post:, requested_at: 20.days.ago, expired_at: 1.minute.ago, expiry_reason: PostEmailBlast::EXPIRY_ABANDONED, completed_at: nil)

      expect(blast.delivery_status).to eq("abandoned")
    end

    it "stays sent when the blast completed" do
      blast = create(:blast, post:, requested_at: 3.days.ago, expired_at: 1.minute.ago, completed_at: 1.minute.ago)

      expect(blast.delivery_status).to eq("sent")
    end
  end

  describe "resend kinds" do
    it "reads a non-opener resend and a last-day note as resends, and a plain send as not" do
      post = create(:installment, :published)

      expect(create(:post_email_blast, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)).to be_resend
      expect(create(:post_email_blast, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)).to be_resend
      expect(create(:post_email_blast, post:, recipient_filter: nil)).not_to be_resend
    end

    it "tells the two resend kinds apart, so each send resolves its own recipients" do
      post = create(:installment, :published)

      expect(create(:post_email_blast, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)).not_to be_to_opened_non_clickers
      expect(create(:post_email_blast, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)).to be_to_opened_non_clickers
    end

    it "rejects an unknown recipient filter" do
      expect(build(:post_email_blast, recipient_filter: "everyone")).not_to be_valid
    end

    it "finds both resend kinds, and no plain send, in the resends scope" do
      post = create(:installment, :published)
      unopened = create(:post_email_blast, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
      note = create(:post_email_blast, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)
      create(:post_email_blast, post:, recipient_filter: nil)

      expect(described_class.resends.ids).to contain_exactly(unopened.id, note.id)
    end
  end

  describe ".never_sent" do
    let(:post) { create(:installment) }

    def lost_blast(requested_at:)
      create(:post_email_blast, :just_requested, post:, requested_at:)
    end

    it "includes a blast whose post only recorded recipients for a later blast of the same post" do
      lost = lost_blast(requested_at: 30.days.ago)
      later = lost_blast(requested_at: 20.days.ago)
      SentPostEmail.create!(post:, email: "buyer@example.com", created_at: later.requested_at + 1.minute)

      expect(described_class.never_sent.ids).to eq([lost.id])
    end

    it "excludes a blast whose post recorded recipients before the next blast was requested" do
      sent = lost_blast(requested_at: 30.days.ago)
      lost_blast(requested_at: 20.days.ago)
      SentPostEmail.create!(post:, email: "buyer@example.com", created_at: sent.requested_at + 1.minute)

      expect(described_class.never_sent.ids).not_to include(sent.id)
    end

    it "does not end the window at a non-opener resend, which records no recipients" do
      sent = lost_blast(requested_at: 30.days.ago)
      create(:post_email_blast, :just_requested, post:, requested_at: 20.days.ago, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
      SentPostEmail.create!(post:, email: "buyer@example.com", created_at: 10.days.ago)

      expect(described_class.never_sent.ids).not_to include(sent.id)
    end

    it "ignores later blasts of other posts" do
      sent = lost_blast(requested_at: 30.days.ago)
      create(:post_email_blast, :just_requested, post: create(:installment), requested_at: 20.days.ago)
      SentPostEmail.create!(post:, email: "buyer@example.com", created_at: 10.days.ago)

      expect(described_class.never_sent.ids).not_to include(sent.id)
    end
  end

  describe ".claim_sender" do
    let(:blast) { create(:blast, :just_requested) }

    it "records the first claim and returns it to every later one" do
      expect(described_class.claim_sender(blast.id, described_class::TEMPORAL)).to eq(described_class::TEMPORAL)
      expect(described_class.claim_sender(blast.id, described_class::SIDEKIQ)).to eq(described_class::TEMPORAL)
      expect(blast.reload.sender).to eq(described_class::TEMPORAL)
    end

    it "returns nil for a blast that doesn't exist" do
      expect(described_class.claim_sender(0, described_class::SIDEKIQ)).to be_nil
    end
  end

  describe ".expire" do
    let(:post) { create(:installment) }
    let!(:blast) { create(:post_email_blast, :just_requested, post:, requested_at: 30.days.ago) }

    it "ends the blasts it is given" do
      expect(described_class.expire([blast.id], reason: described_class::EXPIRY_QUOTA)).to eq(1)
      expect(blast.reload.expiry_reason).to eq(described_class::EXPIRY_QUOTA)
    end

    it "accepts a single id" do
      expect(described_class.expire(blast.id, reason: described_class::EXPIRY_QUOTA)).to eq(1)
    end

    it "accepts a single id when never_sent is set" do
      expect(described_class.expire(blast.id, reason: described_class::EXPIRY_ABANDONED, never_sent: true)).to eq(1)
    end

    it "skips a blast whose post recorded recipients after the candidates were read when never_sent is set" do
      ids = described_class.never_sent.ids
      SentPostEmail.create!(post:, email: "buyer@example.com", created_at: blast.requested_at + 1.minute)

      expect(described_class.expire(ids, reason: described_class::EXPIRY_ABANDONED, never_sent: true)).to eq(0)
      expect(blast.reload.expired_at).to be_nil
    end

    it "still ends a blast that has not recorded recipients when never_sent is set" do
      expect(described_class.expire([blast.id], reason: described_class::EXPIRY_ABANDONED, never_sent: true)).to eq(1)
    end
  end

  describe "Latency metrics", :freeze_time do
    describe "#start_latency" do
      it "returns the difference between requested_at and started_at" do
        expect(blast.start_latency).to eq(5.minutes)
      end

      it "returns nil if started_at is nil" do
        blast.update!(started_at: nil)
        expect(blast.start_latency).to be_nil
      end

      it "returns nil if requested_at is nil" do
        blast.update!(requested_at: nil)
        expect(blast.start_latency).to be_nil
      end
    end

    describe "#first_email_delivery_latency" do
      it "returns the difference between requested_at and first_email_delivered_at" do
        expect(blast.first_email_delivery_latency).to eq(10.minutes)
      end

      it "returns nil if first_email_delivered_at is nil" do
        blast.update!(first_email_delivered_at: nil)
        expect(blast.first_email_delivery_latency).to be_nil
      end

      it "returns nil if requested_at is nil" do
        blast.update!(requested_at: nil)
        expect(blast.first_email_delivery_latency).to be_nil
      end
    end

    describe "#last_email_delivery_latency" do
      it "returns the difference between requested_at and last_email_delivered_at" do
        expect(blast.last_email_delivery_latency).to eq(20.minutes)
      end

      it "returns nil if last_email_delivered_at is nil" do
        blast.update!(last_email_delivered_at: nil)
        expect(blast.last_email_delivery_latency).to be_nil
      end

      it "returns nil if requested_at is nil" do
        blast.update!(requested_at: nil)
        expect(blast.last_email_delivery_latency).to be_nil
      end
    end

    describe "#deliveries_per_minute" do
      it "returns the deliveries per minute" do
        # 1500 deliveries in 10 minutes = 150 deliveries per minute
        expect(blast.deliveries_per_minute).to eq(150.0)
      end

      it "returns nil if last_email_delivered_at is nil" do
        blast.update!(last_email_delivered_at: nil)
        expect(blast.deliveries_per_minute).to be_nil
      end

      it "returns nil if first_email_delivered_at is nil" do
        blast.update!(first_email_delivered_at: nil)
        expect(blast.deliveries_per_minute).to be_nil
      end
    end
  end

  describe ".acknowledge_email_delivery" do
    let(:blast) { create(:post_email_blast, :just_requested) }

    it "sets first_email_delivered_at and last_email_delivered_at to the current time and increment deliveries count", :freeze_time do
      described_class.acknowledge_email_delivery(blast.id)
      blast.reload
      expect(blast.first_email_delivered_at).to eq(Time.current)
      expect(blast.last_email_delivered_at).to eq(Time.current)
      expect(blast.delivery_count).to eq(1)
    end

    it "called twice only updates last_email_delivered_at to the current time" do
      current_time = Time.current

      travel_to current_time do
        described_class.acknowledge_email_delivery(blast.id)
      end

      travel_to current_time + 1.hour do
        described_class.acknowledge_email_delivery(blast.id)
        described_class.flush_delivery_delta!(blast.id)
        blast.reload
        expect(blast.first_email_delivered_at).to eq(1.hour.ago)
        expect(blast.last_email_delivered_at).to eq(Time.current)
        expect(blast.delivery_count).to eq(2)
      end
    end

    it "buffers every delivery after the first instead of writing the row" do
      described_class.acknowledge_email_delivery(blast.id, by: 10)

      expect do
        5.times { described_class.acknowledge_email_delivery(blast.id, by: 100) }
      end.not_to change { blast.reload.delivery_count }

      expect(blast.reload.delivery_count).to eq(10)
      expect($redis.sismember(RedisKey.blast_delivery_delta_ids, blast.id)).to be(true)

      described_class.flush_delivery_delta!(blast.id)
      expect(blast.reload.delivery_count).to eq(510)
      expect($redis.sismember(RedisKey.blast_delivery_delta_ids, blast.id)).to be(false)
    end

    it "records the earliest and latest buffered delivery, not the order they arrive in" do
      described_class.acknowledge_email_delivery(blast.id, by: 1)
      first_at = blast.reload.first_email_delivered_at

      described_class.acknowledge_email_delivery(blast.id, by: 1)
      later = Time.current + 30.seconds
      travel_to later do
        described_class.acknowledge_email_delivery(blast.id, by: 1)
      end
      described_class.flush_delivery_delta!(blast.id)

      blast.reload
      expect(blast.delivery_count).to eq(3)
      expect(blast.first_email_delivered_at).to eq(first_at)
      expect(blast.last_email_delivered_at).to eq(later.change(usec: 0))
    end

    it "writes through when Redis is down" do
      allow($redis).to receive(:set).and_raise(Redis::BaseError)

      expect do
        described_class.acknowledge_email_delivery(blast.id, by: 7)
      end.to change { blast.reload.delivery_count }.from(0).to(7)
    end

    it "does not count a delivery that lands mid-flush twice or lose it" do
      described_class.acknowledge_email_delivery(blast.id, by: 1)
      2.times { described_class.acknowledge_email_delivery(blast.id, by: 10) }

      allow(described_class).to receive(:write_delivery_delta!).and_wrap_original do |m, *args, **kwargs|
        described_class.acknowledge_email_delivery(blast.id, by: 3)
        m.call(*args, **kwargs)
      end

      described_class.flush_delivery_delta!(blast.id)
      expect(blast.reload.delivery_count).to eq(21)

      allow(described_class).to receive(:write_delivery_delta!).and_call_original
      expect($redis.sismember(RedisKey.blast_delivery_delta_ids, blast.id)).to be(true)

      described_class.flush_delivery_delta!(blast.id)
      expect(blast.reload.delivery_count).to eq(24)
      expect($redis.sismember(RedisKey.blast_delivery_delta_ids, blast.id)).to be(false)
    end

    it "puts a claimed delta back when the row update fails" do
      described_class.acknowledge_email_delivery(blast.id, by: 1)
      2.times { described_class.acknowledge_email_delivery(blast.id, by: 10) }

      allow(described_class).to receive(:write_delivery_delta!).and_raise(ActiveRecord::StatementInvalid)
      expect do
        described_class.flush_delivery_delta!(blast.id)
      end.to raise_error(ActiveRecord::StatementInvalid)
      expect(blast.reload.delivery_count).to eq(1)

      allow(described_class).to receive(:write_delivery_delta!).and_call_original
      described_class.flush_delivery_delta!(blast.id)
      expect(blast.reload.delivery_count).to eq(21)
    end

    it "does not move last_email_delivered_at backwards when an older delta flushes after a newer one" do
      described_class.acknowledge_email_delivery(blast.id, by: 1)
      later = Time.current + 1.minute
      travel_to later do
        described_class.acknowledge_email_delivery(blast.id, by: 1)
        described_class.flush_delivery_delta!(blast.id)
      end

      travel_to later - 30.seconds do
        described_class.buffer_delivery_delta(blast.id, by: 1, at: Time.current)
        described_class.flush_delivery_delta!(blast.id)
      end

      blast.reload
      expect(blast.last_email_delivered_at).to eq(later.change(usec: 0))
      expect(blast.delivery_count).to eq(3)
    end

    it "ignores a non-positive count" do
      described_class.acknowledge_email_delivery(blast.id, by: 0)
      described_class.flush_delivery_delta!(blast.id)

      blast.reload
      expect(blast.delivery_count).to eq(0)
      expect(blast.first_email_delivered_at).to be_nil
    end
  end

  describe ".format_datetime" do
    it "returns a string without the timezone" do
      expect(described_class.format_datetime(Time.zone.local(2001, 2, 3, 4, 5, 6))).to eq("2001-02-03 04:05:06")
    end

    it "returns nil if the datetime is nil" do
      expect(described_class.format_datetime(nil)).to be_nil
    end
  end
end
