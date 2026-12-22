# frozen_string_literal: true

require "spec_helper"

describe AlertOnStalledPostEmailBlastsJob do
  let(:post) { create(:installment, :published) }

  def stalled_blast(requested_hours_ago: 6, post: self.post, delivery_count: 0, started: true)
    requested_at = requested_hours_ago.hours.ago
    started_at = started ? requested_at + 1.minute : nil
    # Factory default last_email is 10 minutes ago (still-sending). A stalled fixture must
    # look idle or last_email_recent? would classify every candidate as running.
    create(:post_email_blast, post:, requested_at:, started_at:, completed_at: nil, delivery_count:,
                              first_email_delivered_at: started_at, last_email_delivered_at: started_at)
  end

  def stub_sidekiq(dead: [], retrying: [], busy: [], queued: [], queued_slices: [])
    @dead_jobs = dead.index_with { |id| fake_sidekiq_job(id) }
    dead_set = instance_double(Sidekiq::DeadSet)
    allow(Sidekiq::DeadSet).to receive(:new).and_return(dead_set)
    allow(dead_set).to receive(:scan) do |_match, &block|
      @dead_jobs.each_value { |job| block.call(job) }
    end

    retry_set = instance_double(Sidekiq::RetrySet)
    allow(Sidekiq::RetrySet).to receive(:new).and_return(retry_set)
    allow(retry_set).to receive(:scan) do |_match, &block|
      retrying.each { |id| block.call(fake_sidekiq_job(id)) }
    end

    queue = queued.map { |id| fake_sidekiq_job(id) }
    allow(Sidekiq::Queue).to receive(:new).with("default").and_return(queue)
    slices = queued_slices.each_with_index.map do |id, index|
      instance_double(Sidekiq::JobRecord, klass: "SendPostBlastEmailsSliceJob", jid: "slice-#{index}", args: [id, "partition", index, 2, []])
    end
    allow(Sidekiq::Queue).to receive(:new).with("post_blasts").and_return(slices)

    workers = instance_double(Sidekiq::Workers)
    allow(Sidekiq::Workers).to receive(:new).and_return(workers)
    allow(workers).to receive(:each) do |&block|
      busy.each do |id|
        # Production hands the payload back as a JSON string, so the fixture does too.
        block.call("pid", "tid", { "payload" => { "class" => "SendPostBlastEmailsJob", "args" => [id] }.to_json })
      end
    end
  end

  def fake_sidekiq_job(blast_id)
    instance_double(Sidekiq::SortedEntry, klass: "SendPostBlastEmailsJob", args: [blast_id], retry: nil, delete: nil)
  end

  before do
    allow(InternalNotificationWorker).to receive(:perform_async)
    allow(SendPostBlastEmailsJob).to receive(:perform_async)
  end

  it "reports a stalled blast with its dead-set disposition and per-blast delivered count" do
    blast = stalled_blast(delivery_count: 6800)
    stub_sidekiq(dead: [blast.id])

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async) do |room, subject, message|
      expect(room).to eq("payments")
      expect(subject).to eq("Stalled post email blasts")
      expect(message).to include("1 email blast requested more than")
      expect(message).to include("blast #{blast.id}")
      expect(message).to include("6800 delivered, DEAD")
    end
  end

  it "stays silent when every blast completed or is under the stall threshold" do
    create(:post_email_blast, post:, requested_at: 6.hours.ago, started_at: 6.hours.ago, completed_at: 5.hours.ago)
    create(:post_email_blast, post:, requested_at: 1.hour.ago, started_at: 1.hour.ago, completed_at: nil)
    stub_sidekiq

    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end

  it "ignores stalls older than the lookback so historical rows do not bury new ones" do
    stalled_blast(requested_hours_ago: 15 * 24)
    stub_sidekiq

    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end

  it "reports a blast whose send job never ran at all" do
    blast = stalled_blast(started: false)
    stub_sidekiq

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
      expect(message).to match(/blast #{blast.id}.*\[never started\].*UNACCOUNTED/)
    end
  end

  it "distinguishes running, queued, retrying and unaccounted blasts" do
    running = stalled_blast
    queued = stalled_blast(post: create(:installment, :published))
    retrying = stalled_blast(post: create(:installment, :published))
    lost = stalled_blast(post: create(:installment, :published))
    stub_sidekiq(busy: [running.id], queued: [queued.id], retrying: [retrying.id])

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
      expect(message).to match(/blast #{running.id}.*RUNNING/)
      expect(message).to match(/blast #{queued.id}.*QUEUED/)
      expect(message).to match(/blast #{retrying.id}.*RETRYING/)
      expect(message).to match(/blast #{lost.id}.*UNACCOUNTED/)
    end
  end

  it "says the scan was truncated instead of presenting a cut page as the total" do
    stub_const("#{described_class}::MAX_CANDIDATES_SCANNED", 1)
    stalled_blast
    stalled_blast(post: create(:installment, :published))
    stub_sidekiq

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
      expect(message).to include("At least 1 email blast")
      expect(message).to include("The scan stopped at 1 incomplete blasts")
    end
  end

  describe ".auto_resume_eligible?" do
    before { Feature.activate(:auto_resume_stalled_post_blasts) }
    after { Feature.deactivate(:auto_resume_stalled_post_blasts) }

    it "is true while the next scan still lands inside the resume window, and past it only while recipients are still owed" do
      recent = stalled_blast(requested_hours_ago: 6)
      # Inside the window now, but the next scan (up to six hours away) will find it past 24h.
      leaving = stalled_blast(requested_hours_ago: 23)
      old = stalled_blast(requested_hours_ago: 30)

      expect(described_class.auto_resume_eligible?(recent)).to eq(true)
      expect(described_class.auto_resume_eligible?(leaving)).to eq(false)
      expect(described_class.auto_resume_eligible?(old)).to eq(false)

      $redis.set(RedisKey.blast_pending_recipients(old.id), 12)
      expect(described_class.auto_resume_eligible?(old)).to eq(true)
    ensure
      $redis.del(RedisKey.blast_pending_recipients(old.id)) if old
    end

    it "is false once fewer than two scans remain inside the lookback, so a held resume cannot be promised" do
      blast = stalled_blast(requested_hours_ago: (described_class::LOOKBACK - 8.hours).in_hours)
      $redis.set(RedisKey.blast_pending_recipients(blast.id), 12)

      expect(described_class.auto_resume_eligible?(blast)).to eq(false)
    ensure
      $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
    end

    it "is false for completed blasts, non-opener resends, and when auto-resume is off" do
      expect(described_class.auto_resume_eligible?(stalled_blast.tap { _1.update!(completed_at: Time.current) })).to eq(false)
      expect(described_class.auto_resume_eligible?(stalled_blast.tap { _1.update!(recipient_filter: "unopened") })).to eq(false)

      Feature.deactivate(:auto_resume_stalled_post_blasts)
      expect(described_class.auto_resume_eligible?(stalled_blast)).to eq(false)
    end
  end

  describe "quick scan" do
    before { Feature.activate(:auto_resume_stalled_post_blasts) }
    after { Feature.deactivate(:auto_resume_stalled_post_blasts) }

    # A blast killed mid-send: started an hour ago, silent past EMAIL_ACTIVITY_THRESHOLD, still owed.
    def killed_mid_send(requested_minutes_ago: 60, silent_minutes: 40, post: self.post, **attrs)
      requested_at = requested_minutes_ago.minutes.ago
      create(:post_email_blast, post:, requested_at:, started_at: requested_at, completed_at: nil, delivery_count: 800,
                                first_email_delivered_at: requested_at, last_email_delivered_at: silent_minutes.minutes.ago, **attrs)
    end

    it "resumes a blast that went silent mid-send long before the stall threshold, without emailing" do
      blast = killed_mid_send
      stub_sidekiq

      described_class.new.perform(described_class::QUICK_MODE)

      expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
      expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(true)
      expect(InternalNotificationWorker).not_to have_received(:perform_async)
    end

    it "leaves a blast alone while it still delivers, while a sender is visible, or before it ever delivered" do
      sending = killed_mid_send(silent_minutes: 5)
      busy = killed_mid_send
      queued = killed_mid_send
      never_delivered = create(:post_email_blast, post:, requested_at: 2.hours.ago, started_at: nil, completed_at: nil,
                                                  first_email_delivered_at: nil, last_email_delivered_at: nil)
      stub_sidekiq(busy: [busy.id], queued: [queued.id])

      described_class.new.perform(described_class::QUICK_MODE)

      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      [sending, busy, queued, never_delivered].each do |blast|
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
      end
    end

    it "leaves a blast alone while its slices wait in the post_blasts queue" do
      blast = killed_mid_send
      stub_sidekiq(queued_slices: [blast.id])

      described_class.new.perform(described_class::QUICK_MODE)

      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
    end

    it "shows a queued split as sending before the first delivery, even with auto-resume off" do
      Feature.deactivate(:auto_resume_stalled_post_blasts)
      blast = stalled_blast(started: false)
      key = RedisKey.blast_active_slice_partition(blast.id)
      $redis.set(key, "partition")
      stub_sidekiq(queued_slices: [blast.id])

      described_class.new.perform(described_class::QUICK_MODE)

      expect(blast.delivery_status).to eq("sending")
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      $redis.set(key, "replacement")
      expect(blast.delivery_status).to eq("incomplete")
      $redis.set(key, "partition")
      stub_sidekiq
      described_class.new.perform(described_class::QUICK_MODE)
      expect(blast.delivery_status).to eq("incomplete")
    ensure
      $redis.del(key)
    end

    it "stops showing sending as soon as the last queued slice fails" do
      blast = killed_mid_send
      key = RedisKey.blast_active_slice_partition(blast.id)
      $redis.set(key, "partition")
      stub_sidekiq(queued_slices: [blast.id, blast.id])
      described_class.new.perform(described_class::QUICK_MODE)

      allow(PostEmailBlast).to receive(:find).with(blast.id).and_raise(ActiveRecord::RecordNotFound)
      2.times do |index|
        expect(blast.delivery_status).to eq("sending")
        slice = SendPostBlastEmailsSliceJob.new
        slice.jid = "slice-#{index}"
        expect { slice.perform(blast.id, "partition", index, 2, []) }.to raise_error(ActiveRecord::RecordNotFound)
      end

      expect(blast.delivery_status).to eq("incomplete")
    ensure
      $redis.del(key, RedisKey.queued_blast_slices)
    end

    it "shows the last slice as sending after a worker takes it" do
      blast = killed_mid_send
      key = RedisKey.blast_active_slice_partition(blast.id)
      $redis.set(key, "partition")
      stub_sidekiq
      payload = { "class" => "SendPostBlastEmailsSliceJob", "args" => [blast.id, "partition", 0, 1, []], "jid" => "last" }
      worker = ["pid", "tid", { "payload" => payload.to_json }]
      allow(Sidekiq::Workers).to receive(:new).and_return([worker])

      described_class.new.perform(described_class::QUICK_MODE)

      expect(blast.delivery_status).to eq("sending")
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
    ensure
      $redis.del(key, RedisKey.queued_blast_slices)
    end

    it "does not restore a slice that finished between the queue scan and the worker scan" do
      blast = killed_mid_send
      key = RedisKey.blast_active_slice_partition(blast.id)
      $redis.set(key, "partition")
      stub_sidekiq(queued_slices: [blast.id])
      allow(QueuedPostBlastSlices).to receive(:replace).and_wrap_original do |method, *args, **kwargs|
        QueuedPostBlastSlices.remove(blast.id, "partition", "slice-0")
        method.call(*args, **kwargs)
      end

      described_class.new.perform(described_class::QUICK_MODE)

      expect(blast.delivery_status).to eq("incomplete")
    ensure
      $redis.del(key, RedisKey.queued_blast_slices)
    end

    it "recognizes slices that older workers put on the parent queue" do
      blast = killed_mid_send
      key = RedisKey.blast_active_slice_partition(blast.id)
      $redis.set(key, "partition")
      stub_sidekiq
      slice = instance_double(Sidekiq::JobRecord, klass: "SendPostBlastEmailsSliceJob", jid: "old-slice", args: [blast.id, "partition", 0, 2, []])
      allow(Sidekiq::Queue).to receive(:new).with("default").and_return([slice])

      described_class.new.perform(described_class::QUICK_MODE)

      expect(blast.delivery_status).to eq("sending")
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
    ensure
      $redis.del(key, RedisKey.queued_blast_slices)
    end

    it "does not resume past the resume window or a blast already resumed once" do
      old = killed_mid_send(requested_minutes_ago: (described_class::AUTO_RESUME_WINDOW + 1.hour).in_minutes.to_i)
      resumed = killed_mid_send
      $redis.set(RedisKey.stalled_blast_auto_resumed(resumed.id), Time.current.iso8601)
      stub_sidekiq

      described_class.new.perform(described_class::QUICK_MODE)

      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      expect(InternalNotificationWorker).not_to have_received(:perform_async)
      expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(old.id))).to be(false)
    end

    it "holds a non-opener resend with no dead entry, as the full scan does" do
      blast = killed_mid_send(recipient_filter: "unopened")
      stub_sidekiq

      described_class.new.perform(described_class::QUICK_MODE)

      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      expect(InternalNotificationWorker).not_to have_received(:perform_async)
      expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
    end

    it "does nothing while the flag is off" do
      Feature.deactivate(:auto_resume_stalled_post_blasts)
      killed_mid_send
      stub_sidekiq

      described_class.new.perform(described_class::QUICK_MODE)

      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
    end
  end

  describe "auto-resume" do
    context "when :auto_resume_stalled_post_blasts is active" do
      before { Feature.activate(:auto_resume_stalled_post_blasts) }
      after { Feature.deactivate(:auto_resume_stalled_post_blasts) }

      it "re-enqueues a DEAD blast inside the resume window and marks it resumed once" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect(@dead_jobs.fetch(blast.id)).to have_received(:delete)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(true)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      # `retry` re-pushes the dead entry's ORIGINAL jid, and super_fetch's poison-pill guard
      # counts orphan recoveries per jid — a blast it already killed is killed again before it
      # delivers anything, silently (gumroad-private#2338).
      it "never re-pushes the dead entry's own jid, which super_fetch would kill again" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(@dead_jobs.fetch(blast.id)).not_to have_received(:retry)
        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
      end

      # The reverse order can leave a blast with neither a dead entry nor a sender, and an
      # UNACCOUNTED non-opener resend is held for a human indefinitely.
      it "keeps the dead entry when the fresh enqueue fails" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq(dead: [blast.id])
        allow(SendPostBlastEmailsJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)

        expect { described_class.new.perform }.to raise_error(Redis::CannotConnectError)

        expect(@dead_jobs.fetch(blast.id)).not_to have_received(:delete)
      end

      it "re-enqueues an UNACCOUNTED blast inside the resume window" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      # A resume would only run the sender, which ends such a blast itself — so the blast's one
      # auto-resume marker would be spent on a row that can never deliver anything.
      it "ends a DEAD blast whose post was deleted instead of spending its auto-resume" do
        blast = stalled_blast(requested_hours_ago: 6)
        post.mark_deleted!
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
        expect(blast.reload).to have_attributes(completed_at: nil, expiry_reason: PostEmailBlast::EXPIRY_POST_REMOVED)
        expect(blast.expired_at).to be_within(5.seconds).of(Time.current)
      end

      it "ends an UNACCOUNTED blast whose post was unpublished" do
        blast = stalled_blast(requested_hours_ago: 6)
        post.update!(published_at: nil)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      end

      # Past the resume window such a row would otherwise be HELD for a human, who has nothing to
      # decide: no resume can deliver it.
      it "ends a blast past the resume window whose post has emails turned off" do
        blast = stalled_blast(requested_hours_ago: 30)
        post.update!(send_emails: false, shown_on_profile: true)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
        expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      end

      it "reports an ended blast alongside the HELD rows" do
        ended = stalled_blast(requested_hours_ago: 6)
        held = stalled_blast(requested_hours_ago: 30, post: create(:installment, :published))
        post.mark_deleted!
        stub_sidekiq

        described_class.new.perform

        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{held.id}.*HELD \(past/)
          expect(message).to match(/blast #{ended.id}.*ENDED \(its post can no longer send\)/)
        end
      end

      it "holds a blast past the resume window for a human" do
        blast = stalled_blast(requested_hours_ago: 30)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(@dead_jobs.fetch(blast.id)).not_to have_received(:delete)
        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{blast.id}.*HELD \(past/)
        end
      end

      # Held rows are the mail's whole reason to exist, so acted rows must not take their slots.
      it "reports the HELD rows it was sent for ahead of auto-resumed ones" do
        stub_const("#{described_class}::MAX_REPORTED", 1)
        resumed = stalled_blast(requested_hours_ago: 6)
        held = stalled_blast(requested_hours_ago: 30, post: create(:installment, :published))
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(resumed.id)
        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{held.id}.*HELD \(past/)
          expect(message).not_to match(/blast #{resumed.id} \(post/)
          expect(message).to include("…and 1 more.")
        end
      end

      it "never resumes the same blast twice" do
        blast = stalled_blast(requested_hours_ago: 6)
        $redis.set(RedisKey.stalled_blast_auto_resumed(blast.id), Time.current.iso8601)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{blast.id}.*HELD \(already auto-resumed/)
        end
      end

      it "retries again after the resume marker expires" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq

        described_class.new.perform
        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id).once

        $redis.del(RedisKey.stalled_blast_auto_resumed(blast.id))
        described_class.new.perform
        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id).twice
      end

      it "expires the resume marker after the stall threshold, not the lookback" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq
        allow($redis).to receive(:set).and_call_original
        expect($redis).to receive(:set).with(
          RedisKey.stalled_blast_auto_resumed(blast.id),
          anything,
          hash_including(nx: true, ex: described_class::STALL_THRESHOLD.to_i)
        ).and_call_original

        described_class.new.perform
      end

      it "treats a blast that emailed inside the activity threshold as running even without a Sidekiq worker" do
        blast = stalled_blast(requested_hours_ago: 6)
        blast.update!(last_email_delivered_at: 10.minutes.ago)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "resumes a blast whose last email is older than the activity threshold when no sender is visible" do
        blast = stalled_blast(requested_hours_ago: 6)
        blast.update!(last_email_delivered_at: 45.minutes.ago)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 12)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(true)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      ensure
        $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
      end

      describe "a blast older than the lookback that never delivered" do
        def old_blast(**attrs)
          create(:post_email_blast, post:, requested_at: (described_class::LOOKBACK + 1.day).ago, started_at: nil, completed_at: nil,
                                    first_email_delivered_at: nil, last_email_delivered_at: nil, delivery_count: 0, **attrs)
        end

        it "ends as not sent, so it stops showing as unfinished" do
          blast = old_blast
          stub_sidekiq

          described_class.new.perform

          expect(blast.reload.expired_at).to be_present
          expect(blast.expiry_reason).to eq(PostEmailBlast::EXPIRY_ABANDONED)
          expect(blast.delivery_status).to eq("abandoned")
          expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        end

        it "still runs the stalled-blast scan when the expiry query fails" do
          stalled_blast
          stub_sidekiq
          allow(PostEmailBlast).to receive(:never_sent).and_raise(ActiveRecord::StatementInvalid, "lock wait timeout")
          expect(ErrorNotifier).to receive(:notify).with(instance_of(ActiveRecord::StatementInvalid))

          expect { described_class.new.perform }.not_to raise_error
          expect(SendPostBlastEmailsJob).to have_received(:perform_async)
        end

        it "leaves a blast alone when its post already recorded recipients, even without a delivery stamp" do
          blast = old_blast(started_at: (described_class::LOOKBACK + 1.day).ago)
          SentPostEmail.create!(post:, email: "buyer@example.com", created_at: blast.requested_at + 1.minute)
          stub_sidekiq

          described_class.new.perform

          expect(blast.reload.expired_at).to be_nil
        end

        it "ends a lost blast when only a later blast of the same post recorded recipients" do
          lost = old_blast(requested_at: (described_class::LOOKBACK + 3.days).ago)
          later = old_blast(requested_at: (described_class::LOOKBACK + 1.day).ago, first_email_delivered_at: 1.day.ago)
          SentPostEmail.create!(post:, email: "buyer@example.com", created_at: later.requested_at + 1.minute)
          stub_sidekiq

          described_class.new.perform

          expect(lost.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_ABANDONED)
          expect(later.reload.expired_at).to be_nil
        end

        it "leaves a non-opener resend alone, since resends record no sent_post_emails rows" do
          resend = old_blast(recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
          stub_sidekiq

          described_class.new.perform

          expect(resend.reload.expired_at).to be_nil
        end

        it "still ends a blast whose post only recorded recipients before it was requested" do
          blast = old_blast(started_at: (described_class::LOOKBACK + 1.day).ago)
          SentPostEmail.create!(post:, email: "buyer@example.com", created_at: blast.requested_at - 1.day)
          stub_sidekiq

          described_class.new.perform

          expect(blast.reload.expired_at).to be_present
        end

        it "leaves blasts that delivered, completed or are inside the lookback alone" do
          delivered = old_blast(first_email_delivered_at: 15.days.ago, delivery_count: 3)
          completed = old_blast(completed_at: 14.days.ago)
          recent = stalled_blast
          ancient = create(:post_email_blast, post:, requested_at: (2 * described_class::LOOKBACK + 1.day).ago, completed_at: nil)
          stub_sidekiq

          described_class.new.perform

          expect([delivered, completed, recent, ancient].map { _1.reload.expired_at }).to all(be_nil)
        end
      end

      it "ignores an expired blast, which has no sender left to resume" do
        blast = stalled_blast
        blast.update!(expired_at: 1.hour.ago)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
        expect(described_class.auto_resume_eligible?(blast)).to eq(false)
      end

      it "reports a quota-deferred blast as DEFERRED and leaves it alone" do
        blast = stalled_blast
        $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 5.hours.from_now.iso8601)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to eq(false)
      ensure
        $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
      end

      it "resumes a quota-deferred blast whose recorded deferral has passed, even past the window" do
        # Quota rejection happens before any recipients are recorded as owed, so only the
        # lapsed marker says this blast is late; without it the row would be HELD.
        blast = stalled_blast(requested_hours_ago: 30)
        $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.minute.ago.iso8601)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
      ensure
        $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
      end

      it "resumes a blast past the window when recipients are still owed" do
        blast = stalled_blast(requested_hours_ago: 30)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 12)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect(@dead_jobs.fetch(blast.id)).to have_received(:delete)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "holds the blast when a concurrent run wins the NX claim between the check and the resume" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq
        marker = RedisKey.stalled_blast_auto_resumed(blast.id)
        allow($redis).to receive(:exists?).and_call_original
        allow($redis).to receive(:exists?).with(marker).and_return(false)
        allow($redis).to receive(:set).with(marker, anything, hash_including(nx: true)).and_return(false)

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{blast.id}.*HELD \(already auto-resumed/)
        end
      end

      it "never auto-resumes an UNACCOUNTED non-opener resend, even inside the window" do
        blast = stalled_blast(requested_hours_ago: 6)
        blast.update!(recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{blast.id}.*UNACCOUNTED → HELD \(non-opener/)
        end
      end

      it "still resumes a DEAD non-opener resend, since its dead entry proves no sender is running" do
        blast = stalled_blast(requested_hours_ago: 6)
        blast.update!(recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect(@dead_jobs.fetch(blast.id)).to have_received(:delete)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "skips the resume without burning the once-per-blast marker when the sender reappears at action time" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq
        job = described_class.new
        allow(job).to receive(:busy_blast_ids).and_return([], [blast.id])

        job.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "does not touch RUNNING, QUEUED, or RETRYING blasts" do
        running = stalled_blast
        queued_blast = stalled_blast(post: create(:installment, :published))
        retrying = stalled_blast(post: create(:installment, :published))
        stub_sidekiq(busy: [running.id], queued: [queued_blast.id], retrying: [retrying.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "does not resume a split blast while a slice job is still queued" do
        blast = stalled_blast
        queue = [instance_double(Sidekiq::JobRecord, klass: "SendPostBlastEmailsSliceJob", args: [blast.id, 0, 2, []])]
        allow(Sidekiq::Queue).to receive(:new).with("default").and_return([])
        allow(Sidekiq::Queue).to receive(:new).with("post_blasts").and_return(queue)
        dead_set = instance_double(Sidekiq::DeadSet)
        allow(Sidekiq::DeadSet).to receive(:new).and_return(dead_set)
        allow(dead_set).to receive(:scan)
        retry_set = instance_double(Sidekiq::RetrySet)
        allow(Sidekiq::RetrySet).to receive(:new).and_return(retry_set)
        allow(retry_set).to receive(:scan)
        workers = instance_double(Sidekiq::Workers)
        allow(Sidekiq::Workers).to receive(:new).and_return(workers)
        allow(workers).to receive(:each)

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "treats a slice job in the busy set as a live sender" do
        blast = stalled_blast
        workers = instance_double(Sidekiq::Workers)
        allow(Sidekiq::Workers).to receive(:new).and_return(workers)
        allow(workers).to receive(:each) do |&block|
          block.call("pid", "tid", { "payload" => { "class" => "SendPostBlastEmailsSliceJob", "args" => [blast.id, 0, 2, [1, 2]] }.to_json })
        end

        expect(described_class.new.send(:busy_blast_ids)).to include(blast.id)
      end
    end

    context "when the blast already finished delivering" do
      before { Feature.activate(:auto_resume_stalled_post_blasts) }
      after { Feature.deactivate(:auto_resume_stalled_post_blasts) }

      def fully_delivered_blast(**args)
        blast = stalled_blast(**args)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 0)
        blast
      end

      it "resumes a DEAD blast so the send job stamps it" do
        blast = fully_delivered_blast(requested_hours_ago: 6)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect(@dead_jobs.fetch(blast.id)).to have_received(:delete)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "resumes past the window and after a previous auto-resume, since it cannot double-send" do
        blast = fully_delivered_blast(requested_hours_ago: 30)
        $redis.set(RedisKey.stalled_blast_auto_resumed(blast.id), Time.current.iso8601)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end

      it "resumes an UNACCOUNTED non-opener resend, which the double-delivery hold would otherwise block" do
        blast = fully_delivered_blast(requested_hours_ago: 6)
        blast.update!(recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
      end

      it "leaves the once-per-blast resume marker unspent" do
        blast = fully_delivered_blast(requested_hours_ago: 6)
        stub_sidekiq

        described_class.new.perform

        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
        expect($redis.exists?(RedisKey.stalled_blast_completion_resumed(blast.id))).to be(true)
      end

      it "resumes only once, even across runs" do
        blast = fully_delivered_blast(requested_hours_ago: 6)
        stub_sidekiq

        described_class.new.perform
        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id).once
      end

      it "skips a blast whose sender reappeared at action time" do
        blast = fully_delivered_blast(requested_hours_ago: 6)
        stub_sidekiq(busy: [blast.id])

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_completion_resumed(blast.id))).to be(false)
      end

      it "takes the ordinary resume route when recipients are still owed" do
        blast = stalled_blast(requested_hours_ago: 6)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 12)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).to have_received(:perform_async).with(blast.id)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(true)
        expect(InternalNotificationWorker).not_to have_received(:perform_async)
      end
    end

    context "when the flag is off" do
      it "reports a fully delivered blast without enqueueing anything" do
        blast = stalled_blast(requested_hours_ago: 6)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 0)
        stub_sidekiq

        described_class.new.perform

        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_completion_resumed(blast.id))).to be(false)
        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{blast.id}.*WOULD RESUME TO COMPLETE \(dry run/)
        end
      end

      it "never truncates action rows out of the report" do
        stub_const("#{described_class}::MAX_REPORTED", 1)
        resumable = stalled_blast(requested_hours_ago: 6)
        running = stalled_blast(requested_hours_ago: 5, post: create(:installment, :published))
        stub_sidekiq(busy: [running.id])

        described_class.new.perform

        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to match(/blast #{resumable.id}.*WOULD RESUME/)
          expect(message).to include("…and 1 more.")
        end
      end

      it "reports WOULD RESUME without touching anything" do
        blast = stalled_blast(requested_hours_ago: 6)
        stub_sidekiq(dead: [blast.id])

        described_class.new.perform

        expect(@dead_jobs.fetch(blast.id)).not_to have_received(:delete)
        expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
        expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
        expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
          expect(message).to include("Auto-resume is DRY RUN")
          expect(message).to match(/blast #{blast.id}.*DEAD → WOULD RESUME/)
        end
      end
    end
  end

  describe "a blast stopped because its newsletter retired" do
    it "is neither resumed nor reported after it already delivered" do
      seller = create(:user)
      audience_post = create(:audience_post, :published, seller:)
      create(:active_follower, user: seller)
      blast = stalled_blast(post: audience_post, delivery_count: 1)
      $redis.set(RedisKey.blast_pending_recipients(blast.id), 12)
      $redis.set(RedisKey.blast_active_slice_partition(blast.id), "partition")
      FeatureAnnouncementNewsletterCutover.create!(seller:, state: "retired", cutoff_at: 1.day.ago, retired_at: Time.current)
      stub_sidekiq

      SendPostBlastEmailsSliceJob.new.perform(blast.id, "partition", 0, 1, AudienceMember.where(seller_id: seller.id).ids)

      expect(blast.reload.delivery_status).to eq("stopped")
      [true, false].each do |live|
        live ? Feature.activate(:auto_resume_stalled_post_blasts) : Feature.deactivate(:auto_resume_stalled_post_blasts)
        expect(described_class.auto_resume_eligible?(blast)).to be(false)
        described_class.new.perform
      end
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      expect(InternalNotificationWorker).not_to have_received(:perform_async)
    ensure
      Feature.deactivate(:auto_resume_stalled_post_blasts)
      $redis.del(RedisKey.blast_pending_recipients(blast.id), RedisKey.blast_active_slice_partition(blast.id)) if blast
    end
  end

  describe "a blast sending on Temporal" do
    let(:client) { instance_double(Temporalio::Client, signal_with_start_workflow: nil) }

    before do
      Feature.activate(:auto_resume_stalled_post_blasts)
      allow(TemporalClient).to receive(:instance).and_return(client)
    end
    after { Feature.deactivate(:auto_resume_stalled_post_blasts) }

    def temporal_blast
      blast = stalled_blast(requested_hours_ago: 6)
      blast.update!(sender: PostEmailBlast::TEMPORAL)
      blast
    end

    it "leaves a blast whose workflow is running, whatever Sidekiq shows" do
      blast = temporal_blast
      allow(PostBlastSender).to receive(:workflow_running?).with(blast.id).and_return(true)
      stub_sidekiq

      described_class.new.perform

      expect(client).not_to have_received(:signal_with_start_workflow)
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
    end

    it "leaves blasts alone while Temporal doesn't answer, asking it once per run" do
      blasts = [temporal_blast, temporal_blast]
      allow(PostBlastSender).to receive(:workflow_running?).and_raise(TemporalClient::Unavailable)
      stub_sidekiq

      described_class.new.perform

      expect(PostBlastSender).to have_received(:workflow_running?).once
      expect(client).not_to have_received(:signal_with_start_workflow)
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      expect(blasts.map { $redis.exists?(RedisKey.stalled_blast_auto_resumed(_1.id)) }).to eq([false, false])
    end

    it "holds a blast for a human when Temporal doesn't take the resume, giving the marker back" do
      blast = temporal_blast
      allow(PostBlastSender).to receive(:workflow_running?).with(blast.id).and_return(false)
      allow(client).to receive(:signal_with_start_workflow)
        .and_raise(Temporalio::Error::RPCError.new("down", code: Temporalio::Error::RPCError::Code::UNAVAILABLE, raw_grpc_status: nil))
      allow(InternalNotificationWorker).to receive(:perform_async)
      stub_sidekiq

      described_class.new.perform

      expect($redis.exists?(RedisKey.stalled_blast_auto_resumed(blast.id))).to be(false)
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
      expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
        expect(message).to match(/blast #{blast.id}.*HELD \(Temporal sends it/)
      end
    end

    it "resumes on Temporal a blast whose workflow is no longer running" do
      blast = temporal_blast
      allow(PostBlastSender).to receive(:workflow_running?).with(blast.id).and_return(false)
      stub_sidekiq

      described_class.new.perform

      expect(client).to have_received(:signal_with_start_workflow).once
      expect(SendPostBlastEmailsJob).not_to have_received(:perform_async)
    end
  end
end
