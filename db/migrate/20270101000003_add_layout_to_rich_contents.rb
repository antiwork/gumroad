# frozen_string_literal: true

class AddLayoutToRichContents < ActiveRecord::Migration[8.1]
  # Nullable with no default and no backfill, so MySQL adds it as a metadata-only change: NULL is
  # what every existing page keeps, and RichContent#layout reads NULL as the list.
  def change
    add_column :rich_contents, :layout, :string
  end
end
