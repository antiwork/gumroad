# frozen_string_literal: true

class AddRenewsAfterDurationToCartProducts < ActiveRecord::Migration[8.1]
  # This migration first ran as 20270105000003, and this branch's preview database still records that
  # number. main now uses it for AddProfileLayoutToSellerProfiles, so it is recorded nearly everywhere,
  # and down keeps the column there, as CONTRIBUTING.md asks for a renumbered migration.
  SUPERSEDED_VERSION = "20270105000003"

  def up
    add_column :cart_products, :renews_after_duration, :boolean, default: false, null: false, if_not_exists: true
  end

  def down
    return if select_value("SELECT 1 FROM schema_migrations WHERE version = #{connection.quote(SUPERSEDED_VERSION)}").present?

    remove_column :cart_products, :renews_after_duration, if_exists: true
  end
end
