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

  def send_chunk(offset, limit, resume_at: nil, worker_shutdown: Temporalio::Cancellation.new)
    info = Temporalio::Testing::ActivityEnvironment.default_info
    if resume_at
      payload = Temporalio::Converters::PayloadConverter.default.to_payload(resume_at)
      info = info.with(raw_heartbeat_details: [Temporalio::Converters::RawValue.new(payload)])
    end
    Temporalio::Testing::ActivityEnvironment
      .new(info:, on_heartbeat: ->(details) { heartbeats << details }, worker_shutdown_cancellation: worker_shutdown)
      .run(described_class, blast.id, offset, limit)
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

  it "hands the chunk straight back when its worker is shutting down" do
    shutdown, shut_down = Temporalio::Cancellation.new
    shut_down.call

    expect { send_chunk(0, 3, worker_shutdown: shutdown) }.to raise_error(Temporalio::Error::ApplicationError) { |error|
      expect(error).to have_attributes(type: "WorkerShutdown", non_retryable: false, next_retry_delay: 1)
    }
    expect(emailed).to be_empty
  end

  it "fails without retrying when the send list is gone" do
    $redis.del(RedisKey.blast_send_list(blast.id))

    expect { send_chunk(0, 3) }.to raise_error(Temporalio::Error::ApplicationError) { |error|
      expect(error).to have_attributes(type: "PostBlastSendListMissing", non_retryable: true)
    }
  end
end
