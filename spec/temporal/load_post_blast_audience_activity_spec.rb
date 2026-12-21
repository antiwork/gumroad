# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"

describe LoadPostBlastAudienceActivity, :freeze_time do
  let(:seller) { create(:named_user) }
  let(:post) { create(:audience_post, :published, seller:) }
  let!(:followers) { create_list(:active_follower, 3, user: seller) }
  let(:blast) { create(:blast, :just_requested, post:) }

  def load_audience = Temporalio::Testing::ActivityEnvironment.new.run(described_class, blast.id)

  def send_list = $redis.lrange(RedisKey.blast_send_list(blast.id), 0, -1).map(&:to_i)

  it "stores the recipients as the blast's send list and returns how to chunk it" do
    expect(load_audience).to eq("recipient_count" => 3, "chunk_size" => SendPostBlastEmailsJob::CHILD_SLICE_SIZE)

    expect(send_list).to match_array(AudienceMember.where(seller_id: seller.id).ids)
    expect(blast.reload).to have_attributes(started_at: Time.current, sender: PostEmailBlast::TEMPORAL)
  end

  it "stops without touching the blast when Sidekiq claimed it first" do
    blast.update!(sender: PostEmailBlast::SIDEKIQ)

    expect { load_audience }.to raise_error(Temporalio::Error::ApplicationError) { |error|
      expect(error).to have_attributes(type: SendPostBlastWorkflow::ENDED_ERROR_TYPE, non_retryable: true)
    }
    expect(blast.reload).to have_attributes(started_at: nil, expired_at: nil, sender: PostEmailBlast::SIDEKIQ)
    expect($redis.exists?(RedisKey.blast_send_list(blast.id))).to eq(false)
  end

  it "reuses the send list an earlier attempt stored instead of loading again" do
    $redis.rpush(RedisKey.blast_send_list(blast.id), [11, 12])
    expect(AudienceMember).not_to receive(:filter)

    expect(load_audience).to include("recipient_count" => 2)
  end

  it "keeps the list another attempt published while this one was loading, since chunks read it by position" do
    send_list_key = RedisKey.blast_send_list(blast.id)
    allow_any_instance_of(described_class).to receive(:load_recipients).and_wrap_original do |method|
      method.call.tap { $redis.rpush(send_list_key, [11, 12]) }
    end

    expect(load_audience).to include("recipient_count" => 2)
    expect(send_list).to eq([11, 12])
    expect($redis.scan_each(match: "#{send_list_key}:tmp:*").to_a).to be_empty
  end

  it "stores nothing when everyone in the audience was already emailed" do
    followers.each { SentPostEmail.create!(post:, email: _1.email) }

    expect(load_audience).to include("recipient_count" => 0)
    expect($redis.exists?(RedisKey.blast_send_list(blast.id))).to eq(false)
  end

  it "ends the blast without loading when its post can no longer send" do
    post.mark_deleted!

    expect { load_audience }.to raise_error(Temporalio::Error::ApplicationError) { |error|
      expect(error).to have_attributes(type: SendPostBlastWorkflow::ENDED_ERROR_TYPE, non_retryable: true)
    }
    expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
    expect($redis.exists?(RedisKey.blast_send_list(blast.id))).to eq(false)
  end
end
