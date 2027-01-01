# frozen_string_literal: true

class AddAttemptAndTrackingUrlToLuluPrintJobs < ActiveRecord::Migration[8.1]
  def change
    change_table :lulu_print_jobs, bulk: true do |t|
      t.integer :attempt, null: false, default: 1
      t.string :tracking_url, limit: 2083
      t.index %i[purchase_id base_variant_id attempt], unique: true, name: "index_lulu_print_jobs_on_purchase_variant_and_attempt"
    end
    remove_index :lulu_print_jobs, %i[purchase_id base_variant_id], unique: true
  end
end
