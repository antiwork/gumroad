# frozen_string_literal: true

require "spec_helper"

describe RelaunchCohortAssignmentService do
  let(:now) { Time.zone.parse("2026-12-08 04:10:00") }
  let(:seller) { create(:user) }
  let(:program) { Marketing::HoldoutAssignment::RELAUNCH_V1 }

  # The columns of a SellerLifecycleDaily row the service reads.
  def row_for(state:, days_since_sale: nil, gmv_365d_cents: 0, user: seller, send_eligible: true, audience: 1)
    {
      user_id: user.id,
      state:,
      last_sale_at: days_since_sale && (now - days_since_sale.days),
      net_gmv_365d_cents: gmv_365d_cents,
      send_eligible:,
      reachable_audience_count: audience,
    }
  end

  def assignment_for(user = seller)
    Marketing::HoldoutAssignment.find_by(user_id: user.id, program:)
  end

  it "assigns a lapsed seller with the bands the plan stratifies on" do
    row = row_for(state: "lapsed", days_since_sale: 400, gmv_365d_cents: 250_000)

    expect(described_class.call([row], now:)).to eq(1)

    assignment = assignment_for
    expect(assignment.program).to eq(program)
    expect(assignment.gmv_band).to eq("1k_10k")
    expect(assignment.dormancy_band).to eq("lapsed_12m_plus")
    expect(assignment.marketing_holdout_assigned_at).to be_within(1.second).of(now)
    expect(assignment.marketing_holdout).to eq(
      Marketing::HoldoutAssignment.relaunch_bucket_for(seller.id, gmv_band: "1k_10k", dormancy_band: "lapsed_12m_plus") < 20
    )
  end

  it "assigns the prevention arm and the dormant arm too" do
    at_risk = create(:user)
    dormant = create(:user)

    described_class.call(
      [
        row_for(state: "at_risk", days_since_sale: 10, gmv_365d_cents: 900_00, user: at_risk),
        row_for(state: "dormant", days_since_sale: 90, gmv_365d_cents: 0, user: dormant),
      ],
      now:
    )

    expect(assignment_for(at_risk)).to have_attributes(dormancy_band: "prevention", gmv_band: "under_1k")
    expect(assignment_for(dormant)).to have_attributes(dormancy_band: "dormant_2_6m", gmv_band: "under_1k")
  end

  it "leaves active and never_sold sellers out of the cohort" do
    active = create(:user)
    never_sold = create(:user)

    count = described_class.call(
      [
        row_for(state: "active", days_since_sale: 5, gmv_365d_cents: 500_00, user: active),
        row_for(state: "never_sold", user: never_sold),
      ],
      now:
    )

    expect(count).to eq(0)
    expect(assignment_for(active)).to be_nil
    expect(assignment_for(never_sold)).to be_nil
    expect(Marketing::HoldoutAssignment.where(program:).count).to eq(0)
  end

  it "leaves out a cohort seller with no sale date" do
    expect(described_class.call([row_for(state: "lapsed")], now:)).to eq(0)
    expect(assignment_for).to be_nil
  end

  it "leaves out a seller it cannot email" do
    unconfirmed = create(:user)
    no_audience = create(:user)

    count = described_class.call(
      [
        row_for(state: "lapsed", days_since_sale: 400, user: unconfirmed, send_eligible: false),
        row_for(state: "lapsed", days_since_sale: 400, user: no_audience, audience: 0),
      ],
      now:
    )

    expect(count).to eq(0)
    expect(assignment_for(unconfirmed)).to be_nil
    expect(assignment_for(no_audience)).to be_nil
  end

  it "assigns a seller on the night they first become reachable" do
    row = row_for(state: "lapsed", days_since_sale: 400, send_eligible: false)

    expect(described_class.call([row], now:)).to eq(0)
    expect(described_class.call([row.merge(send_eligible: true)], now: now + 1.day)).to eq(1)
  end

  it "assigns nobody new on a second pass and never rewrites a frozen coin" do
    row = row_for(state: "lapsed", days_since_sale: 400, gmv_365d_cents: 250_000)
    described_class.call([row], now:)
    first = assignment_for.attributes

    # The seller comes back, so the next night bands them differently; the frozen coin must not move.
    moved = row.merge(state: "at_risk", last_sale_at: now - 1.day, net_gmv_365d_cents: 50_000_000)
    expect(described_class.call([moved], now: now + 1.day)).to eq(0)

    # A seller who leaves the cohort and comes back is still frozen, not re-coined.
    expect(described_class.call([row.merge(state: "active")], now: now + 2.days)).to eq(0)
    expect(described_class.call([row], now: now + 3.days)).to eq(0)

    expect(assignment_for.attributes).to eq(first)
    expect(Marketing::HoldoutAssignment.where(program:).count).to eq(1)
  end

  it "keeps the auto-marketing assignment untouched" do
    allow(seller).to receive(:gross_sales_cents_total_as_seller).and_return(0)
    auto_marketing = Marketing::HoldoutAssignment.for_seller!(seller)

    described_class.call([row_for(state: "lapsed", days_since_sale: 400, gmv_365d_cents: 250_000)], now:)

    expect(auto_marketing.reload.attributes).to eq(auto_marketing.attributes)
    expect(Marketing::HoldoutAssignment.where(user_id: seller.id).pluck(:program))
      .to match_array([Marketing::HoldoutAssignment::AUTO_MARKETING, program])
  end

  it "holds out about 20 percent of a cohort" do
    # The coin hashes the seller id, so fixed ids make the count the same on every run.
    users = Array.new(200) { |index| create(:user, id: 1_000_000_000 + index) }
    rows = users.each_with_index.map do |user, index|
      row_for(state: "lapsed", days_since_sale: 200 + index, gmv_365d_cents: 150_000, user:)
    end

    described_class.call(rows, now:)

    held_out = Marketing::HoldoutAssignment.where(program:, marketing_holdout: true).count
    expect(held_out).to be_between(25, 55)
  end

  it "does nothing with no rows" do
    expect(described_class.call([], now:)).to eq(0)
  end
end
