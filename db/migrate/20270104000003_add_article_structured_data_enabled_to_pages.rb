# frozen_string_literal: true

class AddArticleStructuredDataEnabledToPages < ActiveRecord::Migration[8.1]
  SUPERSEDED_VERSION = "20270104000001"

  def up
    return if column_exists?(:pages, :article_structured_data_enabled)

    add_column :pages, :article_structured_data_enabled, :boolean, default: false, null: false
  end

  def down
    # A preview that ran the original migration still needs the column.
    return if select_value("SELECT 1 FROM schema_migrations WHERE version = #{quote(SUPERSEDED_VERSION)}")

    remove_column :pages, :article_structured_data_enabled, if_exists: true
  end
end
