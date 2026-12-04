# frozen_string_literal: true

class CreateSellerLifecycleDaily < ActiveRecord::Migration[8.1]
  def change
    create_table :seller_lifecycle_daily do |t|
      # No foreign key on purpose: users is large, and a FK adds a validation lock on every insert
      # for a table only the nightly refresh writes.
      t.bigint :user_id, null: false
      t.string :state, null: false
      t.datetime :last_sale_at
      t.bigint :net_gmv_30d_cents, null: false, default: 0
      t.bigint :net_gmv_90d_cents, null: false, default: 0
      t.bigint :net_gmv_365d_cents, null: false, default: 0
      t.bigint :net_gmv_prior_90d_cents, null: false, default: 0
      t.integer :reachable_audience_count, null: false, default: 0
      t.datetime :last_installment_sent_at
      t.datetime :last_sign_in_at
      t.boolean :send_eligible, null: false, default: false
      t.datetime :demand_signal_at
      t.json :demand_signals
      t.datetime :computed_at, null: false
      t.timestamps
      t.index :user_id, unique: true
      t.index [:state, :net_gmv_365d_cents], name: "index_seller_lifecycle_daily_on_state_and_gmv"
    end
  end
end
