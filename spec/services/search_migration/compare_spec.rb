# frozen_string_literal: true

require "spec_helper"

describe SearchMigration::Compare do
  include_context "with two search clusters"

  it "counts the documents on both clusters, nested ones too, and finds the ones that differ" do
    uuids = SearchMigration::Indices.sync("elasticsearch")
    3.times { index_audience_member(_1, email: "#{_1}@example.com", purchases: [{ id: _1 }]) }
    SearchMigration::ShardCopy.pending("elasticsearch", uuids).each { _1.copy(deadline: 1.minute.from_now) }
    [source, target].each { _1.indices.refresh(index: AudienceMember.index_name) }
    allow(described_class).to receive(:rand).and_return(-1)

    expect(described_class.call[AudienceMember.index_name]).to eq(source: 6, target: 6, different: [])

    target.delete(index: AudienceMember.index_name, id: 0, refresh: true)
    target.index(index: AudienceMember.index_name, id: 1, version: 1, version_type: "external_gte", refresh: true, body: { email: "wrong@example.com" })
    expect(described_class.call[AudienceMember.index_name]).to eq(source: 6, target: 3, different: ["0", "1"])
  end
end
