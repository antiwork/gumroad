# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20270103000001_bind_utm_link_unique_index_to_alive_rows").to_s

describe BindUtmLinkUniqueIndexToAliveRows do
  # The example swaps an index and a generated column on a real table, and MySQL commits DDL
  # implicitly, so it cannot run inside the fixture transaction.
  self.use_transactional_tests = false

  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  let(:index_name) { described_class::INDEX }
  let(:columns) { described_class::COLUMNS.map(&:to_s) }
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:key) do
    { seller:, target_resource_type: "product_page", target_resource_id: product.id,
      utm_source: "facebook", utm_medium: "social", utm_campaign: "spring",
      utm_term: "sale", utm_content: "banner" }
  end

  def utm_index
    connection.indexes(:utm_links).find { _1.name.to_s == index_name }
  end

  def index_columns
    utm_index&.columns&.map(&:to_s)
  end

  # The test database is built from the post-migration schema, so each example first goes back
  # to the pre-migration state: the old index and no alive_marker column.
  before do
    connection.remove_index(:utm_links, name: index_name, if_exists: true)
    connection.remove_column(:utm_links, :alive_marker) if connection.column_exists?(:utm_links, :alive_marker)
    connection.add_index(:utm_links, described_class::COLUMNS, name: index_name, unique: true, length: described_class::LENGTH)
  end

  after do
    UtmLink.where(seller_id: seller.id).delete_all if seller&.persisted?
    seller&.destroy
    product&.destroy

    connection.remove_index(:utm_links, name: index_name, if_exists: true)
    unless connection.column_exists?(:utm_links, :alive_marker)
      connection.add_column(:utm_links, :alive_marker, :boolean, as: "(CASE WHEN `deleted_at` IS NULL THEN 1 END)", stored: false)
    end
    connection.add_index(:utm_links, described_class::COLUMNS + [:alive_marker], name: index_name, unique: true, length: described_class::LENGTH)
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

  it "lets a new row reuse the key of a soft-deleted row" do
    migration.migrate(:up)
    build(:utm_link, **key, deleted_at: 1.day.ago, permalink: UtmLink.generate_permalink).save!(validate: false)

    expect { build(:utm_link, **key, permalink: UtmLink.generate_permalink).save!(validate: false) }.not_to raise_error
  end

  it "still refuses two alive rows with the same key" do
    migration.migrate(:up)
    build(:utm_link, **key, permalink: UtmLink.generate_permalink).save!(validate: false)

    expect do
      build(:utm_link, **key, permalink: UtmLink.generate_permalink).save!(validate: false)
    end.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "puts the old index back on the way down" do
    migration.migrate(:up)

    expect { migration.migrate(:down) }.to change { index_columns }.to(columns)

    expect(connection.columns(:utm_links).map(&:name)).not_to include("alive_marker")
  end

  context "in production" do
    before { allow(Rails.env).to receive(:production?).and_return(true) }

    it "leaves the index build to the hand-run pt-osc window instead of doing it on deploy" do
      expect { migration.migrate(:up) }.not_to change { index_columns }
    end

    it "leaves the index alone on the way down" do
      expect { migration.migrate(:down) }.not_to change { index_columns }
    end
  end
end
