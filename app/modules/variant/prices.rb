# frozen_string_literal: true

module Variant::Prices
  include BasePrice::Shared

  delegate :price_currency_type,
           :single_unit_currency?,
           :enqueue_index_update_for, to: :link

  def save_recurring_prices!(recurrence_price_values)
    ActiveRecord::Base.transaction do
      super(recurrence_price_values)

      # create prices for product with price_cents == 0
      product_recurrence_price_values = recurrence_price_values.each_with_object({}) do |(recurrence, recurrence_attributes), values|
        product_recurrence_attributes = recurrence_attributes.dup
        # TODO: :product_edit_react cleanup
        product_recurrence_attributes[:price] = "0" if recurrence_attributes[:price].present?
        product_recurrence_attributes[:price_cents] = 0 if recurrence_attributes[:price_cents].present?
        product_recurrence_attributes[:suggested_price] = "0" if recurrence_attributes[:suggested_price].present?
        product_recurrence_attributes[:suggested_price_cents] = 0 if recurrence_attributes[:suggested_price_cents].present?
        values[recurrence] = product_recurrence_attributes
      end
      link.save_recurring_prices!(product_recurrence_price_values)
    end
  end

  def set_customizable_price
    return unless link && link.is_tiered_membership
    return if prices.alive.length == 0 || prices.alive.where("price_cents > 0").exists?
    update_column(:customizable_price, true)
  end

  # A variant save is the other way the product-level PWYW flag goes stale: the editor path
  # reaches Product::Prices#set_customizable_price because LinksController#update saves the
  # product after update_variants, but Api::V2::VariantsController#create only saves the
  # variant — so without this the API can still leave a $0-base product PWYW with a paid
  # option (gumroad-private#1660).
  def sync_product_customizable_price
    link&.set_customizable_price
  end

  def price_must_be_within_range
    return unless variant_category.present? && link.present?
    super
  end

  # A variant of an off-sale product inherits its product's off-sale state: saving the variant
  # (closing a tier, renaming it) must not raise on a stored price the product is allowed to
  # keep off sale. A variant price written in this save still runs the range check.
  def skips_price_range_check?
    deleted? || link.skips_price_range_check?
  end
end
