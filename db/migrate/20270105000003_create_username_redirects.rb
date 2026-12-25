# frozen_string_literal: true

class CreateUsernameRedirects < ActiveRecord::Migration[8.1]
  def change
    create_table :username_redirects do |t|
      t.belongs_to :seller, null: false
      t.string :username, null: false
      t.timestamps

      t.index :username, unique: true
    end
  end
end
