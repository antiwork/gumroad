# frozen_string_literal: true

require "spec_helper"

describe "SearchMigrationClient" do
  include_context "with two search clusters"

  let(:index) { AudienceMember.index_name }

  # The same document, with the name of its cluster in the email.
  before do
    SearchMigration::Indices.sync("elasticsearch")
    { "elasticsearch" => source, "opensearch" => target }.each do |cluster, client|
      client.index(index:, id: 1, refresh: true, body: { seller_id: 1, email: "#{cluster}@example.com" })
    end
  end

  def clusters_of(response)
    response["hits"]["hits"].map { _1["_source"]["email"].split("@").first }
  end

  it "searches and counts where the feature says" do
    target.index(index:, id: 2, refresh: true, body: { seller_id: 1, email: "opensearch@example.com" })
    expect(clusters_of(EsClient.search(index:))).to eq(["elasticsearch"])
    expect(EsClient.count(index:)["count"]).to eq(1)

    Feature.activate(:search_on_opensearch)
    expect(clusters_of(EsClient.search(index:))).to eq(["opensearch", "opensearch"])
    expect(AudienceMember.search(query: { term: { seller_id: 1 } }).results.map(&:email).uniq).to eq(["opensearch@example.com"])
    expect(EsClient.count(index:)["count"]).to eq(2)
  end

  it "writes, and scrolls, where writes go" do
    Feature.activate(:search_on_opensearch)
    EsClient.update(index:, id: 1, body: { doc: { customer: true } })
    expect(documents_in(source, AudienceMember)["1"].last).to include("customer" => true)

    Feature.deactivate(:search_on_opensearch)
    SearchMigration.writes_on = "opensearch"
    EsClient.update(index:, id: 1, body: { doc: { follower: true } })
    EsClient.index(index:, id: 2, refresh: true, body: { seller_id: 1, email: "opensearch@example.com" })
    expect(documents_in(target, AudienceMember)["1"].last).to include("follower" => true)
    expect(documents_in(source, AudienceMember)["1"].last).not_to include("follower")

    page = EsClient.search(index:, scroll: "1m", size: 1)
    next_page = EsClient.scroll(scroll: "1m", body: { scroll_id: page["_scroll_id"] })
    expect(clusters_of(page) + clusters_of(next_page)).to eq(["opensearch", "opensearch"])
    expect(EsClient.clear_scroll(scroll_id: page["_scroll_id"])["num_freed"]).to eq(1)
  end

  it "repeats a delete on the cluster that doesn't have the writes" do
    SearchMigration.writes_on = "opensearch"

    EsClient.delete(index:, id: 1)
    expect(documents_in(target, AudienceMember)).to be_empty
    expect(documents_in(source, AudienceMember).keys).to eq(["1"])

    SearchMigration::RepeatDeleteJob.drain
    expect(documents_in(source, AudienceMember)).to be_empty
  end

  it "gives the searches of a page the same limits on both clusters" do
    [EsClient, EsClient.opensearch].each do |client|
      expect(client.transport.singleton_class).to include(WebSearchLimits::Transport)
      expect(client.transport.connections.first.connection.builder.handlers).to include(WebSearchLimits::Middleware)
    end
  end
end
