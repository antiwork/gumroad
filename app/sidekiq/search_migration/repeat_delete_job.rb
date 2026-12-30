# frozen_string_literal: true

# A deleted document leaves nothing on the source for ShardCopy to find, so each delete is repeated
# on the target, for what the source no longer has. SearchMigrationClient enqueues it.
class SearchMigration::RepeatDeleteJob
  include Sidekiq::Job
  sidekiq_options retry: 10, queue: :default

  PAGE_SIZE = 1_000

  # The second time is for a copy that read the document before the delete and wrote it after.
  def self.enqueue(from, method, path, body)
    args = [from, method, path, body.as_json]
    perform_async(*args)
    perform_in(5.minutes, *args)
  end

  def perform(from, method, path, body)
    @from = from
    @source, @target = SearchMigration.clients(from)
    method == "DELETE" ? delete(path) : delete_by_query(path.delete_suffix("/_delete_by_query"), body["query"])
  end

  private
    # Correct even if the writes have moved since: the id of a deleted document isn't used again.
    def delete(path)
      @target.perform_request("DELETE", path, { ignore: 404 }) if @source.perform_request("HEAD", path, { ignore: 404 }).status == 404
    end

    # Asks where the writes are only after it has read the copies: a document added once they have
    # moved isn't on the source either, but it must stay.
    def delete_by_query(index, query)
      @target.indices.refresh(index:, ignore_unavailable: true)
      page = @target.search(index:, ignore_unavailable: true, scroll: "5m", size: PAGE_SIZE, body: { query:, _source: false, sort: ["_doc"] })
      while (copies = page["hits"]["hits"]).any? && SearchMigration.writes_on == @from
        ids = missing_on_source(copies)
        @target.delete_by_query(index:, conflicts: "proceed", body: { query: { ids: { values: ids } } }) if ids.any?
        page = @target.scroll(scroll: "5m", body: { scroll_id: page["_scroll_id"] })
      end
    end

    def missing_on_source(copies)
      documents = @source.mget(_source: false, body: { docs: copies.map { _1.slice("_index", "_id") } })["docs"]
      # An error has no "found", and then the job tries again.
      documents.reject { _1.fetch("found") }.pluck("_id")
    end
end
