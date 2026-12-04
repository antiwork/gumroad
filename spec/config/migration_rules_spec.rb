# frozen_string_literal: true

require "spec_helper"

# Enforces the migration rule that used to be prose in CONTRIBUTING.md. Migrations at or below
# GRANDFATHERED_THROUGH predate the rule and are not checked.
#
# The patterns are matched against migration source text, not the schema: the spec has to fail in
# CI on a new migration file, before it ever reaches a database.
describe "db/migrate rules" do
  GRANDFATHERED_THROUGH = 20261228000002
  LARGE_TABLES = %w[users purchases].freeze
  LARGE_TABLE = "(?:#{LARGE_TABLES.join("|")})"
  # A table named as an argument: :users, "users", 'users'. The trailing guard keeps
  # :users_foo and :link_users out, since `_` is a word character.
  TABLE_ARG = "[:'\"]#{LARGE_TABLE}['\"]?(?![a-z0-9_])"
  # Every schema statement Active Record offers, including the plural/alias forms that do the same
  # DDL under a different name (remove_columns, add_belongs_to, add_check_constraint).
  STATEMENTS = %w[
    add_column remove_column remove_columns rename_column change_column change_column_default
    change_column_null change_column_comment add_reference remove_reference add_belongs_to
    remove_belongs_to add_index remove_index rename_index add_timestamps remove_timestamps
    add_check_constraint remove_check_constraint change_table alter_table drop_table rename_table
  ].join("|")
  # The table argument may be the second one (rename_table :old, :users), so allow a short run of
  # argument text after the statement name, but never across a closing paren. Arguments may start on
  # the next line (`add_column(` then `:users`), which is why the gap after the paren allows
  # whitespace including a newline.
  SCHEMA_CHANGE = Regexp.new(
    [
      "\\b(?:#{STATEMENTS})\\s*\\(?\\s*[^)\\n]{0,40}?#{TABLE_ARG}",
      # A schema-qualified or backticked name must still start at a table boundary, so
      # `ALTER TABLE link_users` is not a hit on users.
      "\\bALTER\\s+TABLE\\s+`?[^\\s`;]{0,64}?(?<![a-z0-9_])#{LARGE_TABLE}(?![a-z0-9_])"
    ].join("|"),
    Regexp::IGNORECASE
  )
  FOREIGN_KEY = /\badd_foreign_key\b|\bforeign_key:\s*(?:true|\{)/

  def self.violations(source)
    found = []
    found << "alters the users or purchases table, which is too large for schema changes: create a new table instead" if source.match?(SCHEMA_CHANGE)
    found << "uses a database-level foreign key: none in this repo" if source.match?(FOREIGN_KEY)
    found
  end

  it "flags the patterns it exists for" do
    [
      "add_column :users, :foo, :boolean",
      "add_index :purchases, :foo",
      "change_table(:users) { |t| t.string :x }",
      "add_foreign_key :a, :b",
      # The plural and alias spellings do the same DDL.
      "remove_columns :users, :a, :b",
      "add_belongs_to :purchases, :thing",
      "remove_belongs_to :users, :thing",
      "add_check_constraint :purchases, \"x > 0\", name: \"x_positive\"",
      "change_column_null :users, :x, false",
      "drop_table :users",
      "rename_table :old_name, :purchases",
      'add_column "users", :x, :string',
      # Arguments on the line after the call.
      "add_column(\n  :users, :foo, :boolean\n)"
    ].each { |source| expect(violations(source)).not_to be_empty, "expected a violation for #{source}" }
    expect(violations('execute "ALTER TABLE `users` ADD x int"')).not_to be_empty
    expect(violations('execute "ALTER TABLE gumroad.users ADD x int"')).not_to be_empty
  end

  it "leaves other tables and unrelated statements alone" do
    [
      "create_table :seller_things do |t| t.references :user end",
      "add_column :user_compliance_infos, :x, :string",
      "remove_columns :seller_profile_sections, :shown_products",
      "add_belongs_to :payment_options, :product_installment_plan",
      "change_table :links, bulk: true do |t| t.string :x end",
      "add_index :links, :user_id",
      # A column named after a large table is not that table's schema.
      "add_column :links, :users_count, :integer",
      # ...and a table whose name starts with one is a different table.
      "add_column :users_foo, :x, :string",
      # A foreign key on a new table is outside the rule only when it is declared by create_table.
      "create_table :seller_things, id: false do |t| t.bigint :user_id end",
      # A table whose name merely ends in a large table's name.
      'execute "ALTER TABLE link_users ADD x int"'
    ].each { |source| expect(violations(source)).to be_empty, "expected no violation for #{source}" }
  end

  it "holds for every migration added after the rule" do
    offenders = Dir[Rails.root.join("db/migrate/*.rb")].filter_map do |path|
      next if File.basename(path)[/\A\d+/].to_i <= GRANDFATHERED_THROUGH

      problems = violations(File.read(path))
      "#{File.basename(path)} #{problems.join("; ")}" if problems.any?
    end
    expect(offenders).to be_empty, offenders.join("\n")
  end

  def violations(source) = self.class.violations(source)
end
