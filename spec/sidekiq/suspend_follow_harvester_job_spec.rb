# frozen_string_literal: true

require "spec_helper"

# Renamed to FlagFollowHarvesterJob; the old name is kept so jobs already enqueued
# under it still resolve, and they now flag the seller for review.
describe SuspendFollowHarvesterJob do
  it "flags the seller for review when run under the old name" do
    seller = create(:user)
    now = Time.current
    Follower.insert_all!(Array.new(120) do |i|
      { followed_id: seller.id, email: "h#{i}-#{SecureRandom.hex(4)}@example.com", confirmed_at: nil,
        created_at: 2.days.ago, updated_at: now }
    end)

    described_class.new.perform(seller.id)

    expect(seller.reload).to be_flagged_for_fraud
  end
end
