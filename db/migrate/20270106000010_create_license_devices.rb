# frozen_string_literal: true

class CreateLicenseDevices < ActiveRecord::Migration[8.1]
  def change
    create_table :license_devices do |t|
      t.integer :license_id, null: false
      t.string :device_digest, null: false, limit: 64
      t.string :name, limit: 100
      t.datetime :last_seen_at, null: false
      t.datetime :removed_at
      t.timestamps

      t.index %i[license_id device_digest], unique: true
    end
  end
end
