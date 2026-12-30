# frozen_string_literal: true

require Rails.root.join("lib", "web_search_limits").to_s

build_search_client = ->(host) do
  client = Elasticsearch::Client.new(
    host:,
    retry_on_failure: 5,
    # The Elasticsearch cluster can pause for several seconds during garbage
    # collection. A 5 second timeout expired inside those pauses, and each retry
    # hit the same paused cluster and failed again. 15 seconds lets a request
    # ride out a pause instead of failing. Page loads get less: see WebSearchLimits.
    transport_options: { request: { timeout: 15 } },
    # Responses only: elasticsearch-transport 7.11 doesn't gzip request bodies (newer clients do).
    compression: true,
    log: true
  ) { |faraday| faraday.use WebSearchLimits::Middleware }
  client.transport.extend(WebSearchLimits::Transport)
  # Debug adds every request and response body after the one-line summary.
  client.transport.logger.level = Logger::INFO if Rails.env.production? || Rails.env.staging?
  client
end

EsClient = Elasticsearch::Model.client = build_search_client.call(ENV.fetch("ELASTICSEARCH_HOST"))
if ENV["OPENSEARCH_HOST"].present?
  require Rails.root.join("lib", "search_migration_client").to_s
  EsClient.extend(SearchMigrationClient)
  EsClient.opensearch = build_search_client.call(ENV["OPENSEARCH_HOST"])
end

USE_ES_ALIASES = Rails.env.production? || (Rails.env.staging? && ENV["BRANCH_DEPLOYMENT"] != "true")
