# frozen_string_literal: true

require "spec_helper"

describe Follower::ConfirmRateGate do
  let(:seller) { create(:user) }

  def add_requests(count, confirmed:, created_at: 2.days.ago, source: nil)
    now = Time.current
    rows = Array.new(count) do
      { followed_id: seller.id, email: "f#{SecureRandom.hex(6)}@example.com", source:,
        confirmed_at: confirmed ? created_at : nil, created_at:, updated_at: now }
    end
    Follower.insert_all!(rows)
  end

  it "closes the form when almost nobody confirms enough requests" do
    add_requests(95, confirmed: false)
    add_requests(5, confirmed: true)

    expect(described_class.new(seller).stats.to_a).to eq([100, 5])
    expect(described_class.closed_for?(seller)).to be(true)
  end

  it "keeps the form open while most requests confirm" do
    add_requests(60, confirmed: false)
    add_requests(40, confirmed: true)

    expect(described_class.closed_for?(seller)).to be(false)
  end

  it "keeps the form open below the minimum sample" do
    add_requests(described_class::MIN_REQUESTS - 1, confirmed: false)

    expect(described_class.closed_for?(seller)).to be(false)
  end

  it "ignores CSV imports, requests too new to judge, and requests outside the window" do
    add_requests(200, confirmed: false, source: Follower::From::CSV_IMPORT)
    add_requests(200, confirmed: false, created_at: 10.minutes.ago)
    add_requests(200, confirmed: false, created_at: 31.days.ago)
    add_requests(10, confirmed: true)

    expect(described_class.new(seller).stats.to_a).to eq([10, 10])
    expect(described_class.closed_for?(seller)).to be(false)
  end
end
