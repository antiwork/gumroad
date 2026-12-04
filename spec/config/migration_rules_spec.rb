# frozen_string_literal: true

require "spec_helper"

# Enforces the migration rules that used to be prose in CONTRIBUTING.md. Migrations at or below
# GRANDFATHERED_THROUGH predate the rules and are not checked.
describe "db/migrate rules" do
  GRANDFATHERED_THROUGH = 20261228000002
  LARGE_TABLES = %w[users purchases].freeze
  SCHEMA_CHANGE = /\b(?:add_column|remove_column|rename_column|change_column\w*|add_index|remove_index|rename_index|add_reference|remove_reference|add_timestamps|remove_timestamps)\s*\(?\s*[:"'](?:#{LARGE_TABLES.join("|")})\b|\b(?:change_table|alter_table)\s*\(?\s*[:"'](?:#{LARGE_TABLES.join("|")})\b|ALTER\s+TABLE\s+`?(?:#{LARGE_TABLES.join("|")})\b/i

  def self.violations(source)
    found = []
    found << "alters the users or purchases table, which is too large for schema changes: create a new table instead" if source.match?(SCHEMA_CHANGE)
    found << "uses add_foreign_key: no database-level foreign keys in this repo" if source.match?(/\badd_foreign_key\b|\bforeign_key:\s*(?:true|\{)/)
    found
  end

  it "flags the patterns it exists for" do
    expect(violations("add_column :users, :foo, :boolean")).not_to be_empty
    expect(violations("add_index :purchases, :foo")).not_to be_empty
    expect(violations("change_table(:users) { |t| t.string :x }")).not_to be_empty
    expect(violations("add_foreign_key :a, :b")).not_to be_empty
    expect(violations("create_table :seller_things do |t| t.references :user end")).to be_empty
    expect(violations("add_column :user_compliance_infos, :x, :string")).to be_empty
  end

  it "holds for every migration added after the rules" do
    offenders = Dir[Rails.root.join("db/migrate/*.rb")].filter_map do |path|
      next if File.basename(path)[/\A\d+/].to_i <= GRANDFATHERED_THROUGH
      problems = violations(File.read(path))
      "#{File.basename(path)} #{problems.join("; ")}" if problems.any?
    end
    expect(offenders).to be_empty, offenders.join("\n")
  end

  def violations(source) = self.class.violations(source)
end
