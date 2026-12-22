# frozen_string_literal: true

class ComputePublicMediaUsageJob
  include Sidekiq::Job
  sidekiq_options queue: :low, retry: 3

  sidekiq_retries_exhausted do |job, _exception|
    seller_id, fingerprint, claim = job.fetch("args")
    next unless claim

    key = PublicMediaUsageReport.key(seller_id, fingerprint)
    PublicMediaUsageReport.finish(key, claim, value: "unavailable", ttl: PublicMediaUsageReport::FAILURE_TTL)
  end

  def perform(seller_id, fingerprint, claim = nil)
    return unless claim

    key = PublicMediaUsageReport.key(seller_id, fingerprint)
    publish_claim = PublicMediaUsageReport.start_scan(key, claim)
    return unless publish_claim

    seller = User.find_by(id: seller_id)
    if seller
      files = PublicFile.alive.where(seller:, resource: seller).with_attached_file.to_a
      if PublicMediaUsageReport.fingerprint(files) == fingerprint
        ids = PublicMediaUsageService.new(seller:, public_files: files).referenced_ids
        snapshot = { status: "ready", ids: ids.to_a, checked_at: Time.current.iso8601 }
        return PublicMediaUsageReport.finish(key, publish_claim, value: snapshot.to_json)
      end
    end
    PublicMediaUsageReport.finish(key, claim)
  end
end
