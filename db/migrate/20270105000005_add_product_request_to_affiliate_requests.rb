# frozen_string_literal: true

class AddProductRequestToAffiliateRequests < ActiveRecord::Migration[8.1]
  # This migration first ran as 20270105000003 on this branch's preview database, which already has the
  # columns. main now uses that number for AddProfileLayoutToSellerProfiles, so it is recorded nearly
  # everywhere, and down keeps the columns there, as CONTRIBUTING.md asks for a renumbered migration.
  SUPERSEDED_VERSION = "20270105000003"

  # All of it is one ALTER, so a table with the first column has the others and the index too.
  def up
    return if column_exists?(:affiliate_requests, :requester_id)

    change_table :affiliate_requests, bulk: true do |t|
      t.bigint :requester_id
      t.bigint :product_id
      t.integer :affiliate_basis_points
      t.index [:requester_id, :product_id]
    end
  end

  def down
    return if select_value("SELECT 1 FROM schema_migrations WHERE version = #{connection.quote(SUPERSEDED_VERSION)}").present?

    change_table :affiliate_requests, bulk: true do |t|
      t.remove_index [:requester_id, :product_id]
      t.remove :requester_id, :product_id, :affiliate_basis_points
    end
  end
end
