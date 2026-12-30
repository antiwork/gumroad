# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270105000008_add_renews_after_duration_to_cart_products").to_s

describe AddRenewsAfterDurationToCartProducts do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  let(:superseded_versions) { %w[20270105000003 20270105000005] }
  let!(:recorded_before) { connection.select_values("SELECT version FROM schema_migrations") & superseded_versions }

  def record_only(versions)
    superseded_versions.each { connection.execute("DELETE FROM schema_migrations WHERE version = #{connection.quote(_1)}") }
    versions.each { connection.execute("INSERT INTO schema_migrations (version) VALUES (#{connection.quote(_1)})") }
  end

  def column = connection.columns(:cart_products).find { _1.name == "renews_after_duration" }

  # DDL is not rolled back with the example, so put back anything the example dropped.
  after do
    connection.add_column(:cart_products, :renews_after_duration, :boolean, default: false, null: false, if_not_exists: true)
    record_only(recorded_before)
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

  it "keeps the column on rollback while either superseded version is recorded" do
    superseded_versions.each do |version|
      record_only([version])

      migration.migrate(:down)

      expect(column).to be_present
    end
  end

  it "removes the column on rollback where neither superseded version was recorded" do
    record_only([])

    migration.migrate(:down)

    expect(column).to be_nil
  end
end
