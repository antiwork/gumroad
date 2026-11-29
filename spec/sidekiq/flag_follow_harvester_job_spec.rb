# frozen_string_literal: true

require "spec_helper"

describe FlagFollowHarvesterJob do
  let(:seller) { create(:user) }

  def harvest!(seller)
    now = Time.current
    Follower.insert_all!(Array.new(120) do |i|
      { followed_id: seller.id, email: "h#{i}-#{SecureRandom.hex(4)}@example.com", confirmed_at: nil,
        created_at: 2.days.ago, updated_at: now }
    end)
  end

  it "flags a seller that never sold and trips the gate for review, with the evidence in the comment" do
    harvest!(seller)

    described_class.new.perform(seller.id)

    expect(seller.reload).to be_flagged_for_fraud
    expect(seller).not_to be_suspended
    comment = seller.comments.last
    expect(comment.author_name).to eq(described_class::AUTHOR_NAME)
    expect(comment.content).to include("0 of 120 follow requests", "never made a paid sale")
  end

  it "does not flag a seller that is already in the review queue" do
    harvest!(seller)
    seller.flag_for_fraud!(author_name: "someone")

    expect { described_class.new.perform(seller.id) }.not_to change { seller.reload.comments.count }
  end

  it "leaves a seller with a paid sale alone" do
    harvest!(seller)
    MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) { _1.charge_processor_alive_at = Time.current }
    create(:purchase, link: create(:product, user: seller, price_cents: 500), seller:)
    expect(Purchase.where(seller_id: seller.id).successful.where("price_cents > 0")).to exist

    described_class.new.perform(seller.id)

    expect(seller.reload).not_to be_flagged_for_fraud
    expect(seller).not_to be_suspended
  end

  it "leaves a seller a human marked compliant alone" do
    harvest!(seller)
    seller.mark_compliant!(author_name: "admin")

    described_class.new.perform(seller.id)

    expect(seller.reload).to be_compliant
  end

  it "flags a seller whose only sales are free claims" do
    harvest!(seller)
    create(:free_purchase, link: create(:product, user: seller, price_cents: 0), seller:)

    described_class.new.perform(seller.id)

    expect(seller.reload).to be_flagged_for_fraud
  end

  it "leaves a seller whose requests confirm" do
    create(:active_follower, user: seller)

    described_class.new.perform(seller.id)

    expect(seller.reload).not_to be_flagged_for_fraud
  end
end
