# frozen_string_literal: true

# A book that Lulu has to print and mail for one sale. Holds what the buyer bought, so a later change by the seller
# does not reach it. The buyer's name and address stay on the purchase.
class LuluPrintJob < ApplicationRecord
  # Ours: "pending" waits to be sent, "submitting" may have reached Lulu, and "refused" needs a person.
  # Every other status is Lulu's own, in lower case.
  PENDING = "pending"
  SUBMITTING = "submitting"
  REFUSED = "refused"
  CANCELED = "canceled"
  # Lulu cancels a job only before it goes to production.
  CANCELABLE_AT_LULU = %w[created unpaid production_delayed].freeze
  # How long Lulu waits before it prints, so that a refund in that time costs nothing. Lulu allows up to 2 days.
  PRODUCTION_DELAY = 1.day

  belongs_to :purchase
  belongs_to :base_variant

  # The status we have can be old, so only jobs that Lulu may still hold back are worth a try.
  scope :cancelable, -> { where(status: CANCELABLE_AT_LULU, submitted_at: (PRODUCTION_DELAY * 3).ago..) }

  before_validation(on: :create) { self.external_id ||= SecureRandom.uuid }
  after_create_commit :process_later

  def process_later = ProcessLuluPrintJobJob.perform_async(id)

  def pending? = status == PENDING
  def submitting? = status == SUBMITTING
  def cancelable_at_lulu? = lulu_id.present? && status.in?(CANCELABLE_AT_LULU)
end
