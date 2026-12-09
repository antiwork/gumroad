# frozen_string_literal: true

# Re-adds a product to its seller's profile sections when the create-time attempt was dropped.
#
# Link#add_to_profile_sections runs as an `after_create` and waits at most
# Link::PROFILE_SECTIONS_LOCK_WAIT_TIMEOUT_SECONDS for the seller_profiles row, because a held row
# must not fail the create. When that wait runs out the add is skipped, and until now nothing
# re-added it: gp#5572 saw an MCP create_draft_product draft that never reached the seller's
# profile, and gp#5029 the same drop during a bulk partner import.
#
# Retries are Sidekiq's own backoff (retry: 10, ~3 hours end to end): the row is held by whichever
# writer got it, and a seller mid-import can stay busy for a while, so re-trying at once would only
# spend the same 1s bound again. A retry that still loses the wait raises, so the drop stays a
# report rather than a silent success.
class AddProductToProfileSectionsJob
  include Sidekiq::Job

  # No uniqueness lock on purpose: the add is idempotent under the profile row lock, so a
  # duplicate run costs one no-op, while an until_executed lock left behind by a killed worker
  # would drop every later enqueue for that product and make the drop final again.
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
    # The create that queued this may have rolled back, or the seller may have deleted the draft.
    return if product.nil? || product.deleted_at.present?

    product.add_to_profile_sections!
  end
end
