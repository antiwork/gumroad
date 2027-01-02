# frozen_string_literal: true

require "spec_helper"

describe RelaunchDormantUpdateService do
  let(:now) { Time.utc(2027, 1, 4, 17) }
  let(:seller) { create(:user, email: "seller@example.com") }
  let(:result) { described_class.call(seller, now:) }

  def lifecycle(**attrs)
    SellerLifecycleDaily.create!({
      user_id: seller.id,
      state: "dormant",
      send_eligible: true,
      reachable_audience_count: 412,
      last_sale_at: now - 200.days,
      computed_at: now,
    }.merge(attrs))
  end

  # The Relaunch flag reads the frozen coin, so a seller the nightly pass never froze an arm for is
  # outside the program even with the flag on for everyone (Marketing::Eligibility).
  def open_relaunch_to(seller, holdout: false)
    create(:marketing_holdout_assignment,
           user: seller,
           program: Marketing::HoldoutAssignment::RELAUNCH_V1,
           prior_sales_bucket: "at_least_100",
           gmv_band: "1k_10k",
           dormancy_band: "lapsed_6_12m",
           marketing_holdout: holdout)
    Feature.activate_user(:relaunch, seller)
  end

  before do
    lifecycle
    open_relaunch_to(seller)
  end

  it "mails a dormant seller and records the send" do
    expect { @result = result }
      .to change { LifecycleEmailDelivery.where(user_id: seller.id, kind: "dormant_update").count }.by(1)
      .and have_enqueued_mail(ContactingCreatorMailer, :relaunch_dormant_update).with(seller.id, now:)

    expect(@result.sent?).to eq(true)
  end

  (User::FLAGGED_STATES + User::SUSPENDED_STATES).each do |risk_state|
    it "sends nothing to a #{risk_state} seller whose nightly row still says eligible" do
      seller.update_column(:user_risk_state, risk_state)

      expect { @result = result }.not_to have_enqueued_mail(ContactingCreatorMailer, :relaunch_dormant_update)
      expect(@result.sent?).to eq(false)
      expect(@result.reason).to eq(:not_in_good_standing)
      expect(LifecycleEmailDelivery.where(user_id: seller.id)).to be_empty
      expect(described_class.reachable_row_for(seller)).to be_nil
    end
  end

  it "mails a lapsed seller too" do
    SellerLifecycleDaily.find_by(user_id: seller.id).update!(state: "lapsed")

    expect(result.sent?).to eq(true)
  end

  it "sends nothing to a seller the nightly pass calls active or at risk" do
    SellerLifecycleDaily.find_by(user_id: seller.id).update!(state: "at_risk")

    expect(result.sent?).to eq(false)
    expect(result.reason).to eq(:not_dormant)
    expect(LifecycleEmailDelivery.count).to eq(0)
  end

  it "sends nothing when the Relaunch flag does not reach the seller" do
    Feature.deactivate_user(:relaunch, seller)

    expect(result.sent?).to eq(false)
    expect(result.reason).to eq(:feature_off)
  end

  it "sends nothing to the 20% frozen holdout, even with no flag actor" do
    Feature.activate(:relaunch)
    Marketing::HoldoutAssignment.where(user_id: seller.id).update_all(marketing_holdout: true)

    expect(result.sent?).to eq(false)
    expect(result.reason).to eq(:feature_off)
  end

  it "sends nothing to a seller the nightly pass has not frozen a coin for" do
    Marketing::HoldoutAssignment.where(user_id: seller.id).delete_all
    Feature.activate(:relaunch)

    expect(result.sent?).to eq(false)
    expect(result.reason).to eq(:feature_off)
  end

  it "sends nothing to a seller who has left the weekly update" do
    seller.update!(weekly_notification: false)

    expect(result.sent?).to eq(false)
    expect(result.reason).to eq(:opted_out)
  end

  it "sends nothing to a seller with no reachable audience" do
    SellerLifecycleDaily.find_by(user_id: seller.id).update!(reachable_audience_count: 0)

    expect(result.sent?).to eq(false)
    expect(result.reason).to eq(:no_audience)
  end

  describe "the 30-day cap" do
    it "sends once and not again inside 30 days" do
      expect(described_class.call(seller, now:).sent?).to eq(true)

      at = now + 29.days
      expect(described_class.call(seller, now: at).sent?).to eq(false)
      expect(described_class.call(seller, now: at).reason).to eq(:too_soon)
    end

    it "sends again after 30 days" do
      expect(described_class.call(seller, now:).sent?).to eq(true)

      later = now + 31.days
      expect(described_class.call(seller, now: later).sent?).to eq(true)
      expect(LifecycleEmailDelivery.where(user_id: seller.id).count).to eq(2)
    end
  end

  describe "the three-per-cycle cap" do
    it "stops at three inside one dormancy cycle" do
      3.times do |index|
        at = now + (index * 31).days
        expect(described_class.call(seller, now: at).sent?).to eq(true)
      end

      at = now + (4 * 31).days
      expect(described_class.call(seller, now: at).sent?).to eq(false)
      expect(described_class.call(seller, now: at).reason).to eq(:cycle_capped)
    end

    it "counts a new cycle from the sale that ended the previous one" do
      3.times do |index|
        at = now + (index * 31).days
        described_class.call(seller, now: at)
      end
      SellerLifecycleDaily.find_by(user_id: seller.id).update!(last_sale_at: now + 100.days)

      at = now + (4 * 31).days
      expect(described_class.call(seller, now: at).sent?).to eq(true)
    end
  end

  it "writes nothing when a second run records the send (the same day, so no mail twice)" do
    allow(LifecycleEmailDelivery).to receive(:sent_within?).and_return(false)

    expect(described_class.call(seller, now:).sent?).to eq(true)
    expect(described_class.call(seller, now:).sent?).to eq(false)
    expect(described_class.call(seller, now:).reason).to eq(:already_sent)
  end
end
