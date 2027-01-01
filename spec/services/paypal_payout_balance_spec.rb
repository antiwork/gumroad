# frozen_string_literal: true

require "spec_helper"

describe PaypalPayoutBalance do
  let(:key) { RedisKey.paypal_payout_balance_short }

  after do
    $redis.del(key)
    Sidekiq.redis { |redis| redis.del(key) }
  end

  def without_redis
    RSpec::Mocks.with_temporary_scope do
      allow($redis).to receive(:eval).and_raise(Redis::CannotConnectError)
      allow(Sidekiq).to receive(:redis).and_raise(RedisClient::CannotConnectError)
      yield
    end
  end

  it "keeps a shortage after both Redis connections recover until a newer payout completes" do
    described_class.record(10, "completed")
    without_redis { described_class.record(20, "short") }
    expect(described_class.early_payouts_blocked?).to be(true)

    described_class.record(15, "completed")
    expect(described_class.early_payouts_blocked?).to be(true)
    described_class.record(30, "completed")
    expect(described_class.early_payouts_blocked?).to be(false)
  end

  it "keeps the original deadline when Redis recovers" do
    without_redis { described_class.record(20, "short") }
    travel 23.hours do
      expect(described_class.early_payouts_blocked?).to be(true)
    end
    travel 25.hours do
      expect(described_class.early_payouts_blocked?).to be(false)
    end
  end

  it "keeps a completion reported during the outage" do
    described_class.record(10, "short")
    without_redis { described_class.record(20, "completed") }
    expect(described_class.early_payouts_blocked?).to be(false)
  end

  it "hides the offer when the database cannot confirm the latest status" do
    allow(PaypalPayoutFallback).to receive(:latest).and_raise(ActiveRecord::ConnectionNotEstablished)
    expect(described_class.early_payouts_blocked?).to be(true)
  end

  it "does not interrupt the payout if all three writes fail" do
    without_redis do
      allow(PaypalPayoutFallback).to receive(:insert).and_raise(ActiveRecord::ConnectionNotEstablished)
      expect { described_class.record(20, "short") }.not_to raise_error
    end
  end
end
