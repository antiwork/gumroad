# frozen_string_literal: true

class CallAvailabilityException < ApplicationRecord
  include ExternalId

  belongs_to :call, class_name: "Link"

  validates :date, presence: true, uniqueness: { scope: :call_id }
  validate :belongs_to_call_product

  private
    def belongs_to_call_product
      errors.add(:call, "must be a call product") if call && call.native_type != Link::NATIVE_TYPE_CALL
    end
end
