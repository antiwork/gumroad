#!/usr/bin/env ruby
# frozen_string_literal: true

# Tests for bin/check-migration-column-drops.
#
# Same shape as check_migration_versions_test.rb: throwaway git repositories
# with model, schema and migration source as text, no Rails, no database.
#
#   ruby spec/bin/check_migration_column_drops_test.rb

require "tmpdir"
require "fileutils"
require "open3"

CHECKER = File.expand_path("../../bin/check-migration-column-drops", __dir__)

MIGRATION_NAME = "20270101000001_change.rb"

$failures = []
$count = 0

DEFAULT_SCHEMA = <<~RUBY
  ActiveRecord::Schema[8.1].define(version: 2025_01_01_000001) do
    create_table "links", force: :cascade do |t|
      t.string "name"
      t.datetime "migrated_to_tiered_pricing_at"
      t.bigint "user_id"
      t.datetime "created_at", precision: nil
      t.datetime "updated_at"
    end
    create_table "prices", force: :cascade do |t|
      t.integer "amount_cents"
      t.datetime "archived_at"
    end
  end
RUBY

LINK_MODEL = <<~RUBY
  # frozen_string_literal: true
  class Link < ApplicationRecord
    has_many :selected_products, class_name: "Link"
    # remove_column :links, :name is written in a comment in some files
  end
RUBY

PRICE_MODEL = <<~RUBY
  # frozen_string_literal: true
  class BasePrice < ApplicationRecord
    self.table_name = "prices"
  end
RUBY

# base_models / head_models: { "links" => source }; a nil value removes the
# file in that commit.
def build_repo(dir, base_models: {}, head_models: {}, schema: DEFAULT_SCHEMA, head_schema: :same,
               head_migration: nil, migration_name: MIGRATION_NAME)
  Dir.chdir(dir) do
    system("git init -q .", exception: true)
    system("git config user.email t@t.t", exception: true)
    system("git config user.name t", exception: true)
    system("git config commit.gpgsign false", exception: true)

    write = lambda do |models, schema_text, migration|
      FileUtils.rm_rf("app")
      FileUtils.mkdir_p(["app/models", "db/migrate"])
      models.each do |name, source|
        next if source.nil?

        FileUtils.mkdir_p(File.dirname("app/models/#{name}.rb"))
        File.write("app/models/#{name}.rb", source)
      end
      if schema_text == :absent
        FileUtils.rm_f("db/schema.rb")
      else
        File.write("db/schema.rb", schema_text)
      end
      File.write("db/migrate/#{migration_name}", migration) if migration
      system("git add -A", exception: true)
      system("git commit -q -m x --allow-empty", exception: true)
    end

    FileUtils.mkdir_p(["app/models", "db/migrate"])
    File.write("db/migrate/20250101000001_initial.rb", "# noop\n")
    write.call(base_models, schema, nil)
    system("git branch -f base HEAD", exception: true)

    head_schema_text = head_schema == :same ? schema : head_schema
    write.call(base_models.merge(head_models), head_schema_text, head_migration)
  end
end

def check(name, expect:, expect_output: nil, **repo_args)
  $count += 1
  Dir.mktmpdir do |dir|
    build_repo(dir, **repo_args)
    stdout, stderr, status = Open3.capture3("ruby", CHECKER, "base", "HEAD", chdir: dir)
    combined = stdout + stderr

    expected_status = expect == :pass ? 0 : 1
    actual = status.exitstatus == expected_status ? expect : "exit #{status.exitstatus}"
    if actual != expect
      $failures << "#{name}\n    expected #{expect} (exit #{expected_status}), got #{actual}\n#{combined.gsub(/^/, '    ')}"
      puts "  FAIL  #{name}"
      return
    end

    if expect_output && !combined.include?(expect_output)
      $failures << "#{name}\n    output missing #{expect_output.inspect}\n#{combined.gsub(/^/, '    ')}"
      puts "  FAIL  #{name}"
      return
    end

    puts "  ok    #{name}"
  end
end

def check_operational(name, argv: ["base", "HEAD"], **repo_args)
  $count += 1
  Dir.mktmpdir do |dir|
    build_repo(dir, **repo_args)
    stdout, stderr, status = Open3.capture3("ruby", CHECKER, *argv, chdir: dir)
    combined = stdout + stderr

    if status.exitstatus != 2
      $failures << "#{name}\n    expected exit 2 (could not run), got #{status.exitstatus}\n#{combined.gsub(/^/, '    ')}"
      puts "  FAIL  #{name}"
      return
    end

    unless combined.include?("could not run")
      $failures << "#{name}\n    output missing \"could not run\"\n#{combined.gsub(/^/, '    ')}"
      puts "  FAIL  #{name}"
      return
    end

    puts "  ok    #{name}"
  end
end

