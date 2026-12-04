# frozen_string_literal: true

module User::Followers
  extend ActiveSupport::Concern

  included do
    has_many :followers, foreign_key: "followed_id"
  end

  def follower_by_email(email)
    Follower.active.find_by(followed_id: id, email:)
  end

  def followed_by?(email)
    follower_by_email(email).present?
  end

  def following
    Follower.includes(:user)
            .active
            .where(email: form_email)
            .where.not(followed_id: id)
            .map { |follower| { external_id: follower.external_id, creator: follower.user } }
  end

  # The creators this account follows, newest follow first. The Library's Following tab lists them
  # so a buyer can reach a creator's store without having bought from them.
  #
  # Two shapes of row count as a follow of this account: one written while the visitor was signed in
  # (follower_user_id), and one written at a checkout or subscribe form under one of this account's
  # addresses, which leaves follower_user_id nil. Suspended and deleted creators are left out, the
  # way every public surface scopes them.
  def followed_creators
    followed_ids = Follower.active
                            .where(follower_user_id: id)
                            .or(Follower.active.where(follower_user_id: nil, email: [email, form_email].compact_blank.uniq))
                            .where.not(followed_id: id)
                            .group(:followed_id)
                            .order(Arel.sql("MAX(followers.confirmed_at) DESC"), :followed_id)
                            .pluck(:followed_id)
    creators_by_id = User.alive.not_suspended.where(id: followed_ids).index_by(&:id)
    followed_ids.filter_map { |followed_id| creators_by_id[followed_id] }
  end

  def add_follower(email, options = {})
    follower_attributes = options.dup
    logged_in_user = follower_attributes.delete(:logged_in_user)
    waitlist_product = follower_attributes.delete(:waitlist_product)

    Follower::CreateService.perform(
      followed_user: self,
      follower_email: email,
      follower_attributes:,
      logged_in_user:,
      waitlist_product:,
    )
  end
end
