# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Wishlists::FollowingController, type: :controller, inertia: true do
  let(:user) { create(:user) }

  describe "GET index" do
    before do
      sign_in(user)
    end

    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { Wishlist }
    end

    it "renders Wishlists/Following/Index with Inertia and wishlists the seller is currently following" do
      create(:wishlist, user: user)

      following_wishlist = create(:wishlist)
      create(:wishlist_follower, follower_user: user, wishlist: following_wishlist)

      deleted_follower = create(:wishlist)
      create(:wishlist_follower, follower_user: user, wishlist: deleted_follower, deleted_at: Time.current)

      get :index

      expect(response).to be_successful
      expect(inertia.component).to eq("Wishlists/Following/Index")
      expect(inertia.props[:wishlists]).to contain_exactly(a_hash_including(id: following_wishlist.external_id))
    end

    it "passes the creators the buyer follows, each linking to their store" do
      creator = create(:user)
      create(:active_follower, user: creator, email: user.email, follower_user_id: user.id)
      create(:active_follower, user: create(:user), email: "someone-else@example.com")

      get :index

      expect(response).to be_successful
      expect(inertia.props[:creators]).to eq(
        [
          {
            id: creator.external_id,
            name: creator.name_or_username,
            profile_url: creator.profile_url(recommended_by: "library"),
            avatar_url: creator.avatar_url,
          }
        ]
      )
    end
  end
end
