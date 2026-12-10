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
  # (follower_user_id), and one written at a checkout or subscribe form under this account's address,
  # which leaves follower_user_id nil. Suspended and deleted creators are left out, the way every
  # public surface scopes them.
  #
  # The email shape needs a CONFIRMED account and matches `email` alone: `form_email` is
  # `unconfirmed_email.presence || email`, and the change-email field writes `unconfirmed_email`
  # before anyone proves they own that address, so matching it would show one person the follows of
  # another. An account that has not confirmed its address proves nothing about it either.
  #
  # The two shapes are read as two separate queries, never one `OR`: `follower_user_id IS NULL` holds
  # most of the table, so MySQL answers a combined `OR` with a `ref_or_null` plan that reads tens of
  # millions of rows per page view (2026-12-09: 31 M rows examined, 90-300 s each, and the latch storm
  # behind the 20:34 outage). Each query below stays on its own index and reads only this account's
  # rows; the merge and the ordering happen here, over a handful of rows.
  def followed_creators
    follows_by_creator = {}
    follow_scopes = [Follower.active.where(follower_user_id: id)]
    follow_scopes << Follower.active.where(follower_user_id: nil, email:) if confirmed?
    follow_scopes.each do |scope|
      scope.where.not(followed_id: id).pluck(:followed_id, :confirmed_at).each do |followed_id, confirmed_at|
        latest = follows_by_creator[followed_id]
        follows_by_creator[followed_id] = confirmed_at if latest.nil? || confirmed_at > latest
      end
    end
    # Same order the SQL had: the most recently confirmed follow first, then by creator id.
    followed_ids = follows_by_creator
                     .sort { |(left_id, left_at), (right_id, right_at)| (right_at <=> left_at).nonzero? || (left_id <=> right_id) }
                     .map(&:first)
    # `with_attached_avatar` loads the attachment and its blob once for the whole list: every
    # caller of this list renders an avatar, and `User#avatar_url` opens with `avatar.attached?`,
    # which is one `active_storage_attachments` query per creator without it.
    creators_by_id = User.alive.not_suspended.with_attached_avatar.where(id: followed_ids).index_by(&:id)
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
