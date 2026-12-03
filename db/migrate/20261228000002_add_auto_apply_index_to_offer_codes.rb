# frozen_string_literal: true

class AddAutoApplyIndexToOfferCodes < ActiveRecord::Migration[8.1]
  INDEX = "index_offer_codes_on_user_id_and_auto_apply_and_deleted_at"

  # User#auto_apply_offer_code is preloaded for every product card and filters on
  # (user_id, auto_apply, deleted_at); with only (user_id) indexed, MySQL reads every code of every seller on the page.
  def change
    add_index :offer_codes, [:user_id, :auto_apply, :deleted_at], name: INDEX
  end
end
