# frozen_string_literal: true

class AddSenderToPostEmailBlasts < ActiveRecord::Migration[8.1]
  SUPERSEDED_VERSION = "20270103000002"

  def up
    add_column :post_email_blasts, :sender, :string, if_not_exists: true
  end

  def down
    # A preview that ran the original migration still needs the column.
    return if select_value("SELECT 1 FROM schema_migrations WHERE version = #{quote(SUPERSEDED_VERSION)}")

    remove_column :post_email_blasts, :sender, if_exists: true
  end
end
