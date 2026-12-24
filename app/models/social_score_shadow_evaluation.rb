# frozen_string_literal: true

# One row per held seller per scan day. Read-only evidence for tuning release
# thresholds — nothing consumes these rows to move money.
class SocialScoreShadowEvaluation < ApplicationRecord
  belongs_to :user

  validates :evaluated_on, presence: true, uniqueness: { scope: :user_id }
  validates :hold_source, presence: true
  validates :score, presence: true
  validates :unpaid_balance_cents, presence: true

  # Rows scored before Instagram left reviews stay stored; an allowlist keeps them out of any reader.
  scope :usable_in_reviews, -> {
    platform = "JSON_UNQUOTE(JSON_EXTRACT(signals, '$.platform'))"
    where("#{platform} IS NULL OR #{platform} IN (?)", SocialConnectVerification::REVIEW_PLATFORMS)
  }
end
