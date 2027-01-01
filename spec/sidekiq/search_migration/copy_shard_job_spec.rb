# frozen_string_literal: true

require "spec_helper"

describe SearchMigration::CopyShardJob do
  include_context "with two search clusters"

  it "ends after the current batch when its worker stops, and the next run goes on from there" do
    stub_const("SearchMigration::ShardCopy::BATCH_SIZE", 1)
    3.times { index_audience_member(_1, email: "buyer#{_1}@example.com") }
    uuids = SearchMigration::Indices.sync("elasticsearch")
    args = lambda do
      shard = SearchMigration::ShardCopy.pending("elasticsearch", uuids).find { _1.index == AudienceMember.index_name }
      ["elasticsearch", *shard.key, shard.uuids, shard.last_change]
    end

    stopped = described_class.new
    allow(stopped).to receive(:interrupted?).and_return(false, true)
    stopped.perform(*args.call)
    expect(documents_in(target, AudienceMember).keys).to eq(["0"])

    described_class.new.perform(*args.call)
    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
  end
end
