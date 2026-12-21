# frozen_string_literal: true

require "digest"

class PublicMediaUsageReport
  RESULT_TTL = 10.minutes
  PENDING_TTL = 30.minutes
  FAILURE_TTL = 5.minutes

  # Consume a snapshot once, or let exactly one poll start a scan.
  CLAIM_OR_READ = <<~LUA
    local state = redis.call("GET", KEYS[1])
    if not state then
      redis.call("SET", KEYS[1], "queued:" .. ARGV[1], "EX", ARGV[2])
      return "claimed"
    end
    if string.sub(state, 1, 7) == "queued:" or string.sub(state, 1, 8) == "pending:" then return "pending" end
    if state ~= "unavailable" then redis.call("DEL", KEYS[1]) end
    return state
  LUA

  # A delayed job can publish only until its replacement starts. Leave the replacement queued if the delayed job fails.
  START_SCAN = <<~LUA
    local state = redis.call("GET", KEYS[1])
    if not state or state == ARGV[1] or state == "queued:" .. ARGV[1] then
      redis.call("SET", KEYS[1], ARGV[1], "EX", ARGV[2])
      return ARGV[1]
    end
    if string.sub(state, 1, 7) == "queued:" then return state end
    return false
  LUA

  # The low queue can outlive a claim. A late job must never replace a newer scan.
  FINISH_IF_HELD = <<~LUA
    if redis.call("GET", KEYS[1]) ~= ARGV[1] then return 0 end
    if ARGV[2] == "" then return redis.call("DEL", KEYS[1]) end
    return redis.call("SET", KEYS[1], ARGV[2], "EX", ARGV[3])
  LUA

  def self.fingerprint(public_files)
    contents = public_files.sort_by(&:id).map do |file|
      "#{file.id}:#{file.file.attached? ? file.file.blob.key : '-'}"
    end
    Digest::SHA256.hexdigest(contents.join(","))
  end

  def self.key(seller_id, fingerprint)
    "public_media_usage:#{seller_id}:#{fingerprint}"
  end

  def self.finish(key, claim, value: "", ttl: RESULT_TTL)
    $redis.eval(FINISH_IF_HELD, keys: [key], argv: [claim, value, ttl.to_i])
  end

  def self.start_scan(key, claim)
    $redis.eval(START_SCAN, keys: [key], argv: [claim, PENDING_TTL.to_i])
  end

  def initialize(seller:, public_files:)
    @seller = seller
    @fingerprint = self.class.fingerprint(public_files)
  end

  def call
    claim = "pending:#{SecureRandom.hex(12)}"
    state = $redis.eval(CLAIM_OR_READ, keys: [key], argv: [claim, PENDING_TTL.to_i])
    case state
    when "claimed"
      queued = ComputePublicMediaUsageJob.perform_async(seller.id, fingerprint, claim)
      { "status" => queued ? "pending" : "unavailable" }
    when "pending", "unavailable"
      { "status" => state }
    else
      JSON.parse(state)
    end
  rescue StandardError => error
    Rails.logger.error("Public media usage could not be queued: #{error.class}")
    { "status" => "unavailable" }
  ensure
    if state == "claimed" && !queued
      begin
        self.class.finish(key, "queued:#{claim}")
      rescue Redis::BaseError, RedisClient::Error => error
        Rails.logger.error("Public media usage claim could not be released: #{error.class}")
      end
    end
  end

  def key
    self.class.key(seller.id, fingerprint)
  end

  private
    attr_reader :seller, :fingerprint
end
