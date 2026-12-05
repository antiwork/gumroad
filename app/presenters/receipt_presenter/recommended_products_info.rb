# frozen_string_literal: true

class ReceiptPresenter::RecommendedProductsInfo
  # It should match the value from ApplicationController#set_recommender_model_name
  MODEL = RecommendedProductsService::MODELS.sample

  def initialize(chargeable, recommendations: true, exclude_product_ids: [])
    @chargeable = chargeable
    @purchaser = chargeable.purchaser
    @recommendations = recommendations
    @exclude_product_ids = exclude_product_ids
  end

  def title
    product_infos = recommendations ? recommended_product_infos : []
    if product_infos.all?(&:co_purchase?)
      "Customers who bought #{receipt_product_ids.size == 1 ? "this item" : "these items"} also bought"
    elsif product_infos.map { _1.product.user_id }.uniq.one?
      "More from this creator"
    else
      "You may also like"
    end
  end

  def products
    return [] unless recommendations

    @_products ||= recommended_product_infos.map do |product_info|
      ProductPresenter.card_for_web(
        product: product_info.product,
        recommended_by: product_info.recommended_by,
        target: product_info.target,
        recommender_model_name: product_info.recommender_model_name,
        affiliate_id: product_info.affiliate_id,
        )
    end
  end

  def present?
    products.present?
  end

  private
    RECOMMENDED_PRODUCTS_LIMIT = 4

    attr_reader :chargeable, :purchaser, :recommendations, :exclude_product_ids

    def receipt_product_ids
      @_receipt_product_ids ||= (bundle_purchases + chargeable.unbundled_purchases).map(&:link_id).uniq
    end

    def bundle_purchases
      chargeable.successful_purchases.select(&:is_bundle_purchase?)
    end

    def recommended_product_infos
      # The receipt's own offer card sits directly above this block, so recommending the very
      # product it offers would show the buyer the same card twice.
      @_recommended_product_infos ||= begin
        fetched = RecommendedProducts::CheckoutService.fetch_for_receipt(
          purchaser:,
          receipt_product_ids:,
          recommender_model_name: MODEL,
          limit: RECOMMENDED_PRODUCTS_LIMIT + exclude_product_ids.size,
        )
        fetched.reject { exclude_product_ids.include?(_1.product.id) }.take(RECOMMENDED_PRODUCTS_LIMIT)
      end
    end
end
