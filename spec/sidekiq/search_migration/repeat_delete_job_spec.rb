# frozen_string_literal: true

require "spec_helper"

describe SearchMigration::RepeatDeleteJob do
  include_context "with two search clusters"

  before do
    2.times { index_audience_member(_1, email: "#{_1}@example.com") }
    follow
  end

  it "repeats the delete of a document, at once and again later" do
    EsClient.delete(index: AudienceMember.index_name, id: 0)

    expect(described_class.jobs.map { _1["at"].present? }).to eq([false, true])
    described_class.drain
    expect(documents_in(target, AudienceMember).keys).to eq(["1"])
  end

  it "repeats a delete by query" do
    EsClient.delete_by_query(index: AudienceMember.index_name, conflicts: "proceed", body: { query: { term: { email: "1@example.com" } } })

    described_class.drain
    expect(documents_in(target, AudienceMember).keys).to eq(["0"])
  end

  it "keeps a document that the source still has" do
    described_class.new.perform("elasticsearch", "DELETE", "#{AudienceMember.index_name}/_doc/0", nil)

    expect(documents_in(target, AudienceMember).keys).to contain_exactly("0", "1")
  end

  it "keeps a document that was added after a delete by query, a page at a time" do
    stub_const("#{described_class}::PAGE_SIZE", 1)
    EsClient.delete_by_query(index: AudienceMember.index_name, body: { query: { term: { seller_id: 1 } } })
    index_audience_member(2, email: "2@example.com")
    follow

    described_class.perform_one
    expect(documents_in(target, AudienceMember).keys).to eq(["2"])
  end

  it "keeps a document that was added on the target after the writes moved there" do
    EsClient.delete_by_query(index: AudienceMember.index_name, body: { query: { term: { seller_id: 1 } } })
    described_class.perform_one
    allow(target).to receive(:search).and_wrap_original do |search, **arguments|
      SearchMigration.writes_on = "opensearch"
      index_audience_member(2, email: "2@example.com")
      target.indices.refresh(index: AudienceMember.index_name)
      search.call(**arguments)
    end

    described_class.perform_one

    expect(target.exists?(index: AudienceMember.index_name, id: 2)).to be(true)
  end

  it "deletes nothing when the source can't say which documents it has" do
    source.indices.delete(index: AudienceMember.index_name)

    expect { delete_all_by_query }.to raise_error(KeyError)
    expect(documents_in(target, AudienceMember).keys).to contain_exactly("0", "1")
  end

  it "ignores a document or an index that the target doesn't have" do
    EsClient.delete(index: AudienceMember.index_name, id: 0)
    described_class.drain
    target.indices.delete(index: AudienceMember.index_name)

    expect { described_class.new.perform("elasticsearch", "DELETE", "#{AudienceMember.index_name}/_doc/0", nil) }.not_to raise_error
    expect { delete_all_by_query }.not_to raise_error
  end

  it "leaves other requests alone" do
    EsClient.update(index: AudienceMember.index_name, id: 0, body: { doc: { customer: true } })
    scroll_id = EsClient.search(index: AudienceMember.index_name, scroll: "1m")["_scroll_id"]
    EsClient.clear_scroll(scroll_id:)
    recreate_model_index(AudienceMember)

    expect(described_class.jobs).to be_empty
  end

  def delete_all_by_query
    described_class.new.perform("elasticsearch", "POST", "#{AudienceMember.index_name}/_delete_by_query", { "query" => { "match_all" => {} } })
  end
end
