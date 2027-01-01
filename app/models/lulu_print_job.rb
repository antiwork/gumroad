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
  # Lulu charges our card after the production delay, so a job that is unpaid for longer means that it could not.
  UNPAID_LIMIT = PRODUCTION_DELAY * 3

  belongs_to :purchase
  belongs_to :base_variant

  scope :cancelable, -> { where(status: CANCELABLE_AT_LULU) }
  scope :underway, -> { where.not(lulu_id: nil).where.not(status: ENDED) }

  before_validation(on: :create) { self.external_id ||= SecureRandom.uuid }
  after_create_commit :process_later
  after_update :settle_cost!, if: :saved_change_to_status?

  # Lulu keeps the name and address of a parcel, and its API can't delete them. So the erasure of a buyer's data names
  # these jobs for the person who asks Lulu by mail. The job of a gift is on the giver's purchase.
  def self.external_cleanup_for(purchase_ids)
    given_purchase_ids = Gift.where(giftee_purchase_id: purchase_ids).pluck(:gifter_purchase_id)
    lulu_ids = where(purchase_id: purchase_ids + given_purchase_ids).where.not(lulu_id: nil).pluck(:lulu_id)
    "Lulu (print jobs #{lulu_ids.join(", ")})" if lulu_ids.any?
  end

  def process_later = ProcessLuluPrintJobJob.perform_async(id)

  def pending? = status == PENDING
  def submitting? = status == SUBMITTING
  def cancelable_at_lulu? = lulu_id.present? && status.in?(CANCELABLE_AT_LULU)
  def underway? = lulu_id.present? && !status.in?(ENDED)
  def not_printed? = status.in?(NOT_PRINTED)
  def stuck? = status == ERROR || (status == UNPAID && submitted_at < UNPAID_LIMIT.ago)

  # A new job for the same copies, from the same files.
  def try_again!
    self.class.create_with(slice(:quantity, :pod_package_id, :interior_url, :interior_md5, :cover_url, :cover_md5, :shipping_level, :quoted_cost_cents))
        .find_or_create_by!(purchase:, base_variant:, attempt: attempt + 1)
  end

  # The seller paid for the copy with the sale, and gets the cost back when Lulu does not print it.
  def settle_cost!
    with_lock do
      difference_cents = cost_to_return_cents - returned_cost_cents
      next if difference_cents.zero?

      reason = "Lulu's cost of a copy that was not printed, sale #{purchase.external_id}"
      Credit.create_for_credit!(user: purchase.seller, amount_cents: difference_cents, crediting_user: User.find(GUMROAD_ADMIN_ID), reason:, notify: false)
      update!(returned_cost_cents: returned_cost_cents + difference_cents)
    end
  end

  private
    def cost_to_return_cents
      return 0 if !not_printed? || self.class.exists?(purchase:, base_variant:, attempt: (attempt + 1)..)

      # The seller pays the cost as part of our fee. A refund for fraud gives the fee back and any other refund keeps
      # it. A dispute that stands gives it back for the part of the sale that was not refunded before.
      sale = purchase.reload
      refunds = sale.refunds.effective
      paid_cents = sale.chargedback_not_reversed? ? refunds.not_is_for_fraud.sum(:amount_cents) : sale.price_cents - refunds.is_for_fraud.sum(:amount_cents)
      (quoted_cost_cents * paid_cents / sale.price_cents.to_f).round
    end
end
