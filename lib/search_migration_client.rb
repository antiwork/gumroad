# frozen_string_literal: true

# Extends EsClient while search moves to OpenSearch (see SearchMigration): sends each request to the
# cluster that has the searches or the writes at that moment, and repeats deletes on the other one.
module SearchMigrationClient
  DELETES = %r{\ADELETE .+/_doc/|/_delete_by_query\z}

  # Another client like this one, for the OpenSearch cluster.
  attr_accessor :opensearch

  def perform_request(method, path, params = {}, body = nil, headers = nil)
    # Scrolls go with the writes: the request for the next page doesn't tell which cluster has it.
    search = WebSearchLimits::SEARCH_PATH.match?(path) && !params.key?(:scroll)
    cluster = search ? SearchMigration.searches_on : SearchMigration.writes_on
    return super if cluster == "elasticsearch"

    opensearch.perform_request(method, path, params, body, headers)
  ensure
    # Also after an error: a request that timed out here may still have deleted.
    SearchMigration::RepeatDeleteJob.enqueue(cluster, method, path, body) if cluster && DELETES.match?("#{method} #{path}")
  end
end
