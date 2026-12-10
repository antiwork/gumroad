# frozen_string_literal: true

class RelaunchBlastGateJob
  include Sidekiq::Job
  sidekiq_options retry: 10, queue: :low

  def perform(gate_id = nil)
    if gate_id
      RelaunchBlastGate.find_by(id: gate_id)&.advance!
    else
      RelaunchBlastGate.where(check_at: ..Time.current).in_batches do |batch|
        self.class.perform_bulk(batch.pluck(:id).map { [_1] })
      end
    end
  end
end
