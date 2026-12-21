# frozen_string_literal: true

require "digest"

class PublicMediaUsageReport
  RESULT_TTL = 10.minutes
  PENDING_TTL = 30.minutes

  def self.fingerprint(public_files)
    contents = public_files.sort_by(&:id).map do |file|
      "#{file.id}:#{file.file.attached? ? file.file.blob.key : '-'}"
    end
    Digest::SHA256.hexdigest(contents.join(","))
  end

  def self.result_key(seller_id, fingerprint)
    "public_media_usage:#{seller_id}:#{fingerprint}:result"
  end

  def self.pending_key(seller_id, fingerprint)
    "public_media_usage:#{seller_id}:#{fingerprint}:pending"
  end

  attr_reader :fingerprint

  def initialize(seller:, public_files:)
    @seller = seller
    @fingerprint = self.class.fingerprint(public_files)
  end

  def call
    if (result = Rails.cache.read(result_key))
      Rails.cache.delete(result_key)
      return result.merge("status" => "ready")
    end

    claimed = Rails.cache.write(pending_key, true, expires_in: PENDING_TTL, unless_exist: true)
    if claimed
      unless ComputePublicMediaUsageJob.perform_async(seller.id, fingerprint)
        Rails.cache.delete(pending_key)
        return { "status" => "unavailable" }
      end
    elsif !Rails.cache.read(pending_key)
      return { "status" => "unavailable" }
    end

    { "status" => "pending" }
  rescue StandardError => error
    Rails.cache.delete(pending_key) if claimed
    Rails.logger.error("Public media usage could not be queued: #{error.class}")
    { "status" => "unavailable" }
  end

  def result_key
    self.class.result_key(seller.id, fingerprint)
  end

  def pending_key
    self.class.pending_key(seller.id, fingerprint)
  end

  private
    attr_reader :seller
end
