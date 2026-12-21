# frozen_string_literal: true

require "spec_helper"

describe Product::CallAvailabilitySchedule, :freeze_time do
  let(:seller) { create(:user, :eligible_for_service_products, timezone: "Pacific Time (US & Canada)") }
  let(:product) { create(:call_product, user: seller) }
  let(:zone) { Time.find_zone!(seller.timezone) }

  before { travel_to(Time.utc(2026, 3, 1, 8)) }

  it "repeats seller-local hours for eight weeks and keeps the local clock through DST" do
    product.call_availability_rules.create!(day_of_week: 0, start_time: "09:00", end_time: "17:00")

    intervals = described_class.new(product).upcoming_intervals

    expect(intervals.length).to eq(8)
    expect(intervals.first).to eq(start_time: zone.local(2026, 3, 1, 9), end_time: zone.local(2026, 3, 1, 17))
    expect(intervals.second).to eq(start_time: zone.local(2026, 3, 8, 9), end_time: zone.local(2026, 3, 8, 17))
    expect(intervals.last).to eq(start_time: zone.local(2026, 4, 19, 9), end_time: zone.local(2026, 4, 19, 17))
  end

  it "skips nonexistent spring-forward wall times" do
    product.call_availability_rules.create!(day_of_week: 0, start_time: "02:30", end_time: "03:30")

    intervals = described_class.new(product).upcoming_intervals

    expect(intervals.map { _1[:start_time].in_time_zone(zone).to_date }).not_to include(Date.new(2026, 3, 8))
    expect(intervals.map { _1[:start_time].in_time_zone(zone).to_date }).to include(Date.new(2026, 3, 1), Date.new(2026, 3, 15))
  end

  it "closes a weekly date while retaining explicit dated hours" do
    product.call_availability_rules.create!(day_of_week: 0, start_time: "09:00", end_time: "17:00")
    product.call_availability_exceptions.create!(date: Date.new(2026, 3, 8))
    product.call_availabilities.create!(start_time: zone.local(2026, 3, 8, 12), end_time: zone.local(2026, 3, 8, 13))

    intervals = described_class.new(product).upcoming_intervals

    expect(intervals).to include(start_time: zone.local(2026, 3, 8, 12), end_time: zone.local(2026, 3, 8, 13))
    expect(described_class.new(product).covers?(zone.local(2026, 3, 8, 10), zone.local(2026, 3, 8, 11))).to be false
    expect(described_class.new(product).covers?(zone.local(2026, 3, 8, 12), zone.local(2026, 3, 8, 13))).to be true
  end

  it "does not authorize a recurring booking beyond the displayed horizon" do
    product.call_availability_rules.create!(day_of_week: 0, start_time: "09:00", end_time: "17:00")

    expect(described_class.new(product).covers?(zone.local(2026, 5, 3, 10), zone.local(2026, 5, 3, 11))).to be false
  end

  it "allows booking the part of the last displayed interval after the horizon instant" do
    travel_to(zone.local(2026, 3, 1, 12))
    product.call_availability_rules.create!(day_of_week: 0, start_time: "09:00", end_time: "17:00")
    schedule = described_class.new(product)
    last_sunday = Date.new(2026, 4, 26)

    expect(schedule.upcoming_intervals).to include(
      start_time: zone.local(last_sunday.year, last_sunday.month, last_sunday.day, 9),
      end_time: zone.local(last_sunday.year, last_sunday.month, last_sunday.day, 17),
    )
    expect(schedule.covers?(zone.local(2026, 4, 26, 14), zone.local(2026, 4, 26, 14, 30))).to be true
    expect(schedule.covers?(zone.local(2026, 5, 3, 14), zone.local(2026, 5, 3, 14, 30))).to be false
  end
end
