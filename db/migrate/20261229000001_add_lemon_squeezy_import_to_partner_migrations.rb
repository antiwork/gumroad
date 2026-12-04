# frozen_string_literal: true

class AddLemonSqueezyImportToPartnerMigrations < ActiveRecord::Migration[8.1]
  def change
    change_table :partner_migrations, bulk: true do |t|
      # The seller's Lemon Squeezy API key, encrypted, on part 1, only while the import runs.
      t.text :source_api_key
      # The products that the import left out, with the reason for each: [{ "name" =>, "reason" => }].
      t.json :skipped_products
    end
  end
end
