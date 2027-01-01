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

  it "warns, and keeps the form open, between the closing and the warning rate" do
    add_requests(70, confirmed: false)
    add_requests(30, confirmed: true)

    gate = described_class.new(seller)
    expect(gate.status).to eq(:warning)
    expect(gate).to be_warning
    expect(gate).not_to be_closed
  end

  it "neither warns nor closes at or above the warning rate, or below the minimum sample" do
    add_requests(60, confirmed: false)
    add_requests(40, confirmed: true)
    expect(described_class.new(seller).status).to eq(:open)

    other = create(:user)
    Follower.insert_all!(Array.new(described_class::MIN_REQUESTS - 1) do
      { followed_id: other.id, email: "f#{SecureRandom.hex(6)}@example.com", confirmed_at: nil, created_at: 2.days.ago, updated_at: Time.current }
    end)
    expect(described_class.new(other).status).to eq(:open)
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

  it "stays open when the database gives up on the aggregate" do
    add_requests(95, confirmed: false)
    add_requests(5, confirmed: true)
    allow(Follower).to receive(:unscoped).and_raise(ActiveRecord::StatementTimeout.new("execution expired"))

    expect(described_class.new(seller).stats.to_a).to eq([0, 0])
    expect(described_class.closed_for?(seller)).to be(false)
  end

  it "recounts past the cache, and raises when the database gives up on the recount" do
    expect(described_class.new(seller).stats.to_a).to eq([0, 0])
    add_requests(100, confirmed: false)

    expect(described_class.new(seller).recount!.to_a).to eq([100, 0])
    expect(described_class.closed_for?(seller)).to be(true)

    allow(Follower).to receive(:unscoped).and_raise(ActiveRecord::StatementTimeout.new("execution expired"))
    expect { described_class.new(seller).recount! }.to raise_error(ActiveRecord::StatementTimeout)
  end

  it "raises any other database error instead of opening the gate" do
    allow(Follower).to receive(:unscoped).and_raise(ActiveRecord::StatementInvalid.new("Table 'followers' doesn't exist"))

    expect { described_class.new(seller).stats }.to raise_error(ActiveRecord::StatementInvalid)
  end

  it "bounds the aggregate with MAX_EXECUTION_TIME" do
    statements = []
    callback = lambda do |*, payload|
      statements << payload[:sql] if payload[:sql].include?("FROM `followers`")
    end

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { described_class.new(seller).stats }

    expect(statements.join("\n")).to include("MAX_EXECUTION_TIME(#{described_class::STATEMENT_TIMEOUT_MS})")
  end
end
