# frozen_string_literal: true

# Moves the writes to the other cluster, from the console, and back with the same call:
#   SearchMigration::WriteSwitch.new(to: "opensearch").call
# For a few seconds the old cluster refuses writes, while its last changes are copied, so no change
# is lost: a refused job tries again. From then on changes are copied the other way.
class SearchMigration::WriteSwitch
  MAX_BEHIND = 10_000
  COPY_FOR = 1.minute
  # EsClient can go on this long with a write that chose the old cluster: 6 tries of 15 seconds.
  LATE_WRITES = 2.minutes

  NotReady = Class.new(StandardError)

  def initialize(to:)
    @to = to
    @from = SearchMigration.other(to)
  end

  # If it is cut off, call it again.
  def call
    move_writes(check_ready) unless SearchMigration.writes_on == @to
    sleep LATE_WRITES
    accept_writes
    SearchMigration.copies_from = @to
  end

  private
    def move_writes(uuids)
      refused_at = Time.current
      raise NotReady, "#{@from} didn't confirm that it refuses writes" unless refuse_writes
      copy_the_rest(uuids)
      # All of it came from the old cluster, so the copy the other way starts after it.
      SearchMigration::ShardCopy.all(@to, uuids.transform_values(&:reverse)).each(&:skip)
      SearchMigration.writes_on = @to
      Rails.logger.info("[SearchMigration] writes refused for #{Time.current - refused_at} seconds, now on #{@to}")
    ensure
      accept_writes unless SearchMigration.writes_on == @to
    end

    def check_ready
      raise NotReady, "The search_migration feature is off" unless SearchMigration.enabled?
      # Searches move first: here they would miss the new changes until those are copied back.
      raise NotReady, "Some searches still use #{@from}" unless searches_moved?

      uuids = SearchMigration::Indices.sync(@from)
      behind = SearchMigration::ShardCopy.pending(@from, uuids).sum(&:behind)
      raise NotReady, "#{behind} changes to copy" if behind > MAX_BEHIND
      uuids
    end

    def searches_moved?
      feature = Flipper[:search_on_opensearch]
      @to == "opensearch" ? feature.on? : feature.off?
    end

    # True once the writes under way are done, and in each later call until accept_writes.
    # Read-only, because AWS lifts a plain write block by itself within 2 minutes.
    def refuse_writes
      response = old_indices.add_block(index: SearchMigration.index_names, block: "read_only", ignore_unavailable: true)
      Rails.logger.warn("[SearchMigration] #{@from} still has writes under way: #{response}") unless response["acknowledged"]
      response["acknowledged"]
    end

    # A block that wasn't confirmed can't be lifted, though the answer says that it was.
    def accept_writes
      sleep 1 until refuse_writes
      old_indices.put_settings(index: SearchMigration.index_names, ignore_unavailable: true, body: { "index.blocks.read_only" => false })
    end

    def copy_the_rest(uuids)
      deadline = COPY_FOR.from_now
      while (shards = SearchMigration::ShardCopy.pending(@from, uuids)).any?
        raise NotReady, "#{shards.sum(&:behind)} changes left to copy" if deadline.past?
        shards.each { _1.copy(deadline:) }
      end
      # Until RepeatDeleteJob has repeated the last deletes, the other cluster has more documents.
      while (counts = SearchMigration::Compare.counts(@from).select { |_, count| count[:source] != count[:target] }).any?
        raise NotReady, "Not the same number of documents: #{counts}" if deadline.past?
        sleep 0.2
      end
    end

    def old_indices = SearchMigration.client(@from).indices
end
