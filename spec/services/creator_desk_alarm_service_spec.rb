# frozen_string_literal: true

require "spec_helper"

describe CreatorDeskAlarmService do
  let(:now) { Time.zone.parse("2026-12-08 04:10:00") }

  def lifecycle(user, **attrs)
    SellerLifecycleDaily.create!({
      user_id: user.id, state: "active", send_eligible: true, computed_at: now,
      net_gmv_365d_cents: 100_000, net_gmv_90d_cents: 30_000, net_gmv_30d_cents: 10_000,
      last_installment_sent_at: now - 5.days,
    }.merge(attrs))
  end

  def seller_with_product(created_days_ago:)
    user = create(:user)
    create(:product, user: user).update_columns(created_at: now - created_days_ago.days)
    user
  end

  it "does not flag a healthy seller" do
    lifecycle(seller_with_product(created_days_ago: 20))

    expect(described_class.call(now: now)).to eq([])
  end

  it "flags a 30-day GMV drop of 30% or more against the 90-day monthly average" do
    user = seller_with_product(created_days_ago: 20)
    lifecycle(user, net_gmv_30d_cents: 6_900)

    expect(described_class.call(now: now).map { [_1.user_id, _1.signals] }).to eq([[user.id, [:gmv_drop]]])
  end

  it "flags a drop of exactly 30%, the boundary the rule names" do
    user = seller_with_product(created_days_ago: 20)
    lifecycle(user, net_gmv_30d_cents: 7_000)

    expect(described_class.call(now: now).map { [_1.user_id, _1.signals] }).to eq([[user.id, [:gmv_drop]]])
  end

  it "does not flag a 29% drop" do
    lifecycle(seller_with_product(created_days_ago: 20), net_gmv_30d_cents: 7_100)

    expect(described_class.call(now: now)).to eq([])
  end

  it "flags a seller with no product in 180 days and one with no installment in 60 days" do
    old = seller_with_product(created_days_ago: 200)
    silent = seller_with_product(created_days_ago: 20)
    lifecycle(old)
    lifecycle(silent, last_installment_sent_at: nil)

    result = described_class.call(now: now).to_h { [_1.user_id, _1.signals] }
    expect(result).to eq(old.id => [:no_new_product], silent.id => [:audience_silent])
  end

  it "counts a deleted product as no product, so a seller whose only product was deleted is flagged" do
    user = seller_with_product(created_days_ago: 20)
    user.links.first.update!(deleted_at: now)
    lifecycle(user)

    expect(described_class.call(now: now).map { [_1.user_id, _1.signals] }).to eq([[user.id, [:no_new_product]]])
  end

  it "ranks by 365-day GMV and skips lapsed, never-sold and unreachable sellers" do
    big = seller_with_product(created_days_ago: 200)
    small = seller_with_product(created_days_ago: 200)
    lifecycle(big, net_gmv_365d_cents: 900_000)
    lifecycle(small, net_gmv_365d_cents: 500_000)
    lifecycle(seller_with_product(created_days_ago: 200), state: "lapsed")
    lifecycle(seller_with_product(created_days_ago: 200), state: "never_sold")
    lifecycle(seller_with_product(created_days_ago: 200), send_eligible: false)

    expect(described_class.call(now: now).map { [_1.user_id, _1.rank] }).to eq([[big.id, 1], [small.id, 2]])
  end
end
