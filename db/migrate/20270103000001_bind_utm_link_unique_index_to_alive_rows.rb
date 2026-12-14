# frozen_string_literal: true

# The MySQL adapter ignores partial index predicates. A NULL marker releases the key of a deleted link.
class BindUtmLinkUniqueIndexToAliveRows < ActiveRecord::Migration[8.1]
  INDEX = "index_utm_links_on_utm_fields_and_target_resource"
  COLUMNS = [:seller_id, :utm_source, :utm_medium, :utm_campaign, :utm_term, :utm_content,
             :target_resource_type, :target_resource_id].freeze
  LENGTH = { utm_source: 100, utm_medium: 100, utm_campaign: 100, utm_term: 100, utm_content: 100 }.freeze

  # Production uses a separate online schema change for this busy table.
  def up
    return if Rails.env.production?

    change_table :utm_links, bulk: true do |t|
      t.virtual :alive_marker, type: :boolean, as: "(CASE WHEN `deleted_at` IS NULL THEN 1 END)", stored: false
      t.remove_index name: INDEX if index_exists?(:utm_links, name: INDEX)
      t.index COLUMNS + [:alive_marker], name: INDEX, unique: true, length: LENGTH
    end
  end

  def down
    return if Rails.env.production?

    # A reused key can block rollback. One ALTER keeps the current index intact if MySQL rejects the old one.
    change_table :utm_links, bulk: true do |t|
      t.remove_index name: INDEX if index_exists?(:utm_links, name: INDEX)
      t.index COLUMNS, name: INDEX, unique: true, length: LENGTH
      t.remove :alive_marker
    end
  end
end
