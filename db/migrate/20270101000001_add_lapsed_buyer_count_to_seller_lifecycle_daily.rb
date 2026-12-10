# frozen_string_literal: true

class AddLapsedBuyerCountToSellerLifecycleDaily < ActiveRecord::Migration[8.1]
  # The lapsed-buyer count the lifecycle email shows ("1,840 customers ... can still hear from
  # you", gp#5125 plan section 4). It is a count of the seller's audience_members whose last
  # purchase is older than LAPSED_WINDOW, so it is derived from audience_members at refresh time and
  # stored here for the same reason the rest of the row is: the email and the Creator Desk must not
  # scan years of purchases per page view.
  def change
    add_column :seller_lifecycle_daily, :lapsed_buyer_count, :integer, null: false, default: 0
  end
end
