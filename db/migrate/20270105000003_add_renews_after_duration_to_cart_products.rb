# frozen_string_literal: true

class AddRenewsAfterDurationToCartProducts < ActiveRecord::Migration[7.1]
  def change
    add_column :cart_products, :renews_after_duration, :boolean, default: false, null: false
  end
end
