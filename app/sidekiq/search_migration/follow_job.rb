# frozen_string_literal: true

# Keeps the target a few seconds behind the source while search moves (see SearchMigration).
# Shards far behind, as all are at first, go to CopyShardJob, a few at a time.
# Like CopyShardJob, it ends when a deploy stops its worker, so that its lock doesn't stay behind.
class SearchMigration::FollowJob
  include Sidekiq::Job
  sidekiq_options retry: 0, queue: :default, lock: :until_executed

  include RecurringLockTtl
  recurring_lock_ttl max_attempt: 2.minutes

  RUN_FOR = 50.seconds
  FAR_BEHIND = 50_000

  def perform
    return unless SearchMigration.enabled?

    deadline = RUN_FOR.from_now
    @from = SearchMigration.copies_from
    uuids = SearchMigration::Indices.sync(@from)
    # Handed over or failed. They wait for the next run, so an error is reported once a minute.
    @set_aside = Set.new
    while deadline.future? && !interrupted? && SearchMigration.enabled?
      shards = SearchMigration::ShardCopy.pending(@from, uuids)
      Rails.logger.info("[SearchMigration] #{shards.sum(&:behind)} changes to copy, in #{shards.size} shards")
      far_behind, close = shards.partition { _1.behind > FAR_BEHIND }
      far_behind.first(parallel_copies).each { hand_over(_1) }
      close.each { copy(_1, deadline:) }
      sleep 1
    end
  end

  private
    def parallel_copies = ($redis.get(RedisKey.search_migration_parallel_copies) || 2).to_i

    def hand_over(shard)
      return if @set_aside.include?(shard.key)

      # No job id means the last run's job still works on it.
      @set_aside << shard.key if SearchMigration::CopyShardJob.perform_async(@from, *shard.key, shard.uuids, shard.last_change)
    end

    def copy(shard, deadline:)
      shard.copy(deadline:, stop: -> { interrupted? }) unless @set_aside.include?(shard.key)
    rescue => e
      ErrorNotifier.notify(e, index: shard.index, shard: shard.number)
      @set_aside << shard.key
    end
end
