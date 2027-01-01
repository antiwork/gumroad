# frozen_string_literal: true

# Sells copies that Lulu prints. Lulu charges us for each one, so a sale is refused when it does not pay for its copies.
module Purchase::LuluPrinting
  extend ActiveSupport::Concern

  include JsonData

  included do
    has_many :lulu_print_jobs

    # What Lulu prints for this sale: the files and the format as they were when the buyer paid.
    attr_json_data_accessor :lulu_copies

    # A refund saves the sale more than once before it commits. One of the flags says that the seller won a dispute.
    after_commit :process_lulu_print_jobs, on: :update, if: -> { attributes_committed.to_a.intersect?(%w[stripe_refunded chargeback_date flags]) }
  end

  class_methods do
    def lulu_cost_cents = joins_lulu_copies.sum("lulu_print_jobs.quoted_cost_cents")

    # The cost is part of our fee, and a refund gives back its share of the fee.
    def lulu_cost_cents_after_refunds
      refunded_cents = joins_lulu_copies.joins(:refunds).merge(Refund.effective).sum("lulu_print_jobs.quoted_cost_cents * refunds.amount_cents / purchases.price_cents")
      lulu_cost_cents - refunded_cents.round
    end

    private
      # A second attempt at a copy is the same copy.
      def joins_lulu_copies = joins(:lulu_print_jobs).where(lulu_print_jobs: { attempt: 1 })
  end

  # What Lulu charges us for the copies of this sale. It is part of our fee, so it comes out of the seller's share.
  def lulu_cost_cents = lulu_copies.to_a.sum { _1["quoted_cost_cents"] }

  # One for each copy. A copy that Lulu rejected once has a second job.
  def latest_lulu_print_jobs = lulu_print_jobs.sort_by(&:attempt).index_by(&:base_variant_id).values

  # Whether Lulu sends every printed copy of this sale. The seller sends the other books of a bundle, and a copy that
  # Lulu could not print. Nobody sends a copy after a refund.
  def shipped_by_lulu?
    copies = printed_bundle_variant_ids || lulu_print_jobs.map(&:base_variant_id)
    from_lulu = lulu_print_jobs.reject { _1.not_printed? && !chargedback_not_reversed_or_refunded? }.map(&:base_variant_id)
    copies.any? && (copies - from_lulu).empty?
  end

  # Whether Lulu prints the version that was sold. The copies of a bundle's books are on the bundle's purchase.
  def version_printed_by_lulu?
    paid_purchase = is_bundle_product_purchase? ? bundle_purchase : self
    print_jobs = paid_purchase&.lulu_print_jobs.to_a.reject(&:not_printed?)
    print_jobs.any? { _1.base_variant_id.in?(variant_attribute_ids) }
  end

  # Runs again when the payment is known. It can go to the seller's own account, and Pix has a higher fee.
  def validate_lulu_copies_are_paid_for
    return if lulu_copies.blank? || errors.present?

    if charged_using_sellers_own_account?
      refuse_lulu_copies(PurchaseErrorCode::LULU_PAYMENT_ACCOUNT, "The printed copy of #{link.name} can't be bought with this payment method. Try another one.")
    # Stripe refuses a charge that leaves nothing for the seller.
    elsif payment_cents - tax_cents - affiliate_credit_cents < 1
      message = if is_installment_payment
        "The printed copy of #{link.name} can't be bought in installments. Pay in full to get it."
      else
        next_step = if offer_code
          "Remove the discount to buy the printed copy."
        elsif link.customizable_price?
          "Enter a higher amount."
        elsif link.is_bundle?
          "Ask the creator to raise it."
        else
          "Choose another version."
        end
        "We can't print and ship #{link.name} at this price. #{next_step}"
      end
      refuse_lulu_copies(PurchaseErrorCode::LULU_PRICE_TOO_LOW, message)
    end
  end

  private
    def record_lulu_copies
      # Later charges and the gift's receiver belong to a sale that already has its copies.
      return if errors.present? || !is_printed_edition_purchase? || is_test_purchase? || does_not_count_towards_max_purchases

      copies = if link.is_bundle?
        link.printed_bundle_products.map { [_1.variant, quantity * _1.quantity] }
      else
        variant_attributes.map { [_1, quantity] }
      end
      copies.select! { |version, _| version.current_lulu_edition }
      return if copies.empty?

      if is_preorder_authorization
        return refuse_lulu_copies(PurchaseErrorCode::LULU_PREORDER, "The printed copy of #{link.name} can't be preordered. Choose another version.")
      end
      address_error = Lulu::Address.new(self).error
      return refuse_lulu_copies(PurchaseErrorCode::LULU_ADDRESS, address_error) if address_error

      self.lulu_copies = copies.map do |version, copies_count|
        edition = version.current_lulu_edition
        {
          base_variant_id: version.id,
          quantity: copies_count,
          quoted_cost_cents: edition.cost_cents_to(shipping_country_code, quantity: copies_count, zip_code:),
          **edition.slice(:pod_package_id, :interior_url, :interior_md5, :cover_url, :cover_md5),
        }.stringify_keys
      end
    end

    def create_lulu_print_jobs
      lulu_copies&.each do |copy|
        lulu_print_jobs.create_with(shipping_level: Lulu::CostQuoteService::CHEAPEST_SHIPPING_LEVEL, **copy).find_or_create_by!(base_variant_id: copy["base_variant_id"])
      end
    end

    # A refund or a dispute cancels a copy that Lulu has not started. A dispute also changes who pays for one that Lulu did not print.
    def process_lulu_print_jobs
      lulu_print_jobs.each(&:process_later) if lulu_copies.present? && (stripe_refunded? || chargeback_date?)
    end

    def refuse_lulu_copies(error_code, message)
      self.error_code = error_code
      errors.add(:base, message)
    end
end
