# frozen_string_literal: true

# One row per seller the price-concentration scan has reported (see
# AlertOnSellersWithConcentratedPricesJob). The scan is a daily sensor, so without a record of who
# it already named it would post the same sellers to the risk room every day. This table holds the
# last-reported snapshot so the job re-reports a seller only when the concentration gets worse.
class CreateRadarPriceConcentrationReports < ActiveRecord::Migration[7.1]
  # Renumbered: the superseded 20261228000001 already ran on the staging databases that took the
  # first push, so this version has to leave a table that older run created alone.
  SUPERSEDED_VERSION = "20261228000001"
  INDEX_NAME = "index_radar_price_concentration_reports_on_seller_id"

  def up
    create_table :radar_price_concentration_reports, if_not_exists: true do |t|
      t.bigint :seller_id, null: false
      t.float :share, null: false
      t.integer :paid_sales, null: false
      t.datetime :reported_at, null: false

      t.timestamps
    end

    add_index :radar_price_concentration_reports, :seller_id, unique: true, name: INDEX_NAME, if_not_exists: true
  end

  def down
    return unless table_exists?(:radar_price_concentration_reports)
    return if superseded_version_applied?

    drop_table :radar_price_concentration_reports
  end

  private
    def superseded_version_applied?
      connection.select_value(
        ActiveRecord::Base.sanitize_sql_array(
          ["SELECT 1 FROM schema_migrations WHERE version = ? LIMIT 1", SUPERSEDED_VERSION]
        )
      ).present?
    end
end
