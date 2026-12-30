# frozen_string_literal: true

# For specs that copy from one search engine to the other. They need ELASTICSEARCH_HOST on
# Elasticsearch and OPENSEARCH_HOST on OpenSearch, as in CI's Test Search on OpenSearch.
RSpec.shared_context "with two search clusters" do
  let(:source) { SearchMigration.client("elasticsearch") }
  let(:target) { SearchMigration.client("opensearch") }

  before do
    skip "OPENSEARCH_HOST is not set" if ENV["OPENSEARCH_HOST"].blank?

    Feature.activate(:search_migration)
    target.indices.delete(index: "*-test")
    recreate_model_index(AudienceMember)
    recreate_model_index(ConfirmedFollowerEvent)
  end

  # The next run prepares its indices with EsClient before it clears Redis.
  after { $redis.del(RedisKey.search_migration_writes_on) }

  def index_audience_member(id, email:, **fields)
    EsClient.index(index: AudienceMember.index_name, id:, body: { seller_id: 1, email:, **fields })
  end

  # Runs FollowJob for that many passes: turning the feature off ends it.
  def follow(passes: 1)
    job = SearchMigration::FollowJob.new
    allow(job).to receive(:sleep) { Feature.deactivate(:search_migration) if (passes -= 1).zero? }
    job.perform
    Feature.activate(:search_migration)
  end

  # { id => [version, content] }
  def documents_in(cluster, model)
    cluster.indices.refresh(index: model.index_name)
    cluster.search(index: model.index_name, body: { version: true, size: 100 })["hits"]["hits"].to_h do |hit|
      [hit["_id"], hit.values_at("_version", "_source")]
    end
  end
end
