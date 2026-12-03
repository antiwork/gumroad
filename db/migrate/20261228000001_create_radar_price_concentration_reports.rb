# frozen_string_literal: true

# One row per seller the price-concentration scan has reported (see
# AlertOnSellersWithConcentratedPricesJob). The scan is a daily sensor, so without a record of who
# it already named it would post the same sellers to the risk room every day. This table holds the
# last-reported snapshot so the job re-reports a seller only when the concentration gets worse.
class CreateRadarPriceConcentrationReports < ActiveRecord::Migration[7.1]
  def change
    create_table :radar_price_concentration_reports do |t|
      t.bigint :seller_id, null: false
      t.float :share, null: false
      t.integer :paid_sales, null: false
      t.datetime :reported_at, null: false

      t.timestamps
    end

    add_index :radar_price_concentration_reports, :seller_id, unique: true
  end
end
