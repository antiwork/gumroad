# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270105000005_add_product_request_to_affiliate_requests").to_s

describe AddProductRequestToAffiliateRequests do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  # Spelled out rather than read from the migration, so the spec still checks the number the branch's
  # preview database and main's AddProfileLayoutToSellerProfiles both record.
  let(:superseded_version) { "20270105000003" }
  let!(:superseded_version_was_recorded) { superseded_version_recorded? }

  def superseded_version_recorded?
    connection.select_value("SELECT 1 FROM schema_migrations WHERE version = #{connection.quote(superseded_version)}").present?
  end

  def columns
    %i[requester_id product_id affiliate_basis_points].select { connection.column_exists?(:affiliate_requests, _1) }
  end

  def indexed?
    connection.index_exists?(:affiliate_requests, %i[requester_id product_id])
  end

  def drop_columns
    connection.remove_index(:affiliate_requests, %i[requester_id product_id])
    connection.remove_columns(:affiliate_requests, :requester_id, :product_id, :affiliate_basis_points)
  end

  # DDL is not rolled back with the example, so put back anything the example dropped.
  after do
    migration.migrate(:up)
    if superseded_version_was_recorded && !superseded_version_recorded?
      connection.execute("INSERT INTO schema_migrations (version) VALUES (#{connection.quote(superseded_version)})")
    end
  end

  it "adds the columns and the index to a database without them" do
    drop_columns

    migration.migrate(:up)

    expect(columns).to eq(%i[requester_id product_id affiliate_basis_points])
    expect(indexed?).to be(true)
  end

  it "runs without error against a database that ran the superseded version and already has the columns" do
    expect { migration.migrate(:up) }.not_to raise_error

    expect(columns).to eq(%i[requester_id product_id affiliate_basis_points])
    expect(indexed?).to be(true)
  end

  it "keeps the columns on rollback while the superseded version is recorded, whichever migration recorded it" do
    connection.execute("INSERT INTO schema_migrations (version) VALUES (#{connection.quote(superseded_version)})") unless superseded_version_recorded?

    migration.migrate(:down)

    expect(columns).to eq(%i[requester_id product_id affiliate_basis_points])
  end

  it "removes the columns and the index on rollback where the superseded version was never recorded" do
    connection.execute("DELETE FROM schema_migrations WHERE version = #{connection.quote(superseded_version)}")

    migration.migrate(:down)

    expect(columns).to be_empty
    expect(indexed?).to be(false)
  end
end
