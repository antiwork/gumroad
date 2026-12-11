# frozen_string_literal: true

class AddLastDownloadedAtToProductFilesArchives < ActiveRecord::Migration[8.1]
  def change
    # if_not_exists: the version moved from 20270101000003 to 20270101000004 when main took 0003
    # for add_layout_to_rich_contents. A preview database that already applied 0003 records the old
    # version, so the renumbered file reads as pending and meets the column that is already there.
    add_column :product_files_archives, :last_downloaded_at, :datetime, if_not_exists: true
  end
end
