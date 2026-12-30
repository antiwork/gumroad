# frozen_string_literal: true

require "spec_helper"

describe SearchMigration::ShardCopy do
  include_context "with two search clusters"

  def pending(from = "elasticsearch")
    described_class.pending(from, SearchMigration::Indices.sync(from))
  end

  def copy_all(...)
    pending(...).each { _1.copy(deadline: 1.minute.from_now) }
  end

  it "copies documents with their versions, then only what changed" do
    index_audience_member(1, email: "first@example.com", purchases: [{ id: 1, price_cents: 100 }, { id: 2, price_cents: 200 }])
    index_audience_member(2, email: "second@example.com")
    copy_all
    expect(documents_in(target, AudienceMember)).to eq(
      "1" => [1, { "seller_id" => 1, "email" => "first@example.com", "purchases" => [{ "id" => 1, "price_cents" => 100 }, { "id" => 2, "price_cents" => 200 }] }],
      "2" => [1, { "seller_id" => 1, "email" => "second@example.com" }],
    )
    expect(pending).to be_empty

    index_audience_member(3, email: "third@example.com")
    EsClient.update(index: AudienceMember.index_name, id: 1, body: { doc: { customer: true } })
    EsClient.indices.refresh(index: AudienceMember.index_name)
    EsClient.update_by_query(
      index: AudienceMember.index_name,
      body: { query: { term: { email: "second@example.com" } }, script: { source: "ctx._source.follower = true" } }
    )
    expect(pending.map { [_1.index, _1.behind] }).to eq([[AudienceMember.index_name, 3]])

    copy_all
    expect(documents_in(target, AudienceMember).transform_values(&:first)).to eq("1" => 2, "2" => 2, "3" => 1)
    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
  end

  it "copies in batches when there are gaps between the changes" do
    stub_const("#{described_class}::BATCH_SIZE", 2)
    stub_const("#{described_class}::MAX_BULK_BYTES", 150)
    9.times { index_audience_member(1, email: "often@example.com") }
    5.times { index_audience_member(_1 + 2, email: "#{_1}@example.com") }

    copy_all

    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
    expect(documents_in(target, AudienceMember).size).to eq(6)
  end

  it "keeps a later version that the target already has" do
    index_audience_member(1, email: "old@example.com")
    SearchMigration::Indices.sync("elasticsearch")
    target.index(index: AudienceMember.index_name, id: 1, version: 5, version_type: "external", body: { email: "new@example.com" })

    copy_all

    expect(documents_in(target, AudienceMember)).to eq("1" => [5, { "email" => "new@example.com" }])
    expect(pending).to be_empty
  end

  it "starts over when the target index was deleted and made again" do
    index_audience_member(1, email: "first@example.com")
    copy_all
    target.indices.delete(index: AudienceMember.index_name)

    copy_all

    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
  end

  it "copies the other way" do
    index_audience_member(1, email: "first@example.com")
    copy_all
    target.update(index: AudienceMember.index_name, id: 1, body: { doc: { customer: true } })

    copy_all("opensearch")

    expect(documents_in(source, AudienceMember)).to eq("1" => [2, { "seller_id" => 1, "email" => "first@example.com", "customer" => true }])
  end

  it "stops at a document the target refuses, without its content in the error" do
    uuids = SearchMigration::Indices.sync("elasticsearch")
    source.indices.put_mapping(index: AudienceMember.index_name, body: { properties: { new_field: { type: "keyword" } } })
    index_audience_member(1, email: "secret@example.com", new_field: "secret")

    expect { described_class.pending("elasticsearch", uuids).each { _1.copy(deadline: 1.minute.from_now) } }.to raise_error(described_class::DocumentsRefused) { |error|
      expect(error.message).to include("1 documents of #{AudienceMember.index_name}", "strict_dynamic_mapping_exception")
      expect(error.message).not_to include("secret")
    }
    copy_all
    expect(documents_in(target, AudienceMember).keys).to eq(["1"])
  end

  it "stops when the feature is turned off" do
    index_audience_member(1, email: "first@example.com")
    shards = pending
    Feature.deactivate(:search_migration)

    shards.each { _1.copy(deadline: 1.minute.from_now) }

    expect(documents_in(target, AudienceMember)).to be_empty
  end
end
