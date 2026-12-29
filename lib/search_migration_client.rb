# frozen_string_literal: true

# Extends EsClient while search moves to OpenSearch (see SearchMigration), to repeat deletes there.
module SearchMigrationClient
  DELETES = %r{\ADELETE .+/_doc/|/_delete_by_query\z}

  def perform_request(method, path, params = {}, body = nil, headers = nil)
    super
  ensure
    # Also after an error: a request that timed out here may still have deleted.
    SearchMigration::RepeatDeleteJob.enqueue("elasticsearch", method, path, body) if DELETES.match?("#{method} #{path}")
  end
end
