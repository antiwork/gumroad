# frozen_string_literal: true

# Moves search from Elasticsearch to OpenSearch while the app keeps writing (gumroad-private#7043).
# FollowJob copies every change from one cluster, the source, to the other, the target. Runs only
# where OPENSEARCH_HOST is set. Remove all of it after the move.
module SearchMigration
  HOSTS = { "elasticsearch" => "ELASTICSEARCH_HOST", "opensearch" => "OPENSEARCH_HOST" }.freeze
  CLIENTS = Concurrent::Map.new
  private_constant :CLIENTS

  class << self
    def enabled?
      ENV["OPENSEARCH_HOST"].present? && Feature.active?(:search_migration)
    end

    # The source and the target. Changes are copied `from` Elasticsearch, and the other way once
    # OpenSearch gets the writes, so that search can go back.
    def clients(from) = [from, *HOSTS.keys.without(from)].map { client(_1) }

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
