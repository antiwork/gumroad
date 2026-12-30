# frozen_string_literal: true

# Lulu can change its prices, so the ones saved on the editions are asked again.
class RefreshLuluShippingRatesJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :low

  # Without an id, starts a run for each edition.
  def perform(edition_id = nil)
    return enqueue_all if edition_id.nil?

    edition = LuluEdition.find_by(id: edition_id)
    return unless edition&.interior_status == "passed" && edition.base_variant.current_lulu_edition

    # A change by the seller during the calls starts a new check, which saves its own rates.
    rates = Lulu::ShippingRates.new(edition).quote(allow_missing_destinations: true)
    LuluEdition.where(id: edition.id, revision: edition.revision).update_all(**rates.symbolize_keys, updated_at: Time.current)
  end

  private
    def enqueue_all
      LuluEdition.where(interior_status: "passed").in_batches do |editions|
        self.class.perform_bulk(editions.pluck(:id).zip)
      end
    end
end
