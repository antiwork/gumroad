# frozen_string_literal: true

class CallAvailabilityRule < ApplicationRecord
  belongs_to :call, class_name: "Link"

  validates :day_of_week, inclusion: { in: 0..6 }
  validates :start_time, :end_time, format: { with: /\A(?:[01]\d|2[0-3]):[0-5]\d\z/ }
  validate :end_time_follows_start_time
  validate :belongs_to_call_product

  private
    def end_time_follows_start_time
      return if start_time.blank? || end_time.blank?
      return if end_time == "00:00" && start_time != end_time

      errors.add(:end_time, "must be after the start time") if end_time <= start_time
    end

    def belongs_to_call_product
      errors.add(:call, "must be a call product") if call && call.native_type != Link::NATIVE_TYPE_CALL
    end
end
