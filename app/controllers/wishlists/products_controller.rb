# frozen_string_literal: true

class Wishlists::ProductsController < ApplicationController
  before_action :authenticate_user!, except: :index
  after_action :verify_authorized, except: :index

  def index
    # Public and unauthenticated, addressed by an id the app itself renders on a card: a wishlist the
    # owner deleted must read as gone here instead of serving its products under a 404 page.
    wishlist = Wishlist.alive.find_by_external_id!(params[:wishlist_id])

    render json: WishlistPresenter.new(wishlist:).public_items(request:, pundit_user:, page: public_page_param)
  end

  def create
    wishlist = current_seller.wishlists.find_by_external_id!(params[:wishlist_id])

    authorize wishlist
    authorize WishlistProduct

    attributes = permitted_attributes(WishlistProduct)
    product = Link.find_by_external_id!(attributes.delete(:product_id))
    if product.user.hides_wishlist_button?
      return render json: { error: "This product can't be added to a wishlist." }, status: :unprocessable_entity
    end

    option_id = attributes.delete(:option_id)
    variant = option_id.presence && product.variants_or_skus.find_by_external_id!(option_id)

    wishlist_product = wishlist.alive_wishlist_products
      .find_or_initialize_by(product:, variant:, recurrence: attributes.delete(:recurrence))

    if wishlist_product.update(attributes)
      if wishlist.wishlist_followers.alive.exists?
        SendWishlistUpdatedEmailsJob.perform_in(8.hours, wishlist.id, wishlist.wishlist_products_for_email.pluck(:id))
      end
      head :created
    else
      render json: { error: wishlist_product.errors.full_messages.first }, status: :unprocessable_entity
    end
  end

  def destroy
    wishlist_product = WishlistProduct.alive.find_by_external_id!(params[:id])

    authorize wishlist_product

    wishlist_product.mark_deleted!

    head :no_content
  end

  private
    # The page number is a scalar in the URLs the app builds, and this endpoint is public, so a
    # non-numeric value ("abc", "0", "-1") and an array- or hash-shaped param both arrive from
    # crawlers and hand-edited links. Pagy raises Pagy::VariableError for any page below 1 and
    # `overflow: :empty_page` rescues only Pagy::OverflowError, so both shapes 500ed. Clamp a
    # scalar to 1 and treat any other shape as page 1.
    def public_page_param
      page = params[:page]
      page.is_a?(String) || page.is_a?(Integer) ? [page.to_i, 1].max : 1
    end
end
