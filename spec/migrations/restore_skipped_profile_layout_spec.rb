# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270105000007_restore_skipped_profile_layout").to_s

describe RestoreSkippedProfileLayout do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }

  after do
    connection.add_column(:seller_profiles, :profile_layout, :string, if_not_exists: true)
  end

  it "restores the column when a preview recorded the profile migration version for a different change" do
    connection.remove_column(:seller_profiles, :profile_layout)

    migration.migrate(:up)

    expect(connection.column_exists?(:seller_profiles, :profile_layout, :string)).to be(true)
  end

  it "keeps the original profile column through a migration and rollback" do
    migration.migrate(:up)
    migration.migrate(:down)

    expect(connection.column_exists?(:seller_profiles, :profile_layout, :string)).to be(true)
  end
end
