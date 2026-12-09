# frozen_string_literal: true

module Purchase::Reviews
  extend ActiveSupport::Concern

  included do
    COUNTS_REVIEWS_STATES = %w[successful gift_receiver_purchase_successful not_charged]

    has_one :product_review
    after_save :update_product_review_stat

    # Important: The logic needs to be the same as the one in `#allows_review_to_be_counted?`
    scope :allowing_reviews_to_be_counted, -> {
      where(purchase_state: COUNTS_REVIEWS_STATES).
        exclude_not_charged_except_free_trial.
        not_fully_refunded.
        not_partially_refunded_bundle_product_purchase.
        not_chargedback.
        not_subscription_or_original_purchase.
        not_is_gift_sender_purchase.
        not_should_exclude_product_review.
        not_access_revoked_or_is_paid.
        not_is_commission_completion_purchase
    }
  end

  def original_product_review
    review_owner_purchase&.product_review
  end

  # The purchase the review row hangs off. Normally the original subscription purchase, so every
  # renewal shares one review. Two gift shapes break that walk:
  #
  # - A gift sender never reviews; the recipient's linked purchase owns it.
  # - A gift recipient of a MEMBERSHIP has a `subscription_id` of its own, and the subscription's
  #   original purchase is the SENDER's row, which can never be reviewed
  #   (`not_is_gift_sender_purchase`). Walking into it made `post_review` build the review on the
  #   sender's row, where `ProductReview` raised `RestrictedOperationError`, so the form failed for
  #   every gifted membership. The recipient's own row owns the review instead. One-time gifts
  #   already resolved this way through `true_original_purchase` returning `self`.
  def review_owner_purchase
    return gift_given&.giftee_purchase || self if is_gift_sender_purchase?
    return self if is_gift_receiver_purchase?

    original = true_original_purchase
    return original unless original&.is_gift_sender_purchase?

    # A renewal charge of a gifted membership is an ordinary row on a subscription whose original
    # purchase is the SENDER's, which can never be reviewed, so the recipient's leg owns the review
    # and every renewal shares it.
    original.gift_given&.giftee_purchase || original
  end

  def alive_original_product_review
    # as_json reads this twice per sale (product_rating and the web-CSV review column) and
    # the review hangs off the original subscription purchase, so without the memo each
    # page pays the association walk twice per sale.
    return @alive_original_product_review if @alive_original_product_review

    review = original_product_review
    @alive_original_product_review = review if review&.alive?
  end

  def post_review(rating:, message: nil, anonymous: :unchanged, video_options: {})
    review = original_product_review || review_owner_purchase.build_product_review(link:)
    ProductReview::UpdateService.new(review, rating:, message:, anonymous:, video_options:).update
  end

  # Important: The logic needs to be the same as the one in the scope `allowing_reviews_to_be_counted`
  def allows_review_to_be_counted?
    allows_reviews(permit_recurring_charges: false)
  end

  def allows_review?
    allows_reviews(permit_recurring_charges: true)
  end

  # The identity a review may publish, or nil when there is none. The checkout name is absent on
  # purpose: a buyer types that name to pay, not to publish. Read the username column directly —
  # `User#username` falls back to the external id.
  def rater_account_name
    return unless rater_uses_account_identity?

    purchaser.name.presence || purchaser.read_attribute(:username).presence
  end

  def rater_identity_name
    # Physical gifts already collected a shipping name; a later-linked account may not be the recipient.
    return rater_checkout_name.presence if gift_receiver_with_shipping_address?

    purchaser&.name.presence || rater_checkout_name.presence
  end

  def rater_uses_account_identity?
    purchaser.present? && !gift_receiver_with_shipping_address?
  end

  # Digital giftee full_name is the sender's. Classify from the purchase
  # row, not the live product flag — sellers can flip require_shipping.
  def rater_checkout_name
    return if is_gift_receiver_purchase? && !gift_receiver_with_shipping_address?
    full_name
  end

  def gift_receiver_with_shipping_address?
    is_gift_receiver_purchase? && street_address.present?
  end

  private
    def allows_reviews(permit_recurring_charges:)
      allowed = purchase_state.in?(COUNTS_REVIEWS_STATES)
      allowed &= !should_exclude_product_review?
      allowed &= !not_charged_and_not_free_trial?
      allowed &= not_is_gift_sender_purchase
      allowed &= !stripe_refunded?
      allowed &= !stripe_partially_refunded? || !is_bundle_product_purchase?
      allowed &= chargeback_date.nil?
      allowed &= subscription_id.nil? || is_original_subscription_purchase? || is_gift_receiver_purchase? unless permit_recurring_charges
      allowed &= !is_access_revoked || paid?
      allowed &= not_is_commission_completion_purchase
      allowed
    end

    def update_product_review_stat
      return if saved_changes.blank? || original_product_review.blank? || review_owner_purchase != self
      link.update_review_stat_via_purchase_changes(saved_changes, product_review: original_product_review)
    end
end
