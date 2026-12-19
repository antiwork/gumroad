# frozen_string_literal: true

class AddSenderToPostEmailBlasts < ActiveRecord::Migration[8.1]
  def change
    add_column :post_email_blasts, :sender, :string
  end
end
