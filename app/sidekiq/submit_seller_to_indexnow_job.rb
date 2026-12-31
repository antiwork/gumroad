# frozen_string_literal: true

class SubmitSellerToIndexnowJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  def perform(seller_id)
    ApplicationRecord.connected_to(role: :writing) do
      Link.alive.not_draft.where(user_id: seller_id).in_batches(of: 500) do |batch|
        SubmitToIndexnowJob.perform_async(batch.ids)
      end
    end
  end
end
