# frozen_string_literal: true

# Checks the copy, from the console: counts the documents of each index on both clusters, and
# compares up to 1,000 documents of each shard from a random place. Documents that changed in the
# last few seconds may differ.
class SearchMigration::Compare
  WINDOW = 100_000
  COUNT = "_shards.failed,indices.*.primaries.docs.count"

  class << self
    # { "purchases_v3" => { source: 100, target: 99, different: ["the id of a document"] } }
    def call(from = SearchMigration.copies_from)
      shards = SearchMigration::ShardCopy.all(from, SearchMigration::Indices.sync(from)).group_by(&:index)
      target = SearchMigration.clients(from).last
      counts(from).to_h do |index, count|
        [index, { **count, different: shards.fetch(index).flat_map { different(_1, target) } }]
      end
    end

    # { "purchases_v3" => { source: 100, target: 99 } }, nested documents included.
    def counts(from)
      source, target = [from, SearchMigration.other(from)].map { count(_1) }
      source.to_h { |index, count| [index, { source: count, target: target[index] }] }
    end

    private
      def count(cluster)
        SearchMigration::ShardCopy.request(cluster, "POST", SearchMigration.index_names, "_refresh")
        stats = SearchMigration::ShardCopy.request(cluster, "GET", SearchMigration.index_names, "_stats/docs", filter_path: COUNT)
        stats["indices"].transform_values { _1.dig("primaries", "docs", "count") }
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
