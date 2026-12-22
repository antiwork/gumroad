# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"

describe AdmitPostBlastActivity, :freeze_time do
  let(:seller) { create(:named_user) }
  let(:post) { create(:audience_post, :published, seller:) }
  let(:blast) { create(:blast, :just_requested, requested_at: 1.hour.ago, post:, sender: PostEmailBlast::TEMPORAL) }
  let(:pending_key) { RedisKey.blast_pending_recipients(blast.id) }
  let(:deferred_key) { RedisKey.blast_quota_deferred_until(blast.id) }

  def admit(recipient_count) = Temporalio::Testing::ActivityEnvironment.new.run(described_class, blast.id, recipient_count)

  def take_todays_slot = $redis.set(RedisKey.seller_large_blast_quota(seller.id, Date.current), "post_blast:0")

  it "admits a small blast and publishes its pending count once" do
    expect(admit(3)).to be_nil
    expect($redis.get(pending_key)).to eq("3")

    $redis.decrby(pending_key, 2)
    expect(admit(3)).to be_nil
    expect($redis.get(pending_key)).to eq("1")
  end

  context "when the blast is large and today's slot is taken" do
    before do
      $redis.set(RedisKey.seller_large_blast_threshold, 2)
      take_todays_slot
    end

    it "returns when to ask again and records it for the seller's page, keeping the time across attempts" do
      run_at = Time.zone.tomorrow.beginning_of_day + 5.hours
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(run_at, run_at + 1.hour)

      expect(admit(3)).to eq(run_at.utc.iso8601)
      expect(admit(3)).to eq(run_at.utc.iso8601)
      expect(blast.reload.quota_deferred_until).to eq(run_at)
      expect($redis.exists?(pending_key)).to eq(false)
    end

    it "keeps a reserved time when a retry would draw one past the content window" do
      reserved = 1.hour.from_now.utc.iso8601
      $redis.set(deferred_key, reserved)
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(10.days.from_now)

      expect(admit(3)).to eq(reserved)
      expect(blast.reload.expired_at).to be_nil
    end

    it "admits once a staff override recorded the decision" do
      $redis.set(deferred_key, 1.hour.from_now.utc.iso8601)
      $redis.set(RedisKey.blast_quota_admitted(blast.id), Time.current.utc.iso8601)

      expect(admit(3)).to be_nil
      expect($redis.exists?(deferred_key)).to eq(false)
    end

    it "ends a blast whose quota decision expired while it waited, without deferring it again" do
      $redis.set(RedisKey.blast_quota_admitted(blast.id), described_class::EXPIRED_QUOTA_DECISION)

      expect { admit(3) }.to raise_error(Temporalio::Error::ApplicationError) { |error|
        expect(error).to have_attributes(type: SendPostBlastWorkflow::ENDED_ERROR_TYPE, non_retryable: true)
      }
      expect($redis.exists?(deferred_key)).to eq(false)
    end

    it "ends a blast whose next slot falls past its content window" do
      blast.update!(requested_at: 3.days.ago)

      expect { admit(3) }.to raise_error(Temporalio::Error::ApplicationError) { |error|
        expect(error).to have_attributes(type: SendPostBlastWorkflow::ENDED_ERROR_TYPE, non_retryable: true)
      }
      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_QUOTA)
    end
  end

  it "ends a blast whose post was deleted while it waited" do
    post.mark_deleted!

    expect { admit(3) }.to raise_error(Temporalio::Error::ApplicationError) { expect(_1.type).to eq(SendPostBlastWorkflow::ENDED_ERROR_TYPE) }
    expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
  end
end
