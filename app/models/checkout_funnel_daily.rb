# frozen_string_literal: true

class CheckoutFunnelDaily < ApplicationRecord
  # Days are UTC. A visit is judged abandoned 24 hours after the last visit, so a day is final only
  # after the next UTC day has also ended and the rollup has re-run.
  def self.provisional?(date, now: Time.current)
    date >= now.utc.to_date - 1
  end
end
