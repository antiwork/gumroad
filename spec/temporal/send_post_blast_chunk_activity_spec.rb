# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"

describe SendPostBlastChunkActivity, :freeze_time do
  let(:seller) { create(:named_user) }
  let(:post) { create(:audience_post, :published, seller:) }
  let!(:followers) { create_list(:active_follower, 3, user: seller) }
  let(:blast) { create(:blast, :just_requested, post:, sender: PostEmailBlast::TEMPORAL) }
  let(:heartbeats) { [] }

  before do
    $redis.rpush(RedisKey.blast_send_list(blast.id), AudienceMember.where(seller_id: seller.id).order(:id).ids)
    $redis.set(RedisKey.blast_recipients_slice_size, 1)
  end

  def send_chunk(offset, limit, resume_at: nil, handed_back_at: nil, worker_shutdown: Temporalio::Cancellation.new, cancellation: Temporalio::Cancellation.new,
                 activity: described_class)
    info = Temporalio::Testing::ActivityEnvironment.default_info
    if resume_at
      payload = Temporalio::Converters::PayloadConverter.default.to_payload(resume_at)
      info = info.with(raw_heartbeat_details: [Temporalio::Converters::RawValue.new(payload)])
    end
    Temporalio::Testing::ActivityEnvironment
      .new(info:, on_heartbeat: ->(details) { heartbeats << details }, worker_shutdown_cancellation: worker_shutdown, cancellation:)
      .run(activity, blast.id, offset, limit, handed_back_at)
  end

  def emailed = PostSendgridApi.mails.keys

  it "sends its range of the send list a batch at a time, recording where each batch ended" do
    send_chunk(1, 2)

    expect(emailed).to match_array(followers.sort_by(&:id).drop(1).map(&:email))
    expect(heartbeats).to eq([[2], [3]])
    expect(SentPostEmail.where(post:).count).to eq(2)
  end

  it "skips, in a resend, everyone this blast already reached" do
    blast.update!(recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
    reached = followers.min_by(&:id)
    $redis.sadd(RedisKey.blast_sent_emails(blast.id), reached.email)

    send_chunk(0, 3)

    expect(emailed).to match_array(followers.map(&:email) - [reached.email])
  ensure
    $redis.del(RedisKey.blast_sent_emails(blast.id))
  end

  it "resumes after the last batch an earlier attempt recorded" do
    send_chunk(0, 3, resume_at: 2)

    expect(emailed).to eq([followers.max_by(&:id).email])
  end

  it "resumes where a chunk handed back by a shutting-down worker stopped" do
    send_chunk(0, 3, handed_back_at: 2)

    expect(emailed).to eq([followers.max_by(&:id).email])
  end

  it "reads the blast and who was already emailed from the primary" do
    activity = described_class.new
    on_primary = false
    allow(activity).to receive(:with_primary_database) do |&block|
      on_primary = true
      block.call
    ensure
      on_primary = false
    end
    reads = []
    allow(PostEmailBlast).to receive(:find).and_wrap_original { |method, *args| reads << [:blast, on_primary]; method.call(*args) }
    allow_any_instance_of(Installment).to receive(:sent_post_emails).and_wrap_original { |method, *args| reads << [:sent, on_primary]; method.call(*args) }

    send_chunk(0, 1, activity:)

    expect(reads).to include([:blast, true], [:sent, true])
    expect(reads).not_to include([:blast, false])
    expect(reads.find { _1.first == :sent }).to eq([:sent, true])
  end

  it "renews the send list and a resend's record of who it reached" do
    blast.update!(recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
    keys = [RedisKey.blast_send_list(blast.id), RedisKey.blast_sent_emails(blast.id)]
    $redis.sadd(keys.last, "reached@example.com")
    keys.each { $redis.expire(_1, 60) }
    $redis.set(RedisKey.temporal_post_blasts_paused, 1)
    activity = described_class.new
    ttls = nil
    allow(activity).to receive(:sleep) do
      ttls = keys.map { |key| $redis.ttl(key) }
      $redis.del(RedisKey.temporal_post_blasts_paused)
    end

    send_chunk(0, 3, activity:)

    expect(ttls).to all(be > 1.day.to_i)
  ensure
    $redis.del(RedisKey.temporal_post_blasts_paused, *keys)
  end

  it "skips recipients the post already emailed" do
    SentPostEmail.create!(post:, email: followers.first.email)

    send_chunk(0, 3)

    expect(emailed).to match_array(followers.drop(1).map(&:email))
  end

  it "ends the blast before sending once its post can no longer send" do
    post.update!(published_at: nil)

    expect { send_chunk(0, 3) }.to raise_error(Temporalio::Error::ApplicationError) { expect(_1.type).to eq(SendPostBlastWorkflow::ENDED_ERROR_TYPE) }
    expect(emailed).to be_empty
    expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
  end

  describe "holding back" do
    let(:activity) { described_class.new }

    after { $redis.del(RedisKey.temporal_post_blasts_paused) }

    it "waits before the next batch while the pause switch is on, then sends the rest" do
      $redis.set(RedisKey.temporal_post_blasts_paused, 1)
      allow(activity).to receive(:sleep) do
        expect(emailed).to be_empty
        $redis.del(RedisKey.temporal_post_blasts_paused)
      end

      send_chunk(0, 3, activity:)

      expect(activity).to have_received(:sleep).with(described_class::HOLD_POLL_INTERVAL).once
      expect(emailed).to match_array(followers.map(&:email))
    end

    it "waits while replicas are behind the primary" do
      allow(described_class::REPLICA_LAG_CHECK).to receive(:lagging?).and_return(true, false)
      allow(activity).to receive(:sleep) { expect(emailed).to be_empty }

      send_chunk(0, 3, activity:)

      expect(activity).to have_received(:sleep).once
      expect(emailed).to match_array(followers.map(&:email))
    end

    it "ends the blast instead of sending when its post was removed during the hold" do
      $redis.set(RedisKey.temporal_post_blasts_paused, 1)
      allow(activity).to receive(:sleep) do
        post.update!(published_at: nil)
        $redis.del(RedisKey.temporal_post_blasts_paused)
      end

      expect { send_chunk(0, 3, activity:) }.to raise_error(Temporalio::Error::ApplicationError) { expect(_1.type).to eq(SendPostBlastWorkflow::ENDED_ERROR_TYPE) }
      expect(emailed).to be_empty
    end

    it "stops holding once the chunk is canceled" do
      $redis.set(RedisKey.temporal_post_blasts_paused, 1)
      cancellation, cancel = Temporalio::Cancellation.new
      allow(activity).to receive(:sleep) { cancel.call }

      expect { send_chunk(0, 3, activity:, cancellation:) }.to raise_error(Temporalio::Error::CanceledError)
      expect(emailed).to be_empty
    end
  end

  describe "the chunk claim" do
    let(:activity) { described_class.new }
    let(:claim_key) { RedisKey.temporal_blast_chunk_claim(blast.id, 0) }

    after { $redis.del(claim_key) }

    it "waits, sending nothing, while an earlier attempt still holds the chunk" do
      $redis.set(claim_key, "earlier attempt")
      allow(activity).to receive(:sleep) do
        expect(emailed).to be_empty
        $redis.del(claim_key)
      end

      send_chunk(0, 3, activity:)

      expect(activity).to have_received(:sleep).with(described_class::HOLD_POLL_INTERVAL).once
      expect(emailed).to match_array(followers.map(&:email))
      expect($redis.exists?(claim_key)).to eq(false)
    end

    context "with several provider calls to a batch" do
      before do
        $redis.set(RedisKey.blast_recipients_slice_size, 3)
        allow(PostEmailApi).to receive(:max_recipients_for).and_return(1)
      end

      it "stops before the next provider call once another attempt took the chunk" do
        allow(activity).to receive(:deliver_provider_slice).and_wrap_original do |method, **kwargs|
          method.call(**kwargs).tap { $redis.set(claim_key, "later attempt") }
        end

        expect { send_chunk(0, 3, activity:) }.to raise_error(Temporalio::Error::ApplicationError) { expect(_1.type).to eq("PostBlastChunkClaimLost") }
        expect(emailed.size).to eq(1)
        expect($redis.get(claim_key)).to eq("later attempt")
      end

      it "stops when its claim lapsed, even with nobody holding it now" do
        allow(activity).to receive(:deliver_provider_slice).and_wrap_original do |method, **kwargs|
          method.call(**kwargs).tap { $redis.del(claim_key) }
        end

        expect { send_chunk(0, 3, activity:) }.to raise_error(Temporalio::Error::ApplicationError) { expect(_1.type).to eq("PostBlastChunkClaimLost") }
        expect(emailed.size).to eq(1)
      end

      it "stops before the next provider call once the chunk is canceled" do
        cancellation, cancel = Temporalio::Cancellation.new
        allow(activity).to receive(:deliver_provider_slice).and_wrap_original do |method, **kwargs|
          method.call(**kwargs).tap { cancel.call }
        end

        expect { send_chunk(0, 3, activity:, cancellation:) }.to raise_error(Temporalio::Error::CanceledError)
        expect(emailed.size).to eq(1)
      end
    end
  end

  it "resolves the post's audience filters only once it may send" do
    calls = []
    $redis.set(RedisKey.temporal_post_blasts_paused, 1)
    activity = described_class.new
    allow(activity).to receive(:sleep) do
      calls << :held
      $redis.del(RedisKey.temporal_post_blasts_paused)
    end
    allow_any_instance_of(Installment).to receive(:audience_members_filter_params).and_wrap_original do |method|
      calls << :filters
      method.call
    end

    send_chunk(0, 3, activity:)

    expect(calls.first(2)).to eq([:held, :filters])
  ensure
    $redis.del(RedisKey.temporal_post_blasts_paused)
  end

  describe described_class::ReplicaLagCheck do
    subject(:check) { described_class.new }

    let(:now) { [0.0] }

    before do
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now.first }
    end

    it "asks the replicas at most once per interval, whichever chunk asks" do
      allow(ReplicaLagWatcher).to receive(:lagging_beyond?).with(described_class::MAX_LAG).and_return(true, false)

      first = check.lagging?
      now[0] = described_class::INTERVAL - 1
      cached = check.lagging?
      now[0] = described_class::INTERVAL
      fresh = check.lagging?

      expect([first, cached, fresh]).to eq([true, true, false])
      expect(ReplicaLagWatcher).to have_received(:lagging_beyond?).twice
    end

    it "treats a check that fails as no lag" do
      allow(ReplicaLagWatcher).to receive(:lagging_beyond?).and_raise(Mysql2::Error.new("Lost connection to server"))
      allow(Rails.logger).to receive(:warn)

      expect(check.lagging?).to be(false)
      expect(Rails.logger).to have_received(:warn).with(/Replica lag check failed: Mysql2::Error/)
    end
  end

  it "hands the chunk back, with the position it reached, when its worker is shutting down" do
    shutdown, shut_down = Temporalio::Cancellation.new
    shut_down.call

    expect { send_chunk(0, 3, resume_at: 1, worker_shutdown: shutdown) }.to raise_error(Temporalio::Error::ApplicationError) { |error|
      expect(error).to have_attributes(type: SendPostBlastWorkflow::HANDED_BACK_ERROR_TYPE, non_retryable: true, details: [1])
    }
    expect(emailed).to be_empty
  end

  it "hands the chunk back when the shutdown's grace period ended and canceled it too" do
    shutdown, shut_down = Temporalio::Cancellation.new
    cancellation, cancel = Temporalio::Cancellation.new
    [shut_down, cancel].each(&:call)

    expect { send_chunk(0, 3, worker_shutdown: shutdown, cancellation:) }.to raise_error(Temporalio::Error::ApplicationError) {
      expect(_1.type).to eq(SendPostBlastWorkflow::HANDED_BACK_ERROR_TYPE)
    }
  end

  it "fails without retrying when the send list is gone" do
    $redis.del(RedisKey.blast_send_list(blast.id))

    expect { send_chunk(0, 3) }.to raise_error(Temporalio::Error::ApplicationError) { |error|
      expect(error).to have_attributes(type: "PostBlastSendListMissing", non_retryable: true)
    }
  end
end
