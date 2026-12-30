# frozen_string_literal: true

# A deleted document leaves nothing on the source for ShardCopy to find, so the delete itself is
# repeated on the target, except for what the source has. SearchMigrationClient enqueues it.
class SearchMigration::RepeatDeleteJob
  include Sidekiq::Job
  sidekiq_options retry: 10, queue: :default

  # The most that one search can find.
  MAX_KEPT = 10_000

  TooManyLeft = Class.new(StandardError)

  # The second time is for a copy that read the document before the delete and wrote it after.
  def self.enqueue(from, method, path, body)
    args = [from, method, path, body.as_json]
    perform_async(*args)
    perform_in(5.minutes, *args)
  end

  def perform(from, method, path, body)
    @source, @target = SearchMigration.clients(from)
    method == "DELETE" ? delete(path) : delete_by_query(path.delete_suffix("/_delete_by_query"), body)
  rescue Elasticsearch::Transport::Transport::Errors::NotFound
    # Not copied yet, or already deleted.
  end

  private
    def delete(path)
      @target.perform_request("DELETE", path) if @source.perform_request("HEAD", path, { ignore: 404 }).status == 404
    end

    # The source can have documents that match: added since, or changed while it deleted.
    def delete_by_query(index, body)
      query = { bool: { filter: body["query"], must_not: { ids: { values: kept(index, body["query"]) } } } }
      @target.delete_by_query(index:, conflicts: "proceed", body: body.merge("query" => query))
    end

    def kept(index, query)
      @source.indices.refresh(index:)
      hits = @source.search(index:, allow_partial_search_results: false, body: { query:, _source: false, size: MAX_KEPT })["hits"]["hits"]
      # So the job tries again: the source may still be deleting.
      raise TooManyLeft, "#{index} has #{MAX_KEPT} documents or more that match" if hits.size == MAX_KEPT
      hits.pluck("_id")
    end
end
