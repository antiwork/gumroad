# frozen_string_literal: true

class AddRenewsAfterDurationToCartProducts < ActiveRecord::Migration[8.1]
  # Preview databases can still have either number. The profile migration
  # also uses the first one, so rollback keeps the column in that case.
  SUPERSEDED_VERSIONS = %w[20270105000003 20270105000005].freeze

  def up
    add_column :cart_products, :renews_after_duration, :boolean, default: false, null: false, if_not_exists: true
  end

  def down
    return if select_values("SELECT version FROM schema_migrations").intersect?(SUPERSEDED_VERSIONS)

    remove_column :cart_products, :renews_after_duration, if_exists: true
  end
end
