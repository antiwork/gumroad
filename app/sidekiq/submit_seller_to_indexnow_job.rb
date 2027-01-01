# frozen_string_literal: true

class SubmitSellerToIndexnowJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  # These notifications run after checkout or seller approval has already committed.
  def self.report_enqueue_failure(error, seller_id:)
    ErrorNotifier.notify(error, seller_id:)
  rescue => notify_error
    Rails.logger.error("Could not report IndexNow enqueue failure for seller #{seller_id}: #{notify_error.class}")
  end

  def perform(seller_id, purchase_id = nil)
    ApplicationRecord.connected_to(role: :writing) do
      seller = User.find_by(id: seller_id)
      return unless seller
      if purchase_id
        # Approval skips its own notification if the first sale has already committed.
        return if earlier_paid_sale?(seller, purchase_id)
      elsif !seller.search_indexable?
        return
      end

      # Purchases can commit out of ID order. Only the first job or its retry may queue the batch.
      key = RedisKey.indexnow_seller_submission(seller_id)
      claim = jid || SecureRandom.uuid
      return unless $redis.set(key, claim, nx: true, ex: 1.hour.to_i) || $redis.get(key) == claim

      Link.alive.not_draft.where(user_id: seller_id).in_batches(of: 500) do |batch|
        SubmitToIndexnowJob.perform_async(batch.ids)
      end
    end
  end

  private
    # This runs on every paid sale. Without the index hint, MySQL can walk the primary key across
    # all sellers' purchases to find one row. Reading newest first usually stops at the previous sale.
    def earlier_paid_sale?(seller, purchase_id)
      seller.sales.successful.non_free
        .force_index(:index_purchases_on_seller_id_and_purchase_state_and_created_at)
        .where("purchases.id < ?", purchase_id)
        .order(created_at: :desc)
        .pick(:id)
        .present?
    end
end
