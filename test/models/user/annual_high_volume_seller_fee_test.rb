# frozen_string_literal: true

require "test_helper"

class User::AnnualHighVolumeSellerFeeTest < ActiveSupport::TestCase
  setup do
    @seller = create_user
    Feature.activate(:annual_high_volume_seller_fee)
  end

  teardown do
    Feature.deactivate(:annual_high_volume_seller_fee)
    Feature.deactivate(:high_volume_seller_fee)
  end

  test "the annual rate is 5% in a month with no sales, without the monthly flag" do
    mark_annual!(@seller)

    assert_nil @seller.high_volume_fee_month
    assert @seller.high_volume_seller_fee?
    assert_equal User::HIGH_VOLUME_FEE_PER_THOUSAND, @seller.gumroad_fee_per_thousand
  end

  test "the fee stays 10% while the annual flag is off" do
    Feature.deactivate(:annual_high_volume_seller_fee)
    Feature.activate(:high_volume_seller_fee)
    mark_annual!(@seller)

    assert_not @seller.high_volume_seller_fee?
    assert_equal Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND, @seller.gumroad_fee_per_thousand
  end

  test "a negotiated custom fee wins over the annual rate" do
    mark_annual!(@seller)
    @seller.update!(custom_fee_per_thousand: 40)

    assert_equal 40, @seller.gumroad_fee_per_thousand
  end

  test "the annual rate lasts to the end of the calendar year and then expires on its own" do
    travel_to(Time.utc(2026, 3, 1, 12)) { mark_annual!(@seller) }

    travel_to(Time.utc(2026, 12, 31, 23, 55)) { assert @seller.high_volume_seller_fee? }
    travel_to(Time.utc(2027, 1, 1, 0, 5)) { assert_not @seller.high_volume_seller_fee? }
  end

  test "refresh counts paid sales of this calendar year only and flips at $100k" do
    travel_to Time.utc(2026, 8, 15, 12) do
      product = create_product(user: @seller)
      create_purchase(link: product, seller: @seller, price_cents: 9_999_999, created_at: Time.utc(2026, 1, 1, 1))
      create_purchase(link: product, seller: @seller, price_cents: 500_000, created_at: Time.utc(2025, 12, 31, 23))
      create_purchase(link: product, seller: @seller, price_cents: 500_000, stripe_refunded: true, created_at: 1.day.ago)

      assert_not @seller.refresh_annual_high_volume_fee_eligibility!
      assert_nil @seller.reload.high_volume_fee_year

      last_sale = create_purchase(link: product, seller: @seller, price_cents: 1, created_at: 1.day.ago)
      assert @seller.refresh_annual_high_volume_fee_eligibility!
      assert_equal "2026", @seller.reload.high_volume_fee_year

      last_sale.update_columns(stripe_refunded: true)
      assert_not @seller.refresh_annual_high_volume_fee_eligibility!
      assert_nil @seller.reload.high_volume_fee_year
    end
  end

  test "refresh queues the notice when the seller becomes eligible, not on later refreshes" do
    @seller.define_singleton_method(:year_to_date_gross_sales_cents) { User::ANNUAL_HIGH_VOLUME_FEE_THRESHOLD_CENTS }
    HighVolumeFeeEnabledEmailJob.clear

    2.times { @seller.refresh_annual_high_volume_fee_eligibility! }

    assert_equal [[@seller.id]], HighVolumeFeeEnabledEmailJob.jobs.map { |job| job["args"] }
  end

  test "refresh reads the sum inside the seller row lock" do
    log = []
    @seller.define_singleton_method(:with_lock) { |&blk| log << :lock; blk.call }
    @seller.define_singleton_method(:year_to_date_gross_sales_cents) { log << :sum; 0 }

    @seller.refresh_annual_high_volume_fee_eligibility!

    assert_equal [:lock, :sum], log
  end

  private
    def mark_annual!(seller)
      seller.high_volume_fee_year = Time.current.strftime("%Y")
      seller.save!(validate: false)
    end
end
