# frozen_string_literal: true

# One row per seller, rebuilt nightly by SellerLifecycleDailyRefreshJob (gp#5125).
#
# This exists because the Creator Desk and the always-on win-back workflows both need "who is going
# quiet, how much are they worth, and can we still reach them" — a question that cannot be answered
# from users or purchases at request time without scanning years of sales per page view.
class SellerLifecycleDaily < ApplicationRecord
  # The plan and the Creator Desk name this table seller_lifecycle_daily (gp#5125); Rails would
  # pluralise it to ..._dailies.
  self.table_name = "seller_lifecycle_daily"

  belongs_to :user

  # never_sold: has a product but no successful sale yet; the win-back pool, not the Relaunch pool.
  # at_risk: sold recently, but trailing 90-day net GMV fell by half or more against the 90 days before.
  STATES = %w[never_sold active at_risk dormant lapsed].freeze

  validates :state, inclusion: { in: STATES }

  scope :relaunchable, -> { where(state: %w[dormant lapsed]) }
  scope :reachable, -> { where(send_eligible: true) }
end
