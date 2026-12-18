# frozen_string_literal: true

module Product::CreationLimit
  extend ActiveSupport::Concern

  # `next_slot_at` is set only when nothing remains and a slot will free up.
  Quota = Data.define(:limit, :remaining, :next_slot_at)

  DAILY_PRODUCT_CREATION_LIMIT = 10
  COMPLIANT_DAILY_PRODUCT_CREATION_LIMIT = 100

  included do
    validate :validate_daily_product_creation_limit, on: :create
  end

  class_methods do
    def bypass_product_creation_limit
      previous = product_creation_limit_bypassed?
      self.product_creation_limit_bypassed = true
      yield
    ensure
      self.product_creation_limit_bypassed = previous
    end

    def product_creation_limit_bypassed?
      ActiveSupport::IsolatedExecutionState[ISOLATED_EXECUTION_STATE_KEY]
    end

    # What is left of the user's rolling 24-hour allowance, or nil when no limit applies to them.
    def product_creation_quota(user)
      return if Rails.env.development? || product_creation_limit_bypassed? || user.blank? || user.is_team_member?

      # Deleted products free their place: the delete-and-recreate risk is accepted.
      # The updated_at bound filters nothing, since no row is updated before it is created: it lets
      # MySQL use the (user_id, updated_at) index. Whole seconds, as created_at stores no fraction.
      window = (1.day.ago.change(usec: 0)..)
      created_ats = user.links.where(created_at: window, updated_at: window, deleted_at: nil).order(:created_at).pluck(:created_at)
      default_limit = user.compliant? ? COMPLIANT_DAILY_PRODUCT_CREATION_LIMIT : DAILY_PRODUCT_CREATION_LIMIT
      limit = user.daily_product_creation_limit || default_limit
      remaining = [limit - created_ats.size, 0].max
      # A zero quota frees no slot, so there is no reset time to name.
      next_slot_at = created_ats[created_ats.size - limit] + 1.day if remaining.zero? && limit.positive?
      Quota.new(limit:, remaining:, next_slot_at:)
    end

    private
      def product_creation_limit_bypassed=(value)
        ActiveSupport::IsolatedExecutionState[ISOLATED_EXECUTION_STATE_KEY] = value
      end
  end

  private
    ISOLATED_EXECUTION_STATE_KEY = :gumroad_bypass_product_creation_limit

    def validate_daily_product_creation_limit
      quota = self.class.product_creation_quota(user)
      return if quota.nil? || quota.remaining.positive?

      message = "Sorry, you can only create #{quota.limit} products per day."
      message += " You can create another product after #{format_next_slot(quota.next_slot_at)}." if quota.next_slot_at
      # The symbol names this refusal for code that must not read the message.
      errors.add(:base, :daily_creation_limit, message:)
    end

    def format_next_slot(time)
      # Round up: the message names whole minutes, and the slot is still taken until the exact second passes.
      time = time.change(sec: 0) + 1.minute unless time == time.change(sec: 0)
      zone = ActiveSupport::TimeZone[user.timezone.to_s] || Time.zone
      time.in_time_zone(zone).strftime("%B %-d at %-l:%M %p %Z")
    end
end
