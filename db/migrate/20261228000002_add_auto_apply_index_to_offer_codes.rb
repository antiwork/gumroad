# frozen_string_literal: true

class AddAutoApplyIndexToOfferCodes < ActiveRecord::Migration[8.1]
  INDEX = "index_offer_codes_on_user_id_and_auto_apply_and_deleted_at"
  COLUMNS = [:user_id, :auto_apply, :deleted_at].freeze

  # User#auto_apply_offer_code is preloaded for every product card and filters on
  # (user_id, auto_apply, deleted_at); with only (user_id) indexed, MySQL reads every code of every seller on the page.
  # Guarded because schema.rb already carries the index, so a database built from the dump (staging, previews) has it before this runs.
  def up
    return if index_exists?(:offer_codes, COLUMNS, name: INDEX)

    add_index :offer_codes, COLUMNS, name: INDEX
  end

  def down
    remove_index :offer_codes, name: INDEX if index_exists?(:offer_codes, COLUMNS, name: INDEX)
  end
end
