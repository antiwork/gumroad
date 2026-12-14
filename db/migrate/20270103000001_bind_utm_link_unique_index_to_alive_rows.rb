# frozen_string_literal: true

# The UTM uniqueness rule is "one alive link per (seller, utm params, destination)", and
# the model has always validated it against the alive scope. Two earlier migrations asked
# for `where: "deleted_at IS NULL"` on the index, but MySQL has no partial indexes, so
# Active Record dropped the condition and the index covers deleted rows too: a
# soft-deleted link keeps occupying its key forever, so a seller who deletes a link and
# reuses the same UTM parameters can never record a visit on it again (and re-creating it
# by hand raises RecordNotUnique).
#
# `alive_marker` is 1 for an alive link and NULL for a deleted one. MySQL treats NULLs in
# a unique index as non-conflicting, so deleted rows stop holding the key while the rule
# stays enforced in the database for alive rows.
class BindUtmLinkUniqueIndexToAliveRows < ActiveRecord::Migration[8.1]
  INDEX = "index_utm_links_on_utm_fields_and_target_resource"
  COLUMNS = [:seller_id, :utm_source, :utm_medium, :utm_campaign, :utm_term, :utm_content,
             :target_resource_type, :target_resource_id].freeze
  LENGTH = { utm_source: 100, utm_medium: 100, utm_campaign: 100, utm_term: 100, utm_content: 100 }.freeze

  # Built by hand in production: utm_links holds 1.1M rows and is written on every tracked
  # page view, so the index swap is a pt-osc run on a person's window and the deploy only
  # records this version.
  def up
    return if Rails.env.production?

    change_table :utm_links, bulk: true do |t|
      t.virtual :alive_marker, type: :boolean, as: "(CASE WHEN `deleted_at` IS NULL THEN 1 END)", stored: false
    end

    remove_index :utm_links, name: INDEX if index_exists?(:utm_links, name: INDEX)
    add_index :utm_links, COLUMNS + [:alive_marker], name: INDEX, unique: true, length: LENGTH
  end

  def down
    return if Rails.env.production?

    remove_index :utm_links, name: INDEX if index_exists?(:utm_links, name: INDEX)

    change_table :utm_links, bulk: true do |t|
      t.index COLUMNS, name: INDEX, unique: true, length: LENGTH
      t.remove :alive_marker
    end
  end
end