def remove_link_column(table: "links", column: "migrated_to_tiered_pricing_at")
  <<~RUBY
    # frozen_string_literal: true
    class RemoveColumn < ActiveRecord::Migration[8.1]
      def up
        remove_column :#{table}, :#{column}
      end

      def down
        add_column :#{table}, :#{column}, :datetime
      end
    end
  RUBY
end

MARKETING_SCHEMA = DEFAULT_SCHEMA.sub(
  'create_table "prices"',
  "create_table \"marketing_actions\", force: :cascade do |t|\n    t.string \"name\"\n  end\n  create_table \"prices\""
)

puts "check-migration-column-drops"

# The incident (#10159): a column dropped while the base release still reads it.
check(
  "removes a column the base model does not ignore (PR #10159)",
  base_models: { "link" => LINK_MODEL },
  head_migration: remove_link_column,
  expect: :fail,
  expect_output: "removes links.migrated_to_tiered_pricing_at"
)

check(
  "the failure names the model and points at ignored_columns",
  base_models: { "link" => LINK_MODEL },
  head_migration: remove_link_column,
  expect: :fail,
  expect_output: "Link (app/models/link.rb)"
)

check(
  "ignored_columns on the base model lets the removal through",
  base_models: { "link" => LINK_MODEL.sub("< ApplicationRecord", "< ApplicationRecord\n  self.ignored_columns = %w(migrated_to_tiered_pricing_at)") },
  head_migration: remove_link_column,
  expect: :pass
)

check(
  "ignored_columns covers only the listed column",
  base_models: { "link" => LINK_MODEL.sub("< ApplicationRecord", "< ApplicationRecord\n  self.ignored_columns += [:migrated_to_tiered_pricing_at]") },
  head_migration: remove_link_column,
  expect: :pass
)

check(
  "remove_columns flags the column that is not ignored",
  base_models: { "link" => LINK_MODEL.sub("< ApplicationRecord", "< ApplicationRecord\n  self.ignored_columns += [:migrated_to_tiered_pricing_at]") },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    remove_columns :links, :migrated_to_tiered_pricing_at, :name\n  end\nend\n),
  expect: :fail,
  expect_output: "removes links.name"
)

# unused_columns only raises on access; the column is still in the model's
# SELECT list, so it does not protect the previous release.
check(
  "unused_columns alone does not let the removal through",
  base_models: { "link" => LINK_MODEL.sub("< ApplicationRecord", "< ApplicationRecord\n  unused_columns :migrated_to_tiered_pricing_at") },
  head_migration: remove_link_column,
  expect: :fail,
  expect_output: "removes links.migrated_to_tiered_pricing_at"
)

# Both halves in one pull request is still one deploy: the release serving
# traffic at deploy time is the base branch's, which does not ignore the
# column yet.
check(
  "adding ignored_columns in the same pull request is not enough",
  base_models: { "link" => LINK_MODEL },
  head_models: { "link" => LINK_MODEL.sub("< ApplicationRecord", "< ApplicationRecord\n  self.ignored_columns = %w(migrated_to_tiered_pricing_at)") },
  head_migration: remove_link_column,
  expect: :fail,
  expect_output: "does not ignore it"
)

check(
  "rename_column fails",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    rename_column :links, :name, :title\n  end\nend\n),
  expect: :fail,
  expect_output: "renames links.name"
)

check(
  "change_table t.remove fails",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    change_table :links, bulk: true do |t|\n      t.remove :migrated_to_tiered_pricing_at\n    end\n  end\nend\n),
  expect: :fail,
  expect_output: "removes links.migrated_to_tiered_pricing_at"
)

check(
  "change_table t.remove_references covers the _id column",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    change_table :links, bulk: true do |t|\n      t.remove_references :user\n    end\n  end\nend\n),
  expect: :fail,
  expect_output: "removes links.user_id"
)

check(
  "change_table t.remove_timestamps covers created_at and updated_at",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    change_table :links do |t|\n      t.remove_timestamps\n    end\n  end\nend\n),
  expect: :fail,
  expect_output: "removes links.updated_at"
)

check(
  "raw ALTER TABLE ... DROP COLUMN fails",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def up\n    execute "ALTER TABLE `links` DROP COLUMN `migrated_to_tiered_pricing_at`"\n  end\nend\n),
  expect: :fail,
  expect_output: "removes links.migrated_to_tiered_pricing_at"
)

check(
  "raw ALTER TABLE ... RENAME COLUMN fails",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def up\n    execute "ALTER TABLE links RENAME COLUMN name TO title"\n  end\nend\n),
  expect: :fail,
  expect_output: "renames links.name"
)

# A down method is the rollback path and never runs against the release on the
# base branch. The additive migrations in db/migrate all remove in `down`.
check(
  "a removal in def down is not a finding",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def up\n    add_column :links, :status, :string\n  end\n\n  def down\n    remove_column :links, :name\n  end\nend\n),
  expect: :pass
)

