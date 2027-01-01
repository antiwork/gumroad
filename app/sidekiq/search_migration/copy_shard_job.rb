# frozen_string_literal: true

# Copies a shard that is far behind. When time runs out, FollowJob starts it again from there.
# It also ends when a deploy stops its worker: killed, it would leave its lock, and nothing would
# copy the shard until that expires.
class SearchMigration::CopyShardJob
  include Sidekiq::Job
  sidekiq_options retry: 0, queue: :low, lock: :until_executed, lock_ttl: 10.minutes.to_i

  RUN_FOR = 5.minutes

  def self.lock_args(args) = args.first(3)

  def perform(from, index, number, uuids, last_change)
    SearchMigration::ShardCopy.new(from, index, number, uuids, last_change).copy(deadline: RUN_FOR.from_now, stop: -> { interrupted? })
  end
end
