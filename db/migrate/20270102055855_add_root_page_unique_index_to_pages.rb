# frozen_string_literal: true

# Lets the database enforce "one root page per owner". A root page has a NULL
# slug, and MySQL unique indexes treat NULLs as distinct, so the existing
# (pageable_type, pageable_id, slug) index never caught two roots. The model
# used a locking read instead, whose gap lock deadlocked unrelated saves.
# root_marker is 1 for a root page and NULL for a slugged one, so this index
# allows any number of slugged pages and one root page per owner.
class AddRootPageUniqueIndexToPages < ActiveRecord::Migration[8.1]
  def change
    change_table :pages, bulk: true do |t|
      t.virtual :root_marker, type: :boolean, as: "(CASE WHEN `slug` IS NULL THEN 1 END)", stored: false
      t.index [:pageable_type, :pageable_id, :root_marker], unique: true, name: "index_pages_on_pageable_and_root_marker"
    end
  end
end
