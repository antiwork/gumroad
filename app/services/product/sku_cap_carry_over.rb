# frozen_string_literal: true

# Reads the per-option purchase caps a SKU-backed product keeps on its SKU rows, and hands
# them to the places that only look at Variant rows. gp#2502.
#
# A physical product can be backed by SKU rows rather than Variant rows
# (`Link#skus_enabled`). Caps set on such a product live in `base_variants` rows of type Sku,
# and the storefront (`Link#options`) and the purchase validators (Purchase#variants_available...)
# read them there. The editor does not: `ProductPresenter#edit_props` walks `alive_variants`,
# so the drawer showed "∞" for a colour that was in fact limited; and `LinksController#update`
# moves the product off the SKU path on every save (`@product.skus_enabled = false`, which also
# stops `Product::SkusUpdaterService` from running). One ordinary save therefore put the listing
# on Variant rows with no caps at all: every colour back to unlimited, on top of stock already
# sold. One live listing (Sax Bandits, link 2203233) was one save away from exactly that before
# it was repaired by hand.
#
# Only one-to-one pairings are carried. A SKU covering several Variants is a combination (two
# variant groupings, e.g. Size x Colour); its cap limits the combination, and serving that
# number on each member would turn one limit into a per-colour limit. Those products keep the
# old behaviour: the editor cannot express a combination cap, so it is not shown a number it
# would write back as a different, tighter limit.
class Product::SkuCapCarryOver
  # variant_id => Sku, for every capped non-default SKU covering exactly one alive Variant of
  # this product. Empty for a product not on the SKU path. Call BEFORE the save clears
  # skus_enabled.
  def self.pairs_by_variant_id(product)
    return {} unless product.skus_enabled?

    skus = product.skus.alive.not_is_default_sku.where.not(max_purchase_count: nil).preload(:variants).to_a
    return {} if skus.empty?

    skus.each_with_object({}) do |sku, result|
      covered = sku.variants.reject(&:deleted?)
      next unless covered.size == 1

      variant = covered.first
      next unless variant_link_id(variant) == product.id

      result[variant.id] = sku
    end
  end

  # Puts the cap back on a Variant that had none when the seller's page was served and still
  # has none after the save.
  #
  # This covers the window between deploying the presenter change and running the backfill: a
  # page served before it carries "∞" for that colour, so the payload submits null and the
  # save would leave the row uncapped exactly as the flag flips off.
  #
  # The trade the window forces: a seller whose page was served AFTER this deploy sees the
  # SKU's number and may deliberately clear it, and the payload for that row is null just like
  # the stale page's. Nothing in the payload separates the two, so this restores the cap in
  # both cases and the deliberate clear comes back once. That direction is chosen on purpose:
  # a restored cap is visible on the next load and clearing it there sticks (the product is off
  # the SKU path by then), while the alternative silently uncapped a listing the seller had
  # limited. The backfill runs right after the deploy and empties `uncapped_before_save_ids`.
  def self.restore_cap!(pairs_by_variant_id, uncapped_before_save_ids)
    return [] if pairs_by_variant_id.empty? || uncapped_before_save_ids.empty?

    changed = []
    uncapped_before_save_ids.each do |variant_id|
      sku = pairs_by_variant_id[variant_id]
      next if sku.nil?

      variant = BaseVariant.find_by(id: variant_id)
      next if variant.nil? || variant.max_purchase_count.present?

      variant.update_columns(max_purchase_count: sku.max_purchase_count, updated_at: Time.current)
      changed << variant
    end
    changed
  end

  # Carries the SOLD COUNT from the SKU rows onto the Variant rows during an editor save.
  #
  # This is the one number the editor has no field for. Its cap travels back in the payload,
  # because the presenter now serves the SKU row's number, but the sold count is not editable
  # and never appears in the payload. After this save
  # `Purchase#sync_inventory_counter_caches_on_create` bumps `variant_attribute_ids`, which are
  # Variant rows from here on, so a counter starting at zero would sell the whole stock again
  # on top of what already sold.
  #
  # Takes the larger of the two and never a smaller one: it only ever raises a counter.
  def self.carry_sold_counts!(pairs_by_variant_id)
    return [] if pairs_by_variant_id.empty?

    changed = []
    pairs_by_variant_id.each do |variant_id, sku|
      variant = BaseVariant.find_by(id: variant_id)
      next if variant.nil?

      sold = [variant.sales_count_for_inventory_cache.to_i, sku.sales_count_for_inventory_cache.to_i].max
      next if sold == variant.sales_count_for_inventory_cache.to_i

      variant.update_columns(sales_count_for_inventory_cache: sold, updated_at: Time.current)
      changed << variant
    end
    changed
  end

  # Variants reach their product through the variant category; SKUs carry it on link_id.
  def self.variant_link_id(variant)
    variant.is_a?(Variant) ? variant.variant_category&.link_id : variant.link_id
  end
  private_class_method :variant_link_id
end
