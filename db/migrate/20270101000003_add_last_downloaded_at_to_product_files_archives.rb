# frozen_string_literal: true

class AddLastDownloadedAtToProductFilesArchives < ActiveRecord::Migration[8.1]
  def change
    add_column :product_files_archives, :last_downloaded_at, :datetime
  end
end
