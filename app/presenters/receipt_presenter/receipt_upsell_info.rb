# frozen_string_literal: true

# The seller-chosen second product offered on a receipt (gp#5130). Behind the :receipt_upsell flag.
# Read-only: it touches no charge, payout or purchase state, and the offer is a plain link to the
# product page, so the buyer goes through the normal checkout.
class ReceiptPresenter::ReceiptUpsellInfo
  def initialize(chargeable)
    @chargeable = chargeable
  end

  def present?
    offered_product.present?
  end

  def text
    source_product&.receipt_upsell_text.presence || "You might also like"
  end

  # The offered product's id, so the receipt's recommendation block under the offer card does not
  # recommend the same product again.
  def product_id
    offered_product&.id
  end

  def product
    return unless present?

    @_product ||= ProductPresenter.card_for_web(product: offered_product, compute_description: false, compute_inventory: false)
  end

  private
    attr_reader :chargeable

    def purchases
      @_purchases ||= chargeable.successful_purchases.to_a
    end

    # The first purchased product whose seller configured an offer that is still valid.
    def offered_product
      return @_offered_product if defined?(@_offered_product)

      bought_ids = purchases.map(&:link_id)
      @_offered_product = purchases.lazy.filter_map do |purchase|
        link = purchase.link
        next unless link.receipt_upsell_product_id.present? && Feature.active?(:receipt_upsell, link.user)

        offered = Link.find_by_external_id(link.receipt_upsell_product_id)
        next unless offered && offered.user_id == link.user_id && offered.alive? && offered.published? && !offered.sold_only_as_add_on?
        next if bought_ids.include?(offered.id)

        @_source_product = link
        offered
      end.first
    end

    def source_product
      offered_product
      @_source_product
    end
end
