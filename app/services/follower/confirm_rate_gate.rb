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
  # Below this, but still at or above MIN_CONFIRM_RATE, the form stays open and a seller we do not
  # review is warned that it may pause (FollowFormPauseWarningJob), so the seller hears it from us
  # before a reader tells them the form is shut. Ring accounts sat far below both lines.
  WARN_CONFIRM_RATE = 0.40
  CACHE_TTL = 10.minutes
  # The aggregate reads one seller's whole follow history filtered to a window, inside a public,
  # unauthenticated request. Bounded the way AffiliateEarningsCache is: the database aborts it
  # instead of holding a web worker until Rack::Timeout kills the request. A statement the database
  # gave up on says nothing about whether anyone is harvesting addresses, so the gate stays OPEN.
  STATEMENT_TIMEOUT_MS = 2_000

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
    status == :closed
  end

  def warning?
    status == :warning
  end

  # Closed, or open only because old requests left the window while the rate is still too low: a few
  # more unconfirmed requests would close the form again.
  def closed_or_about_to_close?
    s = stats
    s.requests >= MIN_REQUESTS / 2 && s.rate < MIN_CONFIRM_RATE
  end

  # One read of the stats for both questions: :closed, :warning or :open.
  def status
    s = stats
    return :open if s.requests < MIN_REQUESTS
    return :closed if s.rate < MIN_CONFIRM_RATE
    return :warning if s.rate < WARN_CONFIRM_RATE
    :open
  end

  # Follows a seller imports from a CSV are confirmed on import and never mailed, so they
  # say nothing about the form. `source` is nullable, and `!=` alone would drop NULL rows.
  def stats
    Rails.cache.fetch(cache_key, expires_in: CACHE_TTL) { windowed_stats }
  rescue ActiveRecord::QueryAborted
    # MySQL reports the MAX_EXECUTION_TIME abort as error 3024 (StatementTimeout) and a
    # connection-level cancellation as QueryCanceled; both descend from QueryAborted and both mean
    # the same thing here. Nothing is cached, so the next request pays a bounded attempt again
    # rather than the seller's follow form staying down.
    Rails.logger.warn("Follower::ConfirmRateGate cut off after #{STATEMENT_TIMEOUT_MS}ms for seller #{@seller.id}")
    Stats.new(0, 0)
  end

  # Counts from the database and refreshes the cache. Raises when the count is cut off, for a caller
  # that must not read "could not count" as "open".
  def recount!
    Rails.cache.fetch(cache_key, expires_in: CACHE_TTL, force: true) { windowed_stats }
  end

  def self.cache_key_for(seller_id) = "follower_confirm_rate_gate:v1:#{seller_id}"

  private
    def cache_key = self.class.cache_key_for(@seller.id)

    def windowed_stats
      now = Time.current
      requests, confirmed = Follower.unscoped
        .where(followed_id: @seller.id, created_at: (now - WINDOW)..(now - SETTLE_TIME))
        .where("followers.source IS NULL OR followers.source != ?", Follower::From::CSV_IMPORT)
        .pick(Arel.sql("/*+ MAX_EXECUTION_TIME(#{STATEMENT_TIMEOUT_MS}) */ " \
                       "COUNT(*), COALESCE(SUM(followers.confirmed_at IS NOT NULL), 0)"))
      Stats.new(requests.to_i, confirmed.to_i)
    end
end
