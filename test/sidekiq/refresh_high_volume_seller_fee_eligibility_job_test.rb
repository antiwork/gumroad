# frozen_string_literal: true

require "test_helper"

class RefreshHighVolumeSellerFeeEligibilityJobTest < ActiveSupport::TestCase
  test "perform with a seller_id refreshes that seller" do
    travel_to Time.utc(2026, 8, 15, 12) do
      seller = create_user
      product = create_product(user: seller)
      create_purchase(link: product, seller: seller, price_cents: User::HIGH_VOLUME_FEE_THRESHOLD_CENTS, created_at: 1.day.ago)

      RefreshHighVolumeSellerFeeEligibilityJob.new.perform(seller.id)

      assert seller.reload.high_volume_fee_eligible?
    end
  end

  test "seller_ids_to_refresh includes qualifying sellers, not below-threshold or past-month ones" do
    travel_to Time.utc(2026, 8, 15, 12) do
      # Qualifying purely on month-to-date GMV: no sale yesterday, no cache populated.
      qualifying = create_user
      qualifying_product = create_product(user: qualifying)
      create_purchase(link: qualifying_product, seller: qualifying, price_cents: User::HIGH_VOLUME_FEE_THRESHOLD_CENTS, created_at: 10.days.ago)

      # A marker from a past month grants nothing, so the nightly pass does not visit it.
      past_month_marker = create_user
      past_month_marker.high_volume_fee_month = "2026-07"
      past_month_marker.save!(validate: false)

      below_threshold = create_user
      below_product = create_product(user: below_threshold)
      create_purchase(link: below_product, seller: below_threshold, price_cents: 100, created_at: 2.hours.ago)

      stale = create_user

      ids = RefreshHighVolumeSellerFeeEligibilityJob.new.send(:seller_ids_to_refresh)
      assert_includes ids, qualifying.id
      assert_not_includes ids, past_month_marker.id
      assert_not past_month_marker.reload.high_volume_fee_eligible?
      assert_not_includes ids, below_threshold.id
      assert_not_includes ids, stale.id
    end
  end

  test "seller_ids_to_refresh sums across purchases, keeps refunded-out sellers and ignores prior-month sales" do
    travel_to Time.utc(2026, 8, 25, 12) do
      seller = create_user
      product = create_product(user: seller)
      half = User::HIGH_VOLUME_FEE_THRESHOLD_CENTS / 2
      create_purchase(link: product, seller: seller, price_cents: half, created_at: 5.days.ago)
      create_purchase(link: product, seller: seller, price_cents: half, created_at: 20.days.ago)

      refunded_out = create_user
      refunded_product = create_product(user: refunded_out)
      refunded = create_purchase(link: refunded_product, seller: refunded_out, price_cents: User::HIGH_VOLUME_FEE_THRESHOLD_CENTS, created_at: 5.days.ago)
      refunded.update_columns(stripe_refunded: true)

      prior_month = create_user
      prior_product = create_product(user: prior_month)
      create_purchase(link: prior_product, seller: prior_month, price_cents: User::HIGH_VOLUME_FEE_THRESHOLD_CENTS, created_at: Time.utc(2026, 7, 28, 12))

      ids = RefreshHighVolumeSellerFeeEligibilityJob.new.send(:seller_ids_to_refresh)
      assert_includes ids, seller.id
      # Visited so a marker set before the refund is cleared.
      assert_includes ids, refunded_out.id
      assert_not_includes ids, prior_month.id
    end
  end

  test "nightly run clears this month's marker for a seller a refund took below the threshold" do
    travel_to Time.utc(2026, 8, 20, 12) do
      seller = create_user
      product = create_product(user: seller)
      purchase = create_purchase(link: product, seller: seller, price_cents: User::HIGH_VOLUME_FEE_THRESHOLD_CENTS, created_at: 3.days.ago)
      seller.refresh_high_volume_fee_eligibility!
      assert seller.reload.high_volume_fee_eligible?

      purchase.update_columns(stripe_refunded: true)
      RefreshHighVolumeSellerFeeEligibilityJob.clear
      RefreshHighVolumeSellerFeeEligibilityJob.new.perform

      assert_includes RefreshHighVolumeSellerFeeEligibilityJob.jobs.map { |job| job["args"].first }, seller.id
      RefreshHighVolumeSellerFeeEligibilityJob.drain
      assert_nil seller.reload.high_volume_fee_month
    end
  end
end
