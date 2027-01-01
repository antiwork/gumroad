# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270105000012_create_lulu_print_jobs").to_s

describe CreateLuluPrintJobs do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }

  # schema.rb already carries the table, which is the state a test database is loaded into, and it is
  # also the state a preview database is in: it applied the migration as 20270105000011 before it was
  # renumbered to 20270105000012 after main, so the renumbered version reads as pending against a
  # table that is already there.
  it "runs on a database that already has the table instead of aborting every later migration" do
    expect(connection.table_exists?(:lulu_print_jobs)).to be(true)

    expect { migration.migrate(:up) }.not_to raise_error
  end

  it "keeps the indexes the earlier run of the migration created" do
    migration.migrate(:up)

    names = connection.indexes(:lulu_print_jobs).map { _1.name.to_s }
    expect(names).to include("index_lulu_print_jobs_on_external_id")
    expect(names).to include("index_lulu_print_jobs_on_purchase_id_and_base_variant_id")
  end
end
