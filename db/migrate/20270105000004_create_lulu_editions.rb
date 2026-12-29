# frozen_string_literal: true

class CreateLuluEditions < ActiveRecord::Migration[8.1]
  def change
    create_table :lulu_editions do |t|
      t.bigint :base_variant_id, null: false, index: { unique: true }
      t.string :pod_package_id, null: false
      t.string :revision, null: false
      t.datetime :check_started_at
      t.string :interior_url, limit: 1024
      t.string :interior_md5
      t.string :interior_validation_id
      t.string :interior_status
      t.text :interior_error
      t.integer :page_count
      t.string :cover_url, limit: 1024
      t.string :cover_md5
      t.string :cover_validation_id
      t.string :cover_status
      t.text :cover_error
      t.decimal :cover_width_points, precision: 8, scale: 3
      t.decimal :cover_height_points, precision: 8, scale: 3
      t.json :cost_cents_by_country
      t.timestamps
    end
  end
end
