# frozen_string_literal: true

# The seller page can check a partition without reading all the recipients in Sidekiq.
# Only the display uses this index. Retries always check live senders.
class QueuedPostBlastSlices
  def self.replace(slices, since: Time.current)
    key = RedisKey.queued_blast_slices
    $redis.multi do |tx|
      tx.del(key)
      # A worker can finish after we read its job but before we publish the scan.
      # Older completions must not mask retries that reuse the same Sidekiq JID.
      tx.zremrangebyscore(RedisKey.finished_blast_slices, "-inf", "(#{since.to_f}")
      if slices.any?
        tx.zadd(key, slices.map { |id, partition, jid| [0, "#{id}:#{partition}:#{jid}"] })
        tx.zdiffstore(key, [key, RedisKey.finished_blast_slices])
        tx.expire(key, AlertOnStalledPostEmailBlastsJob::EMAIL_ACTIVITY_THRESHOLD.to_i)
      end
    end
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e)
  end

  def self.queued?(id, partition)
    # Equal scores put each partition's jobs together in lexicographic order.
    prefix = "#{id}:#{partition}:"
    $redis.zrangebylex(RedisKey.queued_blast_slices, "[#{prefix}", "+", limit: [0, 1]).first&.start_with?(prefix)
  end

  def self.remove(id, partition, jid)
    member = "#{id}:#{partition}:#{jid}"
    $redis.multi do |tx|
      tx.zrem(RedisKey.queued_blast_slices, member)
      tx.zadd(RedisKey.finished_blast_slices, Time.current.to_f, member)
      tx.expire(RedisKey.finished_blast_slices, AlertOnStalledPostEmailBlastsJob::EMAIL_ACTIVITY_THRESHOLD.to_i)
    end
  rescue Redis::BaseError, RedisClient::Error => e
    ErrorNotifier.notify(e, blast_id: id)
  end
end
