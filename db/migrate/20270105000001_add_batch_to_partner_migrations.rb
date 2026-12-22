# frozen_string_literal: true

class AddBatchToPartnerMigrations < ActiveRecord::Migration[8.1]
  def change
    # Every existing export is batch 1.
    change_table :partner_migrations, bulk: true do |t|
      t.integer :batch, default: 1, null: false
      t.index [:oauth_application_id, :external_user_id, :batch, :part], unique: true, name: "index_partner_migrations_on_app_external_user_batch_and_part"
    end
    remove_index :partner_migrations, [:oauth_application_id, :external_user_id, :part], unique: true, name: "index_partner_migrations_on_application_external_user_and_part"
  end
end
