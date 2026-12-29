# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270105000009_add_product_request_to_affiliate_requests").to_s

describe AddProductRequestToAffiliateRequests do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  # Spelled out rather than read from the migration, so the spec still checks the numbers this branch's
  # preview database records.
  let(:superseded_versions) { %w[20270105000003 20270105000005 20270105000006] }
  let!(:recorded_before) { connection.select_values("SELECT version FROM schema_migrations") & superseded_versions }

  def record_only(versions)
    superseded_versions.each { connection.execute("DELETE FROM schema_migrations WHERE version = #{connection.quote(_1)}") }
    versions.each { connection.execute("INSERT INTO schema_migrations (version) VALUES (#{connection.quote(_1)})") }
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

  # DDL is not rolled back with the example, and it commits what came before it, so put both back.
  after do
    migration.migrate(:up)
    record_only(recorded_before)
  end

  it "adds the columns and the index to a database without them" do
    drop_columns

    migration.migrate(:up)

    expect(columns).to eq(%i[requester_id product_id affiliate_basis_points])
    expect(indexed?).to be(true)
  end

  it "runs without error against a database that ran a superseded version and already has the columns" do
    expect { migration.migrate(:up) }.not_to raise_error

    expect(columns).to eq(%i[requester_id product_id affiliate_basis_points])
    expect(indexed?).to be(true)
  end

  it "keeps the columns on rollback while any superseded version is recorded, whichever migration recorded it" do
    superseded_versions.each do |version|
      record_only([version])

      migration.migrate(:down)

      expect(columns).to eq(%i[requester_id product_id affiliate_basis_points])
    end
  end

  it "removes the columns and the index on rollback where no superseded version was recorded" do
    record_only([])

    migration.migrate(:down)

    expect(columns).to be_empty
    expect(indexed?).to be(false)
  end
end
