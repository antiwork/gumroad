# frozen_string_literal: true

class CreatePaypalPayoutFallbacks < ActiveRecord::Migration[8.1]
  def change
    create_table :paypal_payout_fallbacks do |t|
      t.bigint :payment_id, null: false
      t.bigint :blocked_until, null: false
    end
  end
end
