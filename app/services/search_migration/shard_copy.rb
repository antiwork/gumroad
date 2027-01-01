# frozen_string_literal: true

# Copies one shard's changes to the target, in order. The source numbers every change and keeps on
# each document the number of its last one (_seq_no), so the documents above the last number copied
# are all that changed since, whatever code wrote them. Deletes leave none: see RepeatDeleteJob.
class SearchMigration::ShardCopy
  BATCH_SIZE = 1_000
  MAX_BULK_BYTES = 5.megabytes
  STATS = "_shards.failed,indices.*.shards.*.routing.primary,indices.*.shards.*.seq_no.global_checkpoint"

  ShardsFailed = Class.new(StandardError)
  DocumentsRefused = Class.new(StandardError)

  attr_reader :index, :number, :uuids, :last_change

  class << self
    # Every shard of the source. Takes what Indices.sync returns.
    def all(from, uuids)
      stats = request(from, "GET", SearchMigration.index_names, "_stats/docs", level: "shards", filter_path: STATS)
      copied = $redis.hgetall(RedisKey.search_migration_checkpoints)
      uuids.flat_map do |index, index_uuids|
        stats["indices"].fetch(index)["shards"].map do |number, copies|
          primary = copies.find { _1["routing"]["primary"] }
          new(from, index, number.to_i, index_uuids, primary["seq_no"]["global_checkpoint"], copied)
        end
      end
    end

    # The shards with changes the target doesn't have yet.
    def pending(from, uuids)
      shards = all(from, uuids).select { _1.behind.positive? }
      # Lets the searches in #copy find the changes counted above. Sliced to keep the URL short.
      shards.map(&:index).uniq.each_slice(50) { request(from, "POST", _1, "_refresh") }
      shards
    end

    def request(cluster, method, indices, action, params = {})
      body = SearchMigration.client(cluster).perform_request(method, "#{indices.join(",")}/#{action}", { ignore_unavailable: true, **params }).body
      raise ShardsFailed, "#{action}: #{body["_shards"]}" if body["_shards"]["failed"].positive?
      body
    end
  end

  def initialize(from, index, number, uuids, last_change, copied = $redis.hgetall(RedisKey.search_migration_checkpoints))
    @source, @target = SearchMigration.clients(from)
    @index = index
    @number = number
    @uuids = uuids
    @last_change = last_change
    @copied_to = copied.fetch(checkpoint, -1).to_i
  end

  def key = [index, number]

  def behind = last_change - @copied_to

  # `stop` is asked before each batch. What is copied by then stays counted as copied.
  def copy(deadline:, stop: -> { false })
    window = BATCH_SIZE
    while behind.positive? && deadline.future? && !stop.call && SearchMigration.enabled?
      to = [@copied_to + window, last_change].min
      documents = documents(@copied_to, to)
      write(documents)
      to = documents.last["sort"].first if documents.size == BATCH_SIZE
      # Changed again, a document moves to a new number and leaves a gap. So the next window
      # follows from how many numbers it took to fill this batch.
      window = 2 * (to - @copied_to)
      @copied_to = to
      $redis.hset(RedisKey.search_migration_checkpoints, checkpoint, to)
    end
  end

  # Counts every change so far as copied.
  def skip = $redis.hset(RedisKey.search_migration_checkpoints, checkpoint, last_change)

  # The first documents whose last change is after `from` and not after `to`.
  def documents(from, to)
    @source.search(
      index:,
      preference: "_shards:#{number}",
      allow_partial_search_results: false,
      body: {
        query: { range: { _seq_no: { gt: from, lte: to } } },
        sort: ["_seq_no"],
        size: BATCH_SIZE,
        version: true,
        track_total_hits: false,
      }
    )["hits"]["hits"]
  end

  private
    # With the uuids, a target index that was deleted and made again is copied from the start.
    def checkpoint = [*uuids, number].join("/")

    def write(documents)
      body = +""
      documents.each do |document|
        action = { index: { _id: document["_id"], version: document["_version"], version_type: "external_gte" } }
        lines = "#{JSON.generate(action)}\n#{JSON.generate(document["_source"])}\n"
        if body.present? && body.bytesize + lines.bytesize > MAX_BULK_BYTES
          bulk(body)
          body = +""
        end
        body << lines
      end
      bulk(body) if body.present?
    end

    def bulk(body)
      response = @target.bulk(index:, body:, filter_path: "errors,items.index._id,items.index.status,items.index.error.type")
      return unless response["errors"]

      # 409: the target already has a later version.
      refused = response["items"].map { _1["index"] }.reject { _1["status"].in?([200, 201, 409]) }
      raise DocumentsRefused, "#{refused.size} documents of #{index}, the first: #{refused.first}" if refused.any?
    end
end
