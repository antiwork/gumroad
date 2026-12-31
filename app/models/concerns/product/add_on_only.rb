# frozen_string_literal: true

# A product the seller only sells next to another one. The seller's own upsells that offer it decide
# which products those are.
module Product::AddOnOnly
  extend ActiveSupport::Concern

  def sold_only_as_add_on?
    add_on_only? && Feature.active?(:add_on_only_products, user)
  end

  # Calls can't be offered in an upsell, and a coffee page has no product to add.
  def can_be_sold_only_as_add_on?
    [Link::NATIVE_TYPE_CALL, Link::NATIVE_TYPE_COFFEE].exclude?(native_type) && Feature.active?(:add_on_only_products, user)
  end

  # Another add-on doesn't count, or two of them would sell each other. Checkout drops archived
  # products from a saved cart, so they don't count either.
  def main_products
    # A preorder only authorizes a future payment. It cannot cover an add-on due now.
    products = user.products.alive.not_archived.not_draft.not_add_on_only.not_is_in_preorder_state.where.not(id:)
    return products if offered_with_any_product?

    products.where(id: offers_as_add_on.joins(:selected_products).select("upsells_selected_products.selected_product_id"))
  end

  def sold_with_props
    any = offered_with_any_product?
    available = main_products.order(:id).lazy.reject { _1.remaining_for_sale_count(use_loaded_counts: true) == 0 }
    {
      any: any && available.any?,
      products: any ? [] : available.map { { name: _1.name, url: _1.long_url } }.to_a,
    }
  end

  def checkout_sold_with_props
    any = offered_with_any_product?
    { any:, permalinks: any ? [] : main_products.pluck(:unique_permalink) }
  end

  # `permalinks`: the other products of the same order.
  def available_as_add_on?(permalinks:, buyer: nil, browser_guid: nil, accepted_offer: nil)
    accepted_offer&.sells_alone?(self) || main_products.exists?(unique_permalink: permalinks) || main_product_bought?(buyer:, browser_guid:)
  end

  # Lets a buyer come back for the add-on, for example when only its payment failed. A typed email
  # address doesn't prove who is buying, so a guest is known by the browser alone.
  def main_product_bought?(buyer: nil, browser_guid: nil)
    return false if buyer.nil? && browser_guid.blank?

    purchases = Purchase.where(purchaser_id: buyer.id) if buyer
    if browser_guid.present?
      # A shared browser cannot transfer a signed-in buyer's purchases to someone else.
      guest = Purchase.where(browser_guid:, purchaser_id: nil)
      purchases = buyer ? purchases.or(guest) : guest
    end
    purchases = purchases.where(seller_id: user_id)
    main_products.where(id: purchases.distinct.pluck(:link_id)).ids.each_slice(Cart::PURCHASE_LOOKUP_IN_LIST_BATCH_SIZE).any? do |ids|
      Cart.owned_purchases(ids).merge(purchases).where.not(purchase_state: "preorder_authorization_successful").exists?
    end
  end

  private
    def offers_as_add_on
      Upsell.available_to_customers.cross_sell.where(product_id: id, seller_id: user_id)
    end

    def offered_with_any_product?
      offers_as_add_on.exists?(universal: true)
    end
end
