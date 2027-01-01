# frozen_string_literal: true

# A book that Lulu has to print and mail for one sale. Holds what the buyer bought, so a later change by the seller
# does not reach it. The buyer's name and address stay on the purchase.
class LuluPrintJob < ApplicationRecord
  # Ours: "pending" waits to be sent, "submitting" may have reached Lulu, and "refused" needs a person.
  # Every other status is Lulu's own, in lower case.
  PENDING = "pending"
  SUBMITTING = "submitting"
  REFUSED = "refused"
  UNPAID = "unpaid"
  ERROR = "error"
  REJECTED = "rejected"
  CANCELED = "canceled"
  # Only some carriers tell Lulu that a parcel arrived, so nothing waits for "delivered".
  SHIPPED = %w[shipped delivered].freeze
  # Lulu does not change these any more. It can still print a book after an error.
  ENDED = [*SHIPPED, REJECTED, CANCELED].freeze
  # Lulu cancels a job only before it goes to production.
  CANCELABLE_AT_LULU = [UNPAID, "created", "production_delayed"].freeze
  PRINTING = %w[payment_in_progress production_ready in_production].freeze
  # Lulu makes no copy and charges nothing.
  NOT_PRINTED = [REFUSED, REJECTED, CANCELED].freeze
  MAX_ATTEMPTS = 2
  # How long Lulu waits before it prints, so that a refund in that time costs nothing. Lulu allows up to 2 days.
  PRODUCTION_DELAY = 1.day

  belongs_to :purchase
  belongs_to :base_variant

  scope :cancelable, -> { where(status: CANCELABLE_AT_LULU) }
  scope :underway, -> { where.not(lulu_id: nil).where.not(status: ENDED) }

  before_validation(on: :create) { self.external_id ||= SecureRandom.uuid }
  after_create_commit :process_later

  def process_later = ProcessLuluPrintJobJob.perform_async(id)

  def pending? = status == PENDING
  def submitting? = status == SUBMITTING
  def cancelable_at_lulu? = lulu_id.present? && status.in?(CANCELABLE_AT_LULU)
  def underway? = lulu_id.present? && !status.in?(ENDED)

  # A new job for the same copies, from the same files.
  def try_again!
    self.class.create_with(slice(:quantity, :pod_package_id, :interior_url, :interior_md5, :cover_url, :cover_md5, :shipping_level, :quoted_cost_cents))
        .find_or_create_by!(purchase:, base_variant:, attempt: attempt + 1)
  end
end
