# frozen_string_literal: true

class SubmitSellerToIndexnowJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  def self.enqueue(seller_id)
    perform_async(seller_id)
  rescue => e
    # A search notification must not interrupt the remaining sale callbacks.
    ErrorNotifier.notify(e, seller_id:)
  end

  def perform(seller_id)
    ApplicationRecord.connected_to(role: :writing) do
      Link.alive.not_draft.where(user_id: seller_id).in_batches(of: 500) do |batch|
        SubmitToIndexnowJob.perform_async(batch.ids)
      end
    end
  end
end
