# frozen_string_literal: true

# The tiered pricing migration of 2020 recorded its progress in this column, and nothing has read
# or written it since. Its sibling `prices.base_tier_price` (and `prices.archived_at`) were dropped
# in 20231228200056. No code, spec or fixture names the column.
class RemoveMigratedToTieredPricingAtFromLinks < ActiveRecord::Migration[8.1]
  def up
    remove_column :links, :migrated_to_tiered_pricing_at
  end

  def down
    add_column :links, :migrated_to_tiered_pricing_at, :datetime
  end
end
