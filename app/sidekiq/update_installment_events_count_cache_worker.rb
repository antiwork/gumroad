# frozen_string_literal: true

class UpdateInstallmentEventsCountCacheWorker
  include Sidekiq::Job
  sidekiq_options retry: 1, queue: :low, lock: :until_executed

  def perform(installment_id)
    installment = Installment.find(installment_id)
    total = installment.installment_events.count
    # A cached count must update even on an old post that no longer passes validation.
    installment.update_column(:installment_events_count, total)
  end
end
