# frozen_string_literal: true

# How Lulu prints a version of a product: the format, the two files, and what Lulu said about them.
class LuluEdition < ApplicationRecord
  # A check that takes longer is lost, for example because its job was dropped.
  CHECK_TIME_LIMIT = 20.minutes
  CHECK_TOOK_TOO_LONG = "Lulu did not finish checking this file. Upload it again."

  belongs_to :base_variant

  validate :format_is_offered

  after_commit :enqueue_check, on: %i[create update], if: :saved_change_to_revision?

  def book_format = Lulu::BookFormat.parse(pod_package_id)

  # Checks what the change can break. The page count comes from the interior and sets the size of the cover,
  # so a new format or interior needs both files checked again.
  def change!(book_format: nil, interior_url: nil, cover_url: nil)
    with_lock do
      new_format = book_format.present? && book_format.pod_package_id != pod_package_id
      self.pod_package_id = book_format.pod_package_id if new_format
      if new_format || interior_url
        self.interior_url = interior_url if interior_url
        assign_attributes(
          interior_status: self.interior_url && "checking", interior_validation_id: nil, interior_md5: nil, interior_error: nil,
          page_count: nil, cover_width_points: nil, cover_height_points: nil, cost_cents_by_country: nil, shipping_cents_by_destination: nil
        )
      end
      if new_format || interior_url || cover_url
        self.cover_url = cover_url if cover_url
        assign_attributes(
          cover_status: self.cover_url && interior_status == "passed" ? "checking" : nil,
          cover_validation_id: nil, cover_md5: nil, cover_error: nil,
          revision: SecureRandom.uuid, check_started_at: Time.current
        )
      end
      save!
    end
  end

  # Lulu took both files.
  def ready? = interior_status == "passed" && cover_status == "passed"

  # Lulu charges us, so the buyer has to pay us. With an own Stripe account, the seller gets the money directly.
  def sellable? = ready? && !base_variant.owning_product.user.has_stripe_account_connected?

  # USD cents that Lulu charges to mail this many copies in one parcel. nil when it can't, or when nobody can buy a copy.
  def shipping_cents_to(country_code, quantity:, zip_code: nil)
    rates_to(country_code, zip_code:)[quantity - 1] if quantity.positive?
  end

  # USD cents that Lulu charges us in all for this many copies. Counts any fixed fee once for each copy, so it is never too low.
  def cost_cents_to(country_code, quantity:, zip_code:)
    shipping_cents = shipping_cents_to(country_code, quantity:, zip_code:)
    cost_cents_by_country.fetch(Lulu::ShippingRates.destination(country_code, zip_code:)) * quantity + shipping_cents if shipping_cents
  end

  def shipping_limit_to(country_code, zip_code:)
    rates_to(country_code, zip_code:).size
  end

  # Where this many copies can go in one parcel.
  def shippable_country_codes(quantity: 1)
    Lulu::ShippingRates::COUNTRY_CODES.select { shipping_cents_to(_1, quantity:) }
  end

  def checking? = [interior_status, cover_status].include?("checking")

  def check_took_too_long? = checking? && check_started_at < CHECK_TIME_LIMIT.ago

  private
    def rates_to(country_code, zip_code:)
      return [] unless sellable?

      shipping_cents_by_destination&.dig(Lulu::ShippingRates.destination(country_code, zip_code:)) || []
    end

    def format_is_offered
      errors.add(:base, "Lulu does not print this format.") unless book_format.valid?
    end

    def enqueue_check
      CheckLuluEditionJob.perform_async(id, revision) if checking?
    end
end
