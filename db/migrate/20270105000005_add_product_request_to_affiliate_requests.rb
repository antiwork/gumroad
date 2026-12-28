# frozen_string_literal: true

class AddProductRequestToAffiliateRequests < ActiveRecord::Migration[8.1]
  def change
    change_table :affiliate_requests, bulk: true do |t|
      t.bigint :requester_id
      t.bigint :product_id
      t.integer :affiliate_basis_points
      t.index [:requester_id, :product_id]
    end
  end
end
