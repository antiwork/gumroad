# frozen_string_literal: true

require "spec_helper"

describe PurchaseReceiptResendThrottle do
  it "shares one limit for a purchase and leaves another purchase's budget alone" do
    purchase_id = SecureRandom.random_number(1_000_000_000)
    other_purchase_id = purchase_id + 1

    described_class::LIMIT.times { described_class.with_slot(purchase_id, actor: :buyer) { true } }

    expect { described_class.with_slot(purchase_id, actor: :buyer) { true } }.to raise_error(described_class::Exceeded) { |error|
      expect(error.retry_after).to be_between(1, described_class::WINDOW.to_i).inclusive
    }
    expect { described_class.with_slot(other_purchase_id, actor: :buyer) { true } }.not_to raise_error
  end

  it "releases only the failed request's slot" do
    id = SecureRandom.random_number(1_000_000_000)
    (described_class::LIMIT - 1).times { described_class.with_slot(id, actor: :seller) { true } }
    expect { described_class.with_slot(id, actor: :seller) { raise "failed" } }.to raise_error("failed")
    described_class.with_slot(id, actor: :seller) { true }
    expect { described_class.with_slot(id, actor: :seller) { true } }.to raise_error(described_class::Exceeded)
  end
end
