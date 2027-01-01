# frozen_string_literal: true

class CreatorContactingCustomersEmailInfo < EmailInfo
  EMAIL_INFO_TYPE = "creator_contacting_customers"

  validates_presence_of :installment

  scope :sent_to_customer, -> { where(state: %w[sent delivered opened]) }
  scope :with_delivery_time, -> { where("email_infos.sent_at IS NOT NULL OR email_infos.delivered_at IS NOT NULL OR email_infos.opened_at IS NOT NULL") }
end
