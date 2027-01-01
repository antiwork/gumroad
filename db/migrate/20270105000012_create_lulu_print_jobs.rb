# frozen_string_literal: true

class CreateLuluPrintJobs < ActiveRecord::Migration[7.1]
  def change
    # if_not_exists guards against preview databases that already applied this
    # migration under its original version number (20270105000011) before it was
    # renumbered after main. Those databases recorded the old number, so the new
    # one reads as pending and re-runs create_table on a table that is already
    # there; without the guard that aborts the run and cancels every later
    # migration. Such a database lacks only the index on submitted_at, which
    # makes a daily query faster and nothing else.
    create_table :lulu_print_jobs, if_not_exists: true do |t|
      t.bigint :purchase_id, null: false
      t.bigint :base_variant_id, null: false
      t.string :external_id, null: false, index: { unique: true }
      t.string :lulu_id, index: { unique: true }
      t.string :status, null: false, default: "pending", index: true
      t.text :status_message
      t.integer :quantity, null: false
      t.string :pod_package_id, null: false
      t.string :interior_url, null: false, limit: 1024
      t.string :interior_md5, null: false
      t.string :cover_url, null: false, limit: 1024
      t.string :cover_md5, null: false
      t.string :shipping_level, null: false
      t.integer :quoted_cost_cents, null: false
      t.datetime :submitted_at
      t.timestamps

      t.index %i[purchase_id base_variant_id], unique: true
      t.index :submitted_at
    end
  end
end
