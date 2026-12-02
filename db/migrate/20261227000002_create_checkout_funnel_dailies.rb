# frozen_string_literal: true

class CreateCheckoutFunnelDailies < ActiveRecord::Migration[8.1]
  def change
    create_table :checkout_funnel_dailies do |t|
      t.bigint :seller_id, null: false
      t.bigint :product_id, null: false
      t.date :date, null: false
      t.integer :visitors, null: false, default: 0
      t.integer :abandoned, null: false, default: 0
      t.datetime :computed_at, null: false
      t.timestamps

      t.index [:product_id, :date], unique: true
      t.index [:seller_id, :date]
    end
  end
end
