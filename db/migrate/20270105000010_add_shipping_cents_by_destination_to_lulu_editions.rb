# frozen_string_literal: true

class AddShippingCentsByDestinationToLuluEditions < ActiveRecord::Migration[7.1]
  def change
    add_column :lulu_editions, :shipping_cents_by_destination, :json
  end
end
