# frozen_string_literal: true

class Wishlists::FollowingController < ApplicationController
  include MobileAppWebView

  enable_mobile_app_web_view only: :index

  before_action :authenticate_user!
  after_action :verify_authorized

  layout "inertia"

  def index
    authorize Wishlist

    set_meta_tag(title: "Following")
    wishlists_props = WishlistPresenter.library_props(
      wishlists: current_seller.alive_following_wishlists,
      is_wishlist_creator: false
    )

    render inertia: "Wishlists/Following/Index", props: {
      wishlists: wishlists_props,
      # Follows belong to the buyer's own account, not to the seller account currently selected.
      creators: FollowedCreatorsPresenter.library_props(creators: logged_in_user.followed_creators),
    }
  end
end
