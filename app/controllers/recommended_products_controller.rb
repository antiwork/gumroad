# frozen_string_literal: true

class RecommendedProductsController < ApplicationController
  # The More-like-this editor block asks for 3, so that is the fallback for a `limit` that is not a
  # single integer.
  DEFAULT_LIMIT = 3

  def index
    product_infos = fetch_recommended_product_infos
    results = product_infos.map do |product_info|
      ProductPresenter.card_for_web(
        product: product_info.product,
        request:,
        recommended_by: product_info.recommended_by,
        target: product_info.target,
        recommender_model_name: product_info.recommender_model_name,
        affiliate_id: product_info.affiliate_id,
      ).merge(co_purchase: product_info.co_purchase?)
    end
    render json: results
  end

  private
    def cart_product_ids
      # An id that fails to decrypt decrypts to nil, and the recommendation service needs integers.
      Array(params[:cart_product_ids]).filter_map { ObfuscateIds.decrypt(_1) }
    end

    def limit
      # A non-scalar `limit` (an array or a hash from a duplicated field) is not one to honour.
      @_limit ||= begin
        requested = Integer(params.require(:limit), 10, exception: false)
        requested.nil? || requested <= 0 ? DEFAULT_LIMIT : requested
      end
    end

    def fetch_recommended_product_infos
      args = {
        purchaser: logged_in_user,
        cart_product_ids:,
        recommender_model_name: session[:recommender_model_name],
        limit:,
        recommendation_type: params[:recommendation_type],
      }
      RecommendedProducts::CheckoutService.fetch_for_cart(**args)
    end
end
