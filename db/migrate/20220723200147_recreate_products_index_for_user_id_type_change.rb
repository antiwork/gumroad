# frozen_string_literal: true

class RecreateProductsIndexForUserIdTypeChange < ActiveRecord::Migration[6.1]
  def up
    return unless Rails.env.development?

    Link.__opensearch__.create_index!(force: true)
    Link.import
  end
end
