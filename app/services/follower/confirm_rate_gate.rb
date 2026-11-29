# frozen_string_literal: true

# Closes the follow form to sellers whose follow requests almost nobody confirms.
#
# Every follow request makes Gumroad send "Please confirm your follow request" from our
# own domain to whatever address was typed in. Harvest rings script the form with
# third-party addresses and dress the profile up as a loan or approval notice, so our
# mail carries their lure. The CAPTCHA (FollowRecaptcha) and the suspended-account check
# slow them down; they keep going because nothing looks at whether anyone wanted the mail.
#
# The confirm rate answers that. A person who typed their own address clicks the link,
# so a real creator's requests mostly confirm. Harvested addresses never asked, so ring
# accounts measured 3.9%-10.1% confirmed (gumroad-private#1465). Below MIN_CONFIRM_RATE,
# over at least MIN_REQUESTS recent requests, the seller can no longer make us send it.
#
# A seller that trips the gate and has never sold is queued for risk review by
# FlagFollowHarvesterJob: it may exist only to make us send mail.
class Follower::ConfirmRateGate
  WINDOW = 30.days
  # Requests younger than this have not had a fair chance to be confirmed yet.
  SETTLE_TIME = 1.hour
  # Fewer requests than this cannot produce a meaningful rate.
  MIN_REQUESTS = 100
  MIN_CONFIRM_RATE = 0.25
  CACHE_TTL = 10.minutes

  Stats = Struct.new(:requests, :confirmed) do
    def rate
      requests.zero? ? 1.0 : confirmed.fdiv(requests)
    end
  end

  def self.closed_for?(seller)
    new(seller).closed?
  end

  def initialize(seller)
    @seller = seller
  end

  def closed?
    s = stats
    s.requests >= MIN_REQUESTS && s.rate < MIN_CONFIRM_RATE
  end

  # Follows a seller imports from a CSV are confirmed on import and never mailed, so they
  # say nothing about the form. `source` is nullable, and `!=` alone would drop NULL rows.
  def stats
    Rails.cache.fetch(cache_key, expires_in: CACHE_TTL) do
      now = Time.current
      requests, confirmed = Follower.unscoped
        .where(followed_id: @seller.id, created_at: (now - WINDOW)..(now - SETTLE_TIME))
        .where("followers.source IS NULL OR followers.source != ?", Follower::From::CSV_IMPORT)
        .pick(Arel.sql("COUNT(*), COALESCE(SUM(followers.confirmed_at IS NOT NULL), 0)"))
      Stats.new(requests.to_i, confirmed.to_i)
    end
  end

  def self.cache_key_for(seller_id) = "follower_confirm_rate_gate:v1:#{seller_id}"

  private
    def cache_key = self.class.cache_key_for(@seller.id)
end
