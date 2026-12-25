# frozen_string_literal: true

require "test_helper"

class Purchase::AnnualHighVolumeSellerFeeTest < ActiveSupport::TestCase
  setup do
    @seller = create_user
    @product = create_product(user: @seller)
    Feature.activate(:annual_high_volume_seller_fee)
    RefreshAnnualHighVolumeSellerFeeEligibilityJob.clear
  end

  teardown do
    Feature.deactivate(:annual_high_volume_seller_fee)
  end

  test "direct sales are charged 5% and Discover sales keep the full base" do
    mark_annual!
    purchase = create_purchase(link: @product, seller: @seller, purchase_state: "in_progress", price_cents: 10_000)
    assert_equal User::HIGH_VOLUME_FEE_PER_THOUSAND, purchase.send(:gumroad_flat_fee_per_thousand)

    purchase.stubs(:charge_discover_fee?).returns(true)
    assert_equal Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND, purchase.send(:gumroad_flat_fee_per_thousand)
  end

  test "a paid sale queues the yearly refresh, and the job puts the seller on the rate" do
    create_purchase(link: @product, seller: @seller, price_cents: User::ANNUAL_HIGH_VOLUME_FEE_THRESHOLD_CENTS)

    assert_equal [[@seller.id]], queued_args
    RefreshAnnualHighVolumeSellerFeeEligibilityJob.drain
    assert @seller.reload.annual_high_volume_seller_fee?
  end

  test "a sale queues nothing while the flag is off" do
    Feature.deactivate(:annual_high_volume_seller_fee)
    create_purchase(link: @product, seller: @seller, price_cents: 1000)

    assert_empty queued_args
  end

  test "a sale queues nothing for a seller already on the annual rate" do
    mark_annual!
    create_purchase(link: @product, seller: @seller, price_cents: 1000)

    assert_empty queued_args
  end

  test "a refund queues the refresh for a seller on the annual rate, and the job takes the rate away" do
    purchase = create_purchase(link: @product, seller: @seller, price_cents: User::ANNUAL_HIGH_VOLUME_FEE_THRESHOLD_CENTS)
    RefreshAnnualHighVolumeSellerFeeEligibilityJob.drain
    assert @seller.reload.annual_high_volume_seller_fee?

    Purchase.find(purchase.id).update!(stripe_refunded: true)

    assert_equal [[@seller.id]], queued_args
    RefreshAnnualHighVolumeSellerFeeEligibilityJob.drain
    assert_not @seller.reload.annual_high_volume_seller_fee?
  end

  test "a job queued before the flag was turned off does nothing" do
    create_purchase(link: @product, seller: @seller, price_cents: User::ANNUAL_HIGH_VOLUME_FEE_THRESHOLD_CENTS)
    Feature.deactivate(:annual_high_volume_seller_fee)
    RefreshAnnualHighVolumeSellerFeeEligibilityJob.drain

    assert_nil @seller.reload.high_volume_fee_year
  end

  private
    def queued_args
      RefreshAnnualHighVolumeSellerFeeEligibilityJob.jobs.map { |job| job["args"] }
    end

    def mark_annual!
      @seller.high_volume_fee_year = Time.current.strftime("%Y")
      @seller.save!(validate: false)
    end
end
