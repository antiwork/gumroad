# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270105000005_add_renews_after_duration_to_cart_products").to_s

describe AddRenewsAfterDurationToCartProducts do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  # Spelled out rather than read from the migration, so the spec still checks the number the branch's
  # preview database and main's AddProfileLayoutToSellerProfiles both record.
  let(:superseded_version) { "20270105000003" }
  let!(:superseded_version_was_recorded) { superseded_version_recorded? }

  def superseded_version_recorded?
    connection.select_value("SELECT 1 FROM schema_migrations WHERE version = #{connection.quote(superseded_version)}").present?
  end

  def record_superseded_version
    connection.execute("INSERT INTO schema_migrations (version) VALUES (#{connection.quote(superseded_version)})") unless superseded_version_recorded?
  end

  def column = connection.columns(:cart_products).find { _1.name == "renews_after_duration" }

  # DDL is not rolled back with the example, so put back anything the example dropped.
  after do
    connection.add_column(:cart_products, :renews_after_duration, :boolean, default: false, null: false, if_not_exists: true)
    record_superseded_version if superseded_version_was_recorded
  end

  it "adds the column to a database without it" do
    connection.remove_column(:cart_products, :renews_after_duration)

    migration.migrate(:up)

    expect(column).to have_attributes(sql_type: "tinyint(1)", default: "0", null: false)
  end

  it "runs without error against a database that ran the superseded version and already has the column" do
    expect { migration.migrate(:up) }.not_to raise_error

    expect(column).to be_present
  end

  it "keeps the column on rollback while the superseded version is recorded, whichever migration recorded it" do
    record_superseded_version

    migration.migrate(:down)

    expect(column).to be_present
  end

  it "removes the column on rollback where the superseded version was never recorded" do
    connection.execute("DELETE FROM schema_migrations WHERE version = #{connection.quote(superseded_version)}")

    migration.migrate(:down)

    expect(column).to be_nil
  end
end
