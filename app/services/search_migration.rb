# frozen_string_literal: true

# Moves search from Elasticsearch to OpenSearch while the app keeps writing (gumroad-private#7043).
# FollowJob copies every change from one cluster, the source, to the other, the target. Then the
# searches can move, and with WriteSwitch the writes. Remove all of it after the move.
module SearchMigration
  HOSTS = { "elasticsearch" => "ELASTICSEARCH_HOST", "opensearch" => "OPENSEARCH_HOST" }.freeze
  CLIENTS = Concurrent::Map.new
  private_constant :CLIENTS

  class << self
    def enabled?
      ENV["OPENSEARCH_HOST"].present? && Feature.active?(:search_migration)
    end

    # Where searches go. While the feature is on for a percentage of time, that share of them moves.
    def searches_on = Feature.active?(:search_on_opensearch) ? "opensearch" : "elasticsearch"

    # Where writes go, and which cluster is the source. WriteSwitch moves both.
    def writes_on = $redis.get(RedisKey.search_migration_writes_on) || "elasticsearch"
    def copies_from = $redis.get(RedisKey.search_migration_copies_from) || "elasticsearch"

    def writes_on=(cluster)
      $redis.set(RedisKey.search_migration_writes_on, cluster)
    end

    def copies_from=(cluster)
      $redis.set(RedisKey.search_migration_copies_from, cluster)
    end

    # The source and the target.
    def clients(from) = [from, other(from)].map { client(_1) }

    def other(cluster) = HOSTS.keys.without(cluster).sole

    # Not EsClient: no page waits for these requests, so they get more time, and EsClient would
    # log the documents in development.
    def client(cluster)
      CLIENTS.compute_if_absent(cluster) do
        Elasticsearch::Client.new(
          host: ENV.fetch(HOSTS.fetch(cluster)),
          retry_on_failure: 3,
          transport_options: { request: { timeout: 60 } },
          compression: true
        )
      end
    end

    # Aliases in production, where page views have an index for each month.
    def index_names
      [Link, Purchase, Installment, AudienceMember, ConfirmedFollowerEvent, ProductPageView, CheckoutPageView].map(&:index_name)
    end
  end
end
