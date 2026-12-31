# frozen_string_literal: true

class SubmitSellerToIndexnowJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  def perform(seller_id, purchase_id = nil)
    ApplicationRecord.connected_to(role: :writing) do
      seller = User.find_by(id: seller_id)
      return unless seller
      if purchase_id
        # Approval skips its own notification if the first sale has already committed.
        return unless seller.sales.successful.non_free.order(:id).pick(:id) == purchase_id
      end

      Link.alive.not_draft.where(user_id: seller_id).in_batches(of: 500) do |batch|
        SubmitToIndexnowJob.perform_async(batch.ids)
      end
    end
  end
end
