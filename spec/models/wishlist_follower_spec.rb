# frozen_string_literal: true

require "spec_helper"

describe WishlistFollower do
  describe "validations" do
    it "validates uniqueness of follower" do
      wishlist = create(:wishlist)
      user = create(:buyer_user)
      first_follower = create(:wishlist_follower, wishlist:, follower_user: user)

      second_follower = build(:wishlist_follower, wishlist:, follower_user: user)
      expect(second_follower).not_to be_valid
      expect(second_follower.errors.full_messages.sole).to eq("Follower user is already following this wishlist.")

      second_follower.wishlist = create(:wishlist)
      expect(second_follower).to be_valid

      second_follower.wishlist = wishlist
      first_follower.mark_deleted!
      expect(second_follower).to be_valid
    end

    it "prevents a user from following their own wishlist" do
      wishlist = create(:wishlist)
      wishlist_follower = build(:wishlist_follower, wishlist:, follower_user: wishlist.user)
      expect(wishlist_follower).not_to be_valid
      expect(wishlist_follower.errors.full_messages.sole).to eq("You cannot follow your own wishlist.")
    end
  end

  describe "the wishlist follower count" do
    it "moves once up on follow and once down on delete" do
      wishlist = create(:wishlist)
      expect { create(:wishlist_follower, wishlist:) }.to change { wishlist.reload.follower_count }.by(1)

      expect { wishlist.wishlist_followers.sole.mark_deleted! }.to change { wishlist.reload.follower_count }.by(-1)
    end

    it "does not move again when an already deleted follower is deleted a second time" do
      wishlist = create(:wishlist)
      follower = create(:wishlist_follower, wishlist:)
      follower.mark_deleted!

      expect { follower.mark_deleted! }.not_to change { wishlist.reload.follower_count }
    end
  end
end
