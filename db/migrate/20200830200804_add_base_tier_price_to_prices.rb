# frozen_string_literal: true

class AddBaseTierPriceToPrices < ActiveRecord::Migration[5.1]
  def up
    add_column :prices, :base_tier_price, :boolean
  end

  def down
    remove_column :prices, :base_tier_price
  end
end
