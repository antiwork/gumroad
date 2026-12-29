# frozen_string_literal: true

# Checks the copy, from the console: counts the documents of each index on both clusters, and
# compares up to 1,000 documents of each shard from a random place. Documents that changed in the
# last few seconds may differ.
class SearchMigration::Compare
  WINDOW = 100_000

  class << self
    # { "purchases_v3" => { source: 100, target: 99, different: ["the id of a document"] } }
    def call(from = "elasticsearch")
      clients = SearchMigration.clients(from)
      SearchMigration::ShardCopy.all(from, SearchMigration::Indices.sync(from)).group_by(&:index).to_h do |index, shards|
        source, target = clients.map { count(_1, index) }
        [index, { source:, target:, different: shards.flat_map { different(_1, clients.last) } }]
      end
    end

    private
      def count(cluster, index)
        response = cluster.count(index:)
        raise SearchMigration::ShardCopy::ShardsFailed, "_count: #{response["_shards"]}" if response["_shards"]["failed"].positive?
        response["count"]
      end

      def different(shard, target)
        from = rand(-1..shard.last_change)
        documents = shard.documents(from, from + WINDOW)
        return [] if documents.empty?

        copies = target.mget(index: shard.index, body: { ids: documents.pluck("_id") })["docs"]
        documents.zip(copies).filter_map do |document, copy|
          document["_id"] if document.values_at("_version", "_source") != copy.values_at("_version", "_source")
        end
      end
  end
end
