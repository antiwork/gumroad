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
    expect($redis.get(key).to_i).to eq(described_class::LIMIT)
    expect($redis.ttl(key)).to be_between(1, described_class::WINDOW.to_i)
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
