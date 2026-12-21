# frozen_string_literal: true

require "spec_helper"

describe ReceiptResendThrottle do
  let(:seller_id) { 123_456 }
  let(:key) { RedisKey.receipt_resend_seller_window(seller_id) }

  it "allows thirty resends across a seller's catalog, then blocks more for the day" do
    described_class::LIMIT.times { described_class.check!(seller_id) }

    expect do
      described_class.check!(seller_id)
    end.to raise_error(described_class::Exceeded) { |error|
      expect(error.retry_after).to be_between(1, described_class::WINDOW.to_i)
    }
    expect($redis.zcard(key)).to eq(described_class::LIMIT)
    expect($redis.ttl(key)).to be_between(1, described_class::WINDOW.to_i)
  end

  it "keeps requests in the previous 24 hours when older requests have aged out" do
    (described_class::LIMIT - 1).times { described_class.check!(seller_id) }

    travel 23.hours do
      described_class.check!(seller_id)
    end

    travel 25.hours do
      (described_class::LIMIT - 1).times { described_class.check!(seller_id) }
      expect { described_class.check!(seller_id) }.to raise_error(described_class::Exceeded)
    end
  end

  it "returns an unused slot when the receipt enqueue fails" do
    expect { described_class.with_slot(seller_id) { raise "enqueue failed" } }.to raise_error("enqueue failed")

    expect($redis.zcard(key)).to eq(0)
    expect { described_class.with_slot(seller_id) { :queued } }.not_to raise_error
    expect($redis.zcard(key)).to eq(1)
  end

  it "sends the receipt uncounted when the cache Redis is unreachable" do
    allow($redis).to receive(:eval).and_raise(RedisClient::CannotConnectError)

    expect(described_class.with_slot(seller_id) { :queued }).to eq(:queued)
  end

  it "keeps another seller's receipt budget separate" do
    described_class::LIMIT.times { described_class.check!(seller_id) }

    expect { described_class.check!(seller_id + 1) }.not_to raise_error
  end

  it "gives the seller a concrete retry time" do
    expect(described_class::Exceeded.new(120).message).to eq("Receipt resend limit reached. Try again in 2 minutes.")
    expect(described_class::Exceeded.new(3600).message).to eq("Receipt resend limit reached. Try again in 1 hour.")
  end
end
