# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270103000001_bind_utm_link_unique_index_to_alive_rows").to_s

describe BindUtmLinkUniqueIndexToAliveRows do
  # MySQL commits the fixture transaction on ALTER TABLE.
  self.use_transactional_tests = false

  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  let(:index_name) { described_class::INDEX }
  let(:columns) { described_class::COLUMNS.map(&:to_s) }
  let(:key) do
    { seller_id: 1, title: "Sale", target_resource_type: "product_page", target_resource_id: 1,
      utm_source: "facebook", utm_medium: "social", utm_campaign: "spring",
      utm_term: "sale", utm_content: "banner" }
  end

  def utm_index
    connection.indexes(:utm_links).find { _1.name.to_s == index_name }
  end

  def index_columns
    utm_index&.columns&.map(&:to_s)
  end

  def insert_link(deleted_at: nil)
    UtmLink.insert!(key.merge(deleted_at:, permalink: UtmLink.generate_permalink))
  end

  # MySQL resolves the temporary table first on this connection. Other examples keep their data and indexes.
  before do
    definition = connection.select_rows("SHOW CREATE TABLE utm_links").first.last
    connection.execute(definition.sub("CREATE TABLE", "CREATE TEMPORARY TABLE"))
    connection.remove_index(:utm_links, name: index_name, if_exists: true)
    connection.remove_column(:utm_links, :alive_marker) if connection.column_exists?(:utm_links, :alive_marker)
    connection.add_index(:utm_links, described_class::COLUMNS, name: index_name, unique: true, length: described_class::LENGTH)
  end

  after do
    connection.execute("DROP TEMPORARY TABLE IF EXISTS utm_links")
  end

  it "adds the generated alive marker to the unique index so deleted rows release their key" do
    expect { migration.migrate(:up) }.to change { index_columns }.to(columns + ["alive_marker"])

    expect(utm_index.unique).to be(true)
  end

  it "does it with a virtual column, so it is computed on read and needs no backfill" do
    migration.migrate(:up)

    create_sql = connection.select_rows("SHOW CREATE TABLE utm_links").first.last.to_s

    expect(create_sql).to include("`alive_marker`")
    expect(create_sql).to match(/GENERATED ALWAYS AS .*deleted_at.* null.*VIRTUAL/)
  end

  it "releases a key that a deleted row held before migration" do
    insert_link(deleted_at: 1.day.ago)
    expect { insert_link }.to raise_error(ActiveRecord::RecordNotUnique)

    migration.migrate(:up)

    expect { insert_link }.to change { UtmLink.where(key).count }.from(1).to(2)
  end

  it "still refuses two alive rows with the same key" do
    migration.migrate(:up)
    insert_link

    expect { insert_link }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "puts the old index back on the way down" do
    migration.migrate(:up)

    expect { migration.migrate(:down) }.to change { index_columns }.to(columns)

    expect(connection.columns(:utm_links).map(&:name)).not_to include("alive_marker")
  end

  it "keeps the new unique index if a reused key prevents rollback" do
    migration.migrate(:up)
    insert_link(deleted_at: 1.day.ago)
    insert_link

    expect { migration.migrate(:down) }.to raise_error(ActiveRecord::RecordNotUnique)

    expect(index_columns).to eq(columns + ["alive_marker"])
    expect(utm_index.unique).to be(true)
    expect(UtmLink.where(key).count).to eq(2)
  end

  context "in production" do
    it "leaves the index build to the separate production migration" do
      allow(Rails.env).to receive(:production?).and_return(true)

      expect { migration.migrate(:up) }.not_to change { index_columns }
    end

    it "keeps the new index on rollback" do
      migration.migrate(:up)
      allow(Rails.env).to receive(:production?).and_return(true)

      expect { migration.migrate(:down) }.not_to change { index_columns }
    end
  end
end
