# frozen_string_literal: true

class RecordTieredPricingMigration < ActiveRecord::Migration[5.1]
  def up
    add_column :links, :migrated_to_tiered_pricing_at, :datetime
    add_column :prices, :archived_at, :datetime
  end

  def down
    remove_column :prices, :archived_at
    remove_column :links, :migrated_to_tiered_pricing_at
  end
end
