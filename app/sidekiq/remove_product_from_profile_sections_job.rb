# frozen_string_literal: true

# Strips a deleted product from its seller's profile sections when the delete could not get the
# seller_profiles row within Link::PROFILE_SECTIONS_LOCK_WAIT_TIMEOUT_SECONDS. A retry that loses the
# wait again raises, so Sidekiq's backoff runs it later.
class RemoveProductFromProfileSectionsJob
  include Sidekiq::Job

  # No uniqueness lock, for the reason AddProductToProfileSectionsJob gives: the removal is idempotent.
  sidekiq_options queue: :low, retry: 10

  sidekiq_retries_exhausted do |message, error|
    product_id = message.fetch("args").first
    ErrorNotifier.notify(
      error,
      product_id:,
      seller_id: Link.find_by(id: product_id)&.user_id,
      profile_sections_lock_timeout: true,
      profile_sections_lock_retries_exhausted: true
    )
  end

  def perform(product_id)
    product = Link.find_by(id: product_id)
    # A product restored since the delete belongs in its sections again.
    return if product.nil? || product.deleted_at.blank?

    # An older section that no longer validates must not keep the dead id forever.
    product.remove_from_profile_sections!(validate: false)
  end
end
