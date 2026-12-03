# frozen_string_literal: true

class AddCreatedAtIndexToFollowers < ActiveRecord::Migration[8.1]
  INDEX = "index_followers_on_followed_id_and_created_at"

  # Follower::ConfirmRateGate counts one seller's follow requests over the last 30 days on every
  # cold follow form, and none of the existing indexes carry created_at, so the scan walked the
  # seller's entire follow history (GUMROAD-2BA: >120s on the largest accounts). confirmed_at and
  # source ride along so the aggregate is answered from the index alone.
  #
  # Built by hand in production with pt-osc: at this table's size the copy cannot ride a deploy,
  # so there the deploy only records this version.
  def up
    return if Rails.env.production?

    add_index :followers, [:followed_id, :created_at, :source, :confirmed_at], name: INDEX
  end

  def down
    return if Rails.env.production?

    remove_index :followers, name: INDEX
  end
end
