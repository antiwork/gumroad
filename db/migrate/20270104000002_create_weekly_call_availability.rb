# frozen_string_literal: true

class CreateWeeklyCallAvailability < ActiveRecord::Migration[7.1]
  SUPERSEDED_VERSION = "20270104000001"

  def up
    create_table :call_availability_rules, if_not_exists: true do |t|
      t.references :call, null: false, index: true
      t.integer :day_of_week, null: false
      t.string :start_time, null: false, limit: 5
      t.string :end_time, null: false, limit: 5
      t.timestamps
    end

    create_table :call_availability_exceptions, if_not_exists: true do |t|
      t.references :call, null: false, index: false
      t.date :date, null: false
      t.timestamps
      t.index [:call_id, :date], unique: true
    end
  end

  def down
    # A preview may still track the original migration as applied.
    return if select_value("SELECT 1 FROM schema_migrations WHERE version = #{quote(SUPERSEDED_VERSION)}")

    drop_table :call_availability_exceptions, if_exists: true
    drop_table :call_availability_rules, if_exists: true
  end
end
