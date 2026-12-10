# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270101000002_create_lifecycle_email_deliveries").to_s

describe CreateLifecycleEmailDeliveries do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }

  # schema.rb already carries the table, which is the state a test database is loaded into, and it is
  # also the state this migration meets on staging: that database applied the migration as
  # 20261231000003 before it was renumbered to 20270101000002, so the renumbered version reads as
  # pending against a table that is already there.
  it "runs on a database that already has the table instead of aborting every later migration" do
    expect(connection.table_exists?(:lifecycle_email_deliveries)).to be(true)

    expect { migration.migrate(:up) }.not_to raise_error
  end

  it "keeps the indexes the earlier run of the migration created" do
    migration.migrate(:up)

    names = connection.indexes(:lifecycle_email_deliveries).map { _1.name.to_s }
    expect(names).to include("index_lifecycle_email_deliveries_on_user_kind_day")
    expect(names).to include("index_lifecycle_email_deliveries_on_user_kind_created")
  end
end
