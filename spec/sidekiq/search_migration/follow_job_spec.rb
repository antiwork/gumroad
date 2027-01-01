# frozen_string_literal: true

require "spec_helper"

describe SearchMigration::FollowJob do
  include_context "with two search clusters"

  before do
    index_audience_member(1, email: "first@example.com")
    EsClient.index(index: ConfirmedFollowerEvent.index_name, id: "a", body: { follower_id: 1, timestamp: "2026-12-01T10:00:00Z" })
  end

  def handed_over
    SearchMigration::CopyShardJob.jobs.map { _1["args"].first(3) }
  end

  it "makes the missing indices and copies what changed" do
    follow

    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
    expect(documents_in(target, ConfirmedFollowerEvent).keys).to eq(["a"])
  end

  it "does nothing when the feature is off" do
    Feature.deactivate(:search_migration)

    described_class.new.perform

    expect(target.indices.exists?(index: AudienceMember.index_name)).to be(false)
  end

  it "hands shards that are far behind to CopyShardJob, only as many as allowed" do
    stub_const("#{described_class}::FAR_BEHIND", 0)
    $redis.set(RedisKey.search_migration_parallel_copies, 1)

    follow(passes: 2)
    expect(handed_over).to eq([["elasticsearch", AudienceMember.index_name, 0]])
    SearchMigration::CopyShardJob.drain
    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
    expect(documents_in(target, ConfirmedFollowerEvent)).to be_empty

    follow
    expect(handed_over).to eq([["elasticsearch", ConfirmedFollowerEvent.index_name, 0]])
  end

  it "copies nothing more once its worker stops, and the next run goes on" do
    SearchMigration::Indices.sync("elasticsearch")
    stopped = described_class.new
    # The worker stops after the loop has started.
    allow(stopped).to receive(:interrupted?).and_return(false, true)
    expect(stopped).to receive(:sleep).once

    stopped.perform
    expect(documents_in(target, AudienceMember)).to be_empty

    follow
    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
  end

  it "reports a shard that fails once and copies the others" do
    SearchMigration::Indices.sync("elasticsearch")
    target.indices.put_settings(index: AudienceMember.index_name, body: { index: { blocks: { write: true } } })
    expect(ErrorNotifier).to receive(:notify).with(SearchMigration::ShardCopy::DocumentsRefused, index: AudienceMember.index_name, shard: 0).once

    follow(passes: 2)

    expect(documents_in(target, ConfirmedFollowerEvent).keys).to eq(["a"])
  end
end
