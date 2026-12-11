# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270101000004_add_last_downloaded_at_to_product_files_archives").to_s

describe AddLastDownloadedAtToProductFilesArchives do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }

  # schema.rb already carries the column, which is the state a test database is loaded into, and it
  # is also the state this migration met on staging: that database applied the migration as
  # 20270101000003 before it was renumbered to 20270101000004, so the renumbered version reads as
  # pending against a column that is already there.
  it "runs on a database that already has the column instead of aborting every later migration" do
    expect(connection.column_exists?(:product_files_archives, :last_downloaded_at)).to be(true)

    expect { migration.migrate(:up) }.not_to raise_error
  end

  it "leaves the column in place with its datetime type" do
    migration.migrate(:up)

    column = connection.columns(:product_files_archives).find { _1.name == "last_downloaded_at" }
    expect(column).to be_present
    expect(column.type).to eq(:datetime)
  end
end
