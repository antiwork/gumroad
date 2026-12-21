# frozen_string_literal: true

require "spec_helper"

describe PurchaseReceiptResendThrottle do
  it "shares one limit for a purchase and leaves another purchase's budget alone" do
    purchase_id = SecureRandom.random_number(1_000_000_000)
    other_purchase_id = purchase_id + 1

    described_class::LIMIT.times { described_class.check!(purchase_id) }

    expect { described_class.check!(purchase_id) }.to raise_error(described_class::Exceeded) { |error|
      expect(error.retry_after).to be_between(1, described_class::WINDOW.to_i).inclusive
    }
    expect { described_class.check!(other_purchase_id) }.not_to raise_error
  end
end
