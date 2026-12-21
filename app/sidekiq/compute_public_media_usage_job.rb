# frozen_string_literal: true

class ComputePublicMediaUsageJob
  include Sidekiq::Job
  sidekiq_options queue: :low, retry: 3, lock: :until_executed

  def perform(seller_id, fingerprint)
    complete = false
    seller = User.find_by(id: seller_id)
    if seller
      files = PublicFile.alive.where(seller:, resource: seller).with_attached_file.to_a
      report = PublicMediaUsageReport.new(seller:, public_files: files)
      if report.fingerprint == fingerprint
        ids = PublicMediaUsageService.new(seller:, public_files: files).referenced_ids
        saved = Rails.cache.write(
          report.result_key,
          { "ids" => ids.to_a, "checked_at" => Time.current.iso8601 },
          expires_in: PublicMediaUsageReport::RESULT_TTL,
        )
        raise "Public media usage result could not be cached" unless saved
      end
    end
    complete = true
  ensure
    Rails.cache.delete(PublicMediaUsageReport.pending_key(seller_id, fingerprint)) if complete
  end
end
