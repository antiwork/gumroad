# frozen_string_literal: true

# One mail we sent to a seller about their own account (gp#5666).
#
# The plan caps lifecycle mail at one message per seller per 30 days and three per dormancy cycle
# (gp#5125, section 4). Neither number can be read off seller_lifecycle_daily: its
# last_installment_sent_at is the seller's own last post to their audience, so a seller who mailed
# their list yesterday would look "recently mailed" to us and one we mailed every week would look
# untouched. So we record our own sends here and read the cap off this table.
class LifecycleEmailDelivery < ApplicationRecord
  # The monthly variant of the Monday weekly update.
  DORMANT_UPDATE = "dormant_update"
  # The monthly ask to add a payment account.
  PAYMENT_REMINDER = "payment_reminder"
  KINDS = [DORMANT_UPDATE, PAYMENT_REMINDER].freeze

  MIN_DAYS_BETWEEN_SENDS = 30
  PER_CYCLE_CAP = 3

  belongs_to :user

  validates :kind, inclusion: { in: KINDS }
  validates :sent_on, presence: true

  scope :for_kind, ->(kind) { where(kind:) }

  # Dormancy cycles are delimited by the last sale: a seller who sells again leaves the relaunchable
  # states and comes back to them later as a new cycle, so the anchor is the last_sale_at the row
  # carried when we wrote it. A row written before a sale stops counting towards the new cycle.
  def self.sent_within?(user_id:, kind:, now: Time.current)
    for_kind(kind).where(user_id:).where("created_at >= ?", now - MIN_DAYS_BETWEEN_SENDS.days).exists?
  end

  # For mail on a calendar schedule: 30 days is longer than February, so the rolling window above
  # would skip the March run.
  def self.sent_this_month?(user_id:, kind:, now: Time.current)
    for_kind(kind).where(user_id:, sent_on: now.to_date.all_month).exists?
  end

  def self.count_in_cycle(user_id:, kind:, cycle_anchor_at:)
    scope = for_kind(kind).where(user_id:)
    scope = cycle_anchor_at.present? ? scope.where(cycle_anchor_at:) : scope.where(cycle_anchor_at: nil)
    scope.count
  end

  # True when this call wrote the row. A duplicate on the same day raises RecordNotUnique, which is
  # another run of the monthly pass getting there first: that is a "too soon", not an error.
  def self.record!(user_id:, kind:, now: Time.current, cycle_anchor_at: nil)
    create!(user_id:, kind:, sent_on: now.to_date, cycle_anchor_at:, created_at: now, updated_at: now)
    true
  rescue ActiveRecord::RecordNotUnique
    false
  end
end
