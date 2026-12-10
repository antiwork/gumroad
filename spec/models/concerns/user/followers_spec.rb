# frozen_string_literal: true

require "spec_helper"

describe User::Followers do
  describe "#following" do
    let(:following_user) { create(:user, email: "follower@example.com") }
    let(:not_following_user) { create(:user) }
    let(:creator_one) { create(:user) }
    let(:creator_two) { create(:user) }
    let!(:following_relationship_one) { create(:active_follower, user: creator_one, email: "follower@example.com") }
    let!(:following_relationship_two) { create(:active_follower, user: creator_one, email: "different@example.com", follower_user_id: following_user.id) }
    let!(:following_relationship_three) { create(:deleted_follower, email: "follower@example.com") }
    let!(:following_relationship_four) { create(:active_follower, user: creator_two, email: "follower@example.com") }
    let!(:following_relationship_five) { create(:active_follower, user: following_user, email: "follower@example.com") }

    it "returns users being followed" do
      expect(following_user.following).to match_array([
                                                        { external_id: following_relationship_one.external_id, creator: creator_one },
                                                        { external_id: following_relationship_four.external_id, creator: creator_two },
                                                      ])
      expect(not_following_user.following).to match_array([])
    end
  end

  describe "#followed_creators" do
    let(:buyer) { create(:user, email: "buyer@example.com") }

    it "returns the creators the buyer follows, newest follow first" do
      older_creator = create(:user)
      newer_creator = create(:user)
      create(:active_follower, user: older_creator, email: buyer.email, follower_user_id: buyer.id, confirmed_at: 2.days.ago)
      create(:active_follower, user: newer_creator, email: "another@example.com", follower_user_id: buyer.id, confirmed_at: 1.hour.ago)

      expect(buyer.followed_creators).to eq([newer_creator, older_creator])
    end

    it "counts a follow made at checkout under one of the buyer's addresses, which has no follower_user_id" do
      creator = create(:user)
      create(:active_follower, user: creator, email: buyer.email, follower_user_id: nil)

      expect(buyer.followed_creators).to eq([creator])
    end

    it "lists a creator once when two of the buyer's addresses follow them" do
      creator = create(:user)
      create(:active_follower, user: creator, email: buyer.email, follower_user_id: buyer.id)
      create(:active_follower, user: creator, email: "second@example.com", follower_user_id: buyer.id)

      expect(buyer.followed_creators).to eq([creator])
    end

    it "leaves out unconfirmed follows, another buyer's follows, and the buyer's own account" do
      creator = create(:user)
      create(:follower, user: creator, email: buyer.email, follower_user_id: buyer.id)
      create(:active_follower, user: create(:user), email: "someone-else@example.com")
      create(:active_follower, user: buyer, email: buyer.email, follower_user_id: buyer.id)

      expect(buyer.followed_creators).to eq([])
    end

    it "ignores an address the account has only claimed and not confirmed" do
      victim = create(:user, email: "victim@example.com")
      creator = create(:user)
      create(:active_follower, user: creator, email: victim.email, follower_user_id: nil)
      buyer.update!(unconfirmed_email: victim.email)

      expect(buyer.reload.followed_creators).to eq([])
    end

    it "ignores checkout follows for an account that has not confirmed its own address" do
      unconfirmed_buyer = create(:unconfirmed_user, email: "unconfirmed@example.com")
      creator = create(:user)
      create(:active_follower, user: creator, email: unconfirmed_buyer.email, follower_user_id: nil)

      expect(unconfirmed_buyer.followed_creators).to eq([])
    end

    it "loads the creators' avatars in a fixed number of queries, however many creators there are" do
      row_queries = /FROM `(users|active_storage_attachments|active_storage_blobs)`/
      create(:active_follower, user: create(:user), email: buyer.email, follower_user_id: buyer.id)
      one_creator = count_queries(matching: row_queries) { User.find(buyer.id).followed_creators.map(&:avatar_url) }

      2.times { create(:active_follower, user: create(:user), email: buyer.email, follower_user_id: buyer.id) }

      expect(count_queries(matching: row_queries) { User.find(buyer.id).followed_creators.map(&:avatar_url) }).to eq(one_creator)
    end

    it "ranks a creator followed both signed in and at checkout by the later confirmation" do
      creator = create(:user)
      create(:active_follower, user: creator, email: buyer.email, follower_user_id: nil, confirmed_at: 3.days.ago)
      create(:active_follower, user: creator, email: "another@example.com", follower_user_id: buyer.id, confirmed_at: 1.hour.ago)
      older_creator = create(:user)
      create(:active_follower, user: older_creator, email: buyer.email, follower_user_id: buyer.id, confirmed_at: 2.days.ago)

      expect(buyer.followed_creators).to eq([creator, older_creator])
    end

    it "breaks a tie on the same confirmation time by creator id, oldest id first" do
      confirmed_at = 1.hour.ago.change(usec: 0)
      newer_creator = create(:user)
      older_creator = create(:user)
      create(:active_follower, user: newer_creator, email: buyer.email, follower_user_id: buyer.id, confirmed_at:)
      create(:active_follower, user: older_creator, email: buyer.email, follower_user_id: buyer.id, confirmed_at:)

      expect(buyer.followed_creators).to eq([older_creator, newer_creator].sort_by(&:id))
    end

    it "reads each follow shape with its own indexed query, never one OR across both" do
      create(:active_follower, user: create(:user), email: buyer.email, follower_user_id: buyer.id)
      follower_sql = []
      counter = lambda do |*, payload|
        next if %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached]
        follower_sql << payload[:sql] if payload[:sql].include?("FROM `followers`")
      end
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { buyer.followed_creators }

      expect(follower_sql.size).to eq(2)
      expect(follower_sql).to include(match(/`followers`.`follower_user_id` = \d+/))
      expect(follower_sql).to include(match(/`followers`.`follower_user_id` IS NULL AND `followers`.`email` = /))
      expect(follower_sql.join(" ")).not_to include(" OR ")
    end

    it "leaves out suspended and deleted creators" do
      suspended_creator = create(:user, user_risk_state: "suspended_for_tos_violation")
      deleted_creator = create(:user, deleted_at: Time.current)
      create(:active_follower, user: suspended_creator, email: buyer.email, follower_user_id: buyer.id)
      create(:active_follower, user: deleted_creator, email: buyer.email, follower_user_id: buyer.id)

      expect(buyer.followed_creators).to eq([])
    end
  end

  describe "#follower_by_email" do
    it "returns the active follower matching the provided email" do
      user = create(:user)

      active_follower = create(:active_follower, user:)
      expect(user.follower_by_email(active_follower.email)).to eq(active_follower)

      unconfirmed_follower = create(:follower, user:)
      expect(user.follower_by_email(unconfirmed_follower.email)).to eq(nil)

      deleted_follower = create(:deleted_follower, user:)
      expect(user.follower_by_email(deleted_follower.email)).to eq(nil)
    end
  end

  describe "#followed_by?" do
    it "returns true if user has confirmed follower with that email" do
      user = create(:user)
      active_follower = create(:active_follower, user:)
      expect(user.followed_by?(active_follower.email)).to eq(true)
      unconfirmed_follower = create(:follower, user:)
      expect(user.followed_by?(unconfirmed_follower.email)).to eq(false)
      deleted_follower = create(:deleted_follower, user:)
      expect(user.followed_by?(deleted_follower.email)).to eq(false)
    end
  end

  describe "#add_follower" do
    let(:followed_user) { create(:user) }
    let(:follower_email) { "follower@example.com" }
    let(:logged_in_user) { create(:user, email: follower_email) }
    let(:follow_source) { "welcome-greeter" }

    it "calls Follower::CreateService and returns the follower object" do
      expect(Follower::CreateService).to receive(:perform).with(
        followed_user:,
        follower_email:,
        follower_attributes: { source: follow_source },
        logged_in_user:,
        waitlist_product: nil
      ).and_call_original
      follower = followed_user.add_follower(follower_email, source: follow_source, logged_in_user:)
      expect(follower).to be_kind_of(Follower)
    end

    it "updates source when the user is already following the same creator using the same email" do
      follower = create(:active_follower, user: followed_user, email: follower_email, follower_user_id: logged_in_user.id, source: Follower::From::FOLLOW_PAGE)

      expect do
        followed_user.add_follower(follower_email, source: Follower::From::CSV_IMPORT)
      end.to change { follower.reload.source }.from(Follower::From::FOLLOW_PAGE).to(Follower::From::CSV_IMPORT)
    end
  end
end
