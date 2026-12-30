# frozen_string_literal: true

require "spec_helper"

describe SearchMigration::WriteSwitch do
  include_context "with two search clusters"

  let(:switch) { described_class.new(to: "opensearch") }
  let(:forbidden) { Elasticsearch::Transport::Transport::Errors::Forbidden }

  before do
    index_audience_member(1, email: "first@example.com")
    Feature.activate(:search_on_opensearch)
    allow(switch).to receive(:sleep)
  end

  it "moves the writes, then copies them, and nothing older, the other way" do
    switch.call
    expect(SearchMigration::ShardCopy.pending("opensearch", SearchMigration::Indices.sync("opensearch"))).to be_empty
    index_audience_member(2, email: "second@example.com")
    EsClient.update(index: AudienceMember.index_name, id: 1, body: { doc: { customer: true } })
    expect(documents_in(source, AudienceMember)).to eq("1" => [1, { "seller_id" => 1, "email" => "first@example.com" }])

    follow

    expect(documents_in(target, AudienceMember).transform_values(&:first)).to eq("1" => 2, "2" => 1)
    expect(documents_in(source, AudienceMember)).to eq(documents_in(target, AudienceMember))
  end

  it "goes back with the changes made since, and copies them the first way again" do
    switch.call
    index_audience_member(2, email: "second@example.com")
    Feature.deactivate(:search_on_opensearch)
    way_back = described_class.new(to: "elasticsearch")
    allow(way_back).to receive(:sleep)

    way_back.call
    index_audience_member(3, email: "third@example.com")

    expect(documents_in(source, AudienceMember).keys).to contain_exactly("1", "2", "3")
    expect(documents_in(target, AudienceMember).keys).to contain_exactly("1", "2")
    follow
    expect(documents_in(target, AudienceMember)).to eq(documents_in(source, AudienceMember))
  end

  it "refuses writes on the old cluster from before its last copy until none can come late" do
    write = -> { source.index(index: AudienceMember.index_name, id: 2, body: { seller_id: 1, email: "second@example.com" }) }
    checks = 0
    check_refused = lambda do
      # Not the plain write block, which AWS lifts by itself.
      expect(&write).to raise_error(forbidden, /index read-only \(api\)/)
      checks += 1
    end
    allow(SearchMigration).to receive(:writes_on=).and_wrap_original do |original, cluster|
      check_refused.call
      original.call(cluster)
    end
    allow(switch).to receive(:sleep).with(described_class::LATE_WRITES) { check_refused.call }

    switch.call

    expect(checks).to eq(2)
    expect(&write).not_to raise_error
  end

  it "leaves the writes where they are when the last changes can't be copied" do
    SearchMigration::Indices.sync("elasticsearch")
    target.indices.put_settings(index: AudienceMember.index_name, body: { index: { blocks: { write: true } } })

    expect { switch.call }.to raise_error(SearchMigration::ShardCopy::DocumentsRefused)

    index_audience_member(2, email: "second@example.com")
    expect(documents_in(source, AudienceMember).keys).to contain_exactly("1", "2")
  end

  it "waits for the last deletes, which RepeatDeleteJob repeats" do
    follow
    EsClient.delete_by_query(index: AudienceMember.index_name, body: { query: { term: { email: "first@example.com" } } })
    allow(switch).to receive(:sleep) { SearchMigration::RepeatDeleteJob.perform_one if SearchMigration.writes_on == "elasticsearch" }

    switch.call

    expect(documents_in(target, AudienceMember)).to be_empty
  end

  it "leaves the writes where they are when the other cluster has more documents" do
    follow
    target.index(index: AudienceMember.index_name, id: 2, body: { seller_id: 1 })
    stub_const("#{described_class}::COPY_FOR", 0.seconds)

    expect { switch.call }.to raise_error(described_class::NotReady, /number of documents/)

    index_audience_member(3, email: "third@example.com")
    expect(documents_in(source, AudienceMember).keys).to contain_exactly("1", "3")
  end

  it "doesn't start while searches still use the old cluster or the copy is far behind" do
    expect(SearchMigration.client("elasticsearch").indices).not_to receive(:add_block)

    Flipper.disable(:search_on_opensearch)
    Flipper.enable_percentage_of_time(:search_on_opensearch, 99)
    expect { switch.call }.to raise_error(described_class::NotReady, /searches/)

    Feature.activate(:search_on_opensearch)
    stub_const("#{described_class}::MAX_BEHIND", 0)
    expect { switch.call }.to raise_error(described_class::NotReady, /changes to copy/)

    Feature.deactivate(:search_migration)
    expect { switch.call }.to raise_error(described_class::NotReady, /feature is off/)
  end

  it "leaves the writes where they are when a slow one keeps the old cluster from confirming that it refuses them" do
    slow_write = nil
    allow(source.indices).to receive(:add_block).and_wrap_original do |add_block, arguments|
      slow_write ||= start_slow_write(id: 1, milliseconds: 3_000)
      add_block.call(arguments.merge(timeout: "500ms"))
    end

    expect { switch.call }.to raise_error(described_class::NotReady, /refuses writes/)

    expect(slow_write.value["errors"]).to be(false)
    index_audience_member(2, email: "second@example.com")
    expect(documents_in(source, AudienceMember).keys).to contain_exactly("1", "2")
  end

  it "finishes a switch that was cut off while the old cluster refused writes" do
    source.indices.add_block(index: SearchMigration.index_names, block: "read_only", ignore_unavailable: true)

    switch.call

    expect(SearchMigration.writes_on).to eq("opensearch")
    expect(documents_in(target, AudienceMember).keys).to eq(["1"])
    expect { source.index(index: AudienceMember.index_name, id: 2, body: { seller_id: 1 }) }.not_to raise_error
  end

  it "finishes a switch that was cut off after the writes moved" do
    allow(switch).to receive(:sleep).and_raise(Interrupt)
    expect { switch.call }.to raise_error(Interrupt)
    allow(switch).to receive(:sleep)

    switch.call

    expect(SearchMigration.copies_from).to eq("opensearch")
    expect { source.index(index: AudienceMember.index_name, id: 2, body: { seller_id: 1 }) }.not_to raise_error
  end

  # Returns when the write is under way.
  def start_slow_write(id:, milliseconds:)
    script = <<~PAINLESS
      boolean before(long end) {
        for (int i = 0; i < 10000; i++) { if (System.currentTimeMillis() >= end) { return false } }
        return true
      }
      long end = System.currentTimeMillis() + params.milliseconds;
      while (before(end)) {}
    PAINLESS
    body = [{ update: { _id: id } }, { script: { source: script, params: { milliseconds: } } }]
    write = Thread.new { EsClient.bulk(index: AudienceMember.index_name, body:) }
    sleep 0.05 while write.alive? && source.tasks.list(actions: "indices:data/write/bulk[s][p]")["nodes"].empty?
    write
  end
end
