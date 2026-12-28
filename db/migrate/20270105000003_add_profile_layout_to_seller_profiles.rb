# frozen_string_literal: true

class AddProfileLayoutToSellerProfiles < ActiveRecord::Migration[8.1]
  def change
    add_column :seller_profiles, :profile_layout, :string
  end
end