check(
  "a removal in a reversible dir.down block is not a finding",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    reversible do |dir|\n      dir.up { add_column :links, :status, :string }\n      dir.down { remove_column :links, :name }\n    end\n  end\nend\n),
  expect: :pass
)

check(
  "a commented-out remove_column is not a finding",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    # remove_column :links, :migrated_to_tiered_pricing_at\n    add_column :links, :status, :string\n  end\nend\n),
  expect: :pass
)

check(
  "an additive migration passes",
  base_models: { "link" => LINK_MODEL },
  head_migration: %(class R < ActiveRecord::Migration[8.1]\n  def change\n    add_column :links, :status, :string\n    add_index :links, :status\n  end\nend\n),
  expect: :pass
)

# A column the base schema does not have is not in the release's cached column
# list. The migration then has nothing to protect.
check(
  "removing a column base schema.rb does not list passes",
  base_models: { "link" => LINK_MODEL },
  head_migration: remove_link_column(column: "never_deployed"),
  expect: :pass
)

# self.table_name overrides the derived name: BasePrice is on "prices".
check(
  "explicit self.table_name resolves the model",
  base_models: { "price" => PRICE_MODEL },
  head_migration: remove_link_column(table: "prices", column: "archived_at"),
  expect: :fail,
  expect_output: "BasePrice (app/models/price.rb)"
)

check(
  "ignored_columns on an explicit-table_name model lets the removal through",
  base_models: { "price" => PRICE_MODEL.sub("< ApplicationRecord", "< ApplicationRecord\n  self.ignored_columns = %w(archived_at)") },
  head_migration: remove_link_column(table: "prices", column: "archived_at"),
  expect: :pass
)

# No model maps to the table, so nothing on base ignores the column yet.
check(
  "a table with no model on base fails and says so",
  base_models: {},
  head_migration: remove_link_column,
  expect: :fail,
  expect_output: "No model in app/models on base maps to table `links`"
)

# STI: the subclass inherits its parent's table, so a model on it exists.
check(
  "an STI subclass does not hide the table's model",
  base_models: {
    "bank_account" => "class BankAccount < ApplicationRecord\nend\n",
    "ach_account" => "class AchAccount < BankAccount\nend\n",
  },
  schema: DEFAULT_SCHEMA.sub('create_table "prices"', "create_table \"bank_accounts\", force: :cascade do |t|\n    t.string \"name\"\n  end\n  create_table \"prices\""),
  head_migration: remove_link_column(table: "bank_accounts", column: "name"),
  expect: :fail,
  expect_output: "BankAccount (app/models/bank_account.rb)"
)

check(
  "a namespaced model maps to its prefixed table",
  base_models: { "marketing/action" => "module Marketing\nend\nclass Marketing::Action < ApplicationRecord\nend\n" },
  schema: MARKETING_SCHEMA,
  head_migration: remove_link_column(table: "marketing_actions", column: "name"),
  expect: :fail,
  expect_output: "Marketing::Action (app/models/marketing/action.rb)"
)

check(
  "ignored_columns with %w[...] on a namespaced model lets it through",
  base_models: { "marketing/action" => "module Marketing\nend\nclass Marketing::Action < ApplicationRecord\n  self.ignored_columns = %w(name)\nend\n" },
  schema: MARKETING_SCHEMA,
  head_migration: remove_link_column(table: "marketing_actions", column: "name"),
  expect: :pass
)

check(
  "no new migration passes",
  base_models: { "link" => LINK_MODEL },
  expect: :pass
)

# Exit-code contract: 1 is a finding, anything else must not read as one.
check_operational(
  "an unresolvable base ref exits operational, not as a finding",
  argv: ["no-such-ref", "HEAD"],
  base_models: { "link" => LINK_MODEL },
  head_migration: remove_link_column
)

check_operational(
  "an unresolvable head ref exits operational, not as a finding",
  argv: ["base", "no-such-ref"],
  base_models: { "link" => LINK_MODEL },
  head_migration: remove_link_column
)

$count += 1
Dir.mktmpdir do |dir|
  _out, err, status = Open3.capture3("ruby", CHECKER, "base", "HEAD", chdir: dir)
  if status.exitstatus == 2 && err.include?("could not run")
    puts "  ok    outside a git repository exits operational"
  else
    $failures << "outside a git repository exits operational\n    got exit #{status.exitstatus}\n#{err}"
    puts "  FAIL  outside a git repository exits operational"
  end
end

puts
if $failures.empty?
  puts "#{$count} checks passed."
  exit 0
end

warn "#{$failures.size} of #{$count} checks FAILED:\n\n"
$failures.each { |f| warn "  #{f}\n\n" }
exit 1
