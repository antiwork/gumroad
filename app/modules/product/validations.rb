# frozen_string_literal: true

module Product::Validations
  include ActionView::Helpers::TextHelper

  MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH = 26
  MAX_CUSTOM_RECEIPT_TEXT_LENGTH = 500
  MAX_RECEIPT_UPSELL_TEXT_LENGTH = 200
  MAX_CUSTOM_FAILED_PAYMENT_TEXT_LENGTH = 500
  NON_PLAIN_TEXT_PATTERN = %r{[<>]|https?:|www\.|\b[a-z0-9-]+\.[a-z]{2,}\b}i

  private
    # The offered product must be another live product of the same seller. Checked only when the
    # choice itself is written: the offered product can be unpublished or deleted later, and the
    # product that carries the offer must still save, unpublish and archive then. The receipt
    # re-checks the offer at render time, so a stale choice shows nothing instead of blocking a save.
    def receipt_upsell_product_is_valid
      return if receipt_upsell_product_id.blank?
      return if receipt_upsell_product_id_unchanged?

      offered = Link.find_by_external_id(receipt_upsell_product_id)
      if offered.nil? || offered.user_id != user_id || offered.id == id || !offered.alive? || !offered.published?
        errors.add(:base, "Receipt offer: choose another published product of yours.")
      end
    end

    # json_data holds every one of these settings, so a save that does not touch the upsell writes the
    # same id back; only a value that actually differs from what the row holds is a new choice.
    def receipt_upsell_product_id_unchanged?
      return false if new_record?

      was = json_data_was
      was = was.is_a?(Hash) ? was.deep_stringify_keys : {}
      was["receipt_upsell_product_id"].presence == receipt_upsell_product_id.presence
    end

    def custom_failed_payment_text_is_plain_text
      return unless custom_failed_payment_text.to_s.match?(NON_PLAIN_TEXT_PATTERN)

      errors.add(:base, "Failed payment message: links and HTML are not allowed. We add the payment update link for you.")
    end

    def max_purchase_count_is_greater_than_or_equal_to_inventory_sold
      return unless max_purchase_count_changed?
      return if max_purchase_count.nil?
      errors.add(:base, "Sorry, you cannot limit the number of purchases to that amount.") unless max_purchase_count >= sales_count_for_inventory.to_i
    end

    def require_shipping_for_physical
      errors.add(:base, "Shipping form is required for physical products.") if is_physical && !require_shipping
    end

    def duration_multiple_of_price_options
      return unless is_recurring_billing
      return if duration_in_months.nil?

      return errors.add(:base, "Your subscription length in months must be a number greater than zero.") if duration_in_months <= 0

      prices.alive.pluck(:recurrence).each do |recurrence|
        unless duration_in_months % BasePrice::Recurrence.number_of_months_in_recurrence(recurrence) == 0
          return errors.add(:base, "Your subscription length in months must be a multiple of #{BasePrice::Recurrence.number_of_months_in_recurrence(recurrence)} because you have selected a payment option of #{recurrence} payments.")
        end
      end
    end

    def custom_view_content_button_text_length
      return if custom_view_content_button_text.blank? || custom_view_content_button_text.length <= MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH

      over_limit = custom_view_content_button_text.length - MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH
      errors.add(:base, "Button: #{pluralize(over_limit, 'character')} over limit (max: #{MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH})")
    end

    def license_device_limit_is_in_range
      return if license_device_limit.nil? || license_device_limit.between?(1, Link::MAX_LICENSE_DEVICE_LIMIT)

      # The same label as the field in the product editor.
      field = multiseat_license_enabled? ? "Devices per seat" : "Devices per license key"
      errors.add(:base, "#{field} must be between 1 and #{number_with_delimiter(Link::MAX_LICENSE_DEVICE_LIMIT)}")
    end

    def name_does_not_impersonate_gumroad
      return unless ContentModeration::GumroadImpersonation.impersonates?(name)
      return unless ContentModeration::GumroadImpersonation.unproven_seller?(user)

      errors.add(:name, ContentModeration::GumroadImpersonation::MESSAGE)
    end

    def content_has_no_adult_keywords
      [description, name].each do |content|
        if AdultKeywordDetector.adult?(content)
          errors.add(:base, "Adult keywords are not allowed")
          break
        end
      end
    end

    # A deleted bundle keeps its memberships and its editor is unreachable, so those rows must not
    # block the conversion: scope the guard to memberships of a bundle that is still visible.
    def bundle_is_not_in_bundle
      return unless BundleProduct.alive.where(product: self).joins(:bundle).merge(Link.visible).exists?

      errors.add(:base, "This product cannot be converted to a bundle because it is already part of a bundle.")
    end

    def published_bundle_must_have_at_least_one_product
      return unless published?
      return if not_is_bundle?
      return if bundle_products.alive.exists?

      errors.add(:base, "Bundles must have at least one product.")
    end

    def user_is_eligible_for_service_products
      return if user.eligible_for_service_products?

      errors.add(:base, "Service products are disabled until your account is 30 days old.")
    end

    def commission_price_is_valid
      double_min_price = currency["min_price"] * 2
      return if price_cents == 0 || price_cents >= double_min_price

      errors.add(:base, "The commission price must be at least #{formatted_amount_in_currency(double_min_price, price_currency_type, no_cents_if_whole: true)}.")
    end

    def one_coffee_per_user
      return unless user.links.visible_and_not_archived.where(native_type: Link::NATIVE_TYPE_COFFEE).where.not(id:).exists?

      errors.add(:base, "You can only have one coffee product.")
    end

    def calls_must_have_at_least_one_duration
      return unless native_type == Link::NATIVE_TYPE_CALL
      return if deleted_at.present?
      return if archived?
      return if variant_categories.alive.first&.alive_variants&.exists?

      errors.add(:base, "Calls must have at least one duration")
    end
end
