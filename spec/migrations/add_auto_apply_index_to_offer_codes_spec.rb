# frozen_string_literal: true

require "spec_helper"
require Rails.root.join("db/migrate/20261228000002_add_auto_apply_index_to_offer_codes").to_s

describe AddAutoApplyIndexToOfferCodes do
  subject(:migration) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }
  let(:columns) { %w[user_id auto_apply deleted_at] }

  def auto_apply_index
    connection.indexes(:offer_codes).find { _1.name.to_s == described_class::INDEX }
  end

  # schema.rb already carries the index, so the state a test DB is loaded into is the post-migration
  # one. Drop it for the example and put it back after, so the examples exercise the migration
  # against the state it actually runs against in production.
  before { connection.remove_index(:offer_codes, name: described_class::INDEX, if_exists: true) }
  after { connection.add_index(:offer_codes, columns, name: described_class::INDEX, if_not_exists: true) }

  it "adds the composite index the card preload filters on" do
    expect { migration.migrate(:up) }.to change { auto_apply_index }.from(nil)

    expect(auto_apply_index.columns.map(&:to_s)).to eq(columns)
  end

  it "removes the index on the way down" do
    connection.add_index(:offer_codes, columns, name: described_class::INDEX)

    expect { migration.migrate(:down) }.to change { auto_apply_index }.to(nil)
  end

  it "leaves an index that is already there alone instead of colliding on the duplicate name" do
    connection.add_index(:offer_codes, columns, name: described_class::INDEX)

    expect { migration.migrate(:up) }.not_to raise_error

    expect(auto_apply_index.columns.map(&:to_s)).to eq(columns)
  end

  context "in production" do
    before { allow(Rails.env).to receive(:production?).and_return(true) }

    it "leaves the index to the manual build instead of running it on deploy" do
      expect { migration.migrate(:up) }.not_to change { auto_apply_index }.from(nil)
    end

    it "leaves an existing index in place on the way down" do
      connection.add_index(:offer_codes, columns, name: described_class::INDEX)

      migration.migrate(:down)

      expect(auto_apply_index).to be_present
    end
  end
end
