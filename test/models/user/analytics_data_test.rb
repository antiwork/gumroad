# frozen_string_literal: true

require "test_helper"

class User::AnalyticsDataTest < ActiveSupport::TestCase
  setup do
    @seller = create_user
  end

  teardown do
    Feature.deactivate_user(:meta_pixel_add_to_cart, @seller)
  end

  test "analytics_data omits the Meta AddToCart switch while the flag is off" do
    assert_not @seller.analytics_data.key?(:facebook_add_to_cart)
  end

  test "analytics_data turns on Meta AddToCart for a flagged seller" do
    Feature.activate_user(:meta_pixel_add_to_cart, @seller)

    assert_equal true, @seller.analytics_data[:facebook_add_to_cart]
  end
end
