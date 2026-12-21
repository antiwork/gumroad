# frozen_string_literal: true

class AddArticleStructuredDataEnabledToPages < ActiveRecord::Migration[7.1]
  def change
    add_column :pages, :article_structured_data_enabled, :boolean, default: false, null: false
  end
end
