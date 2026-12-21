# frozen_string_literal: true

class CreateCallAvailabilityRulesAndExceptions < ActiveRecord::Migration[7.1]
  def change
    create_table :call_availability_rules do |t|
      t.references :call, null: false, index: true
      t.integer :day_of_week, null: false
      t.string :start_time, null: false, limit: 5
      t.string :end_time, null: false, limit: 5
      t.timestamps
    end

    create_table :call_availability_exceptions do |t|
      t.references :call, null: false, index: false
      t.date :date, null: false
      t.timestamps
      t.index [:call_id, :date], unique: true
    end
  end
end
