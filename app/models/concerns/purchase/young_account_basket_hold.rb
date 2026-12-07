# frozen_string_literal: true

# Identifier blocks (email, browser guid, card fingerprint, IP) do not stop a person who comes
# back on a new account, a fresh card token and a device the block does not know. What repeats is
# the basket: the same products, bought by a brand-new account, after the same product was charged
# back by a buyer this seller has already blocked (gp#1719).
#
# When the flag is on for the seller, a successful purchase is HELD if
#   - the buying account is younger than MAX_ACCOUNT_AGE, and
#   - its basket (the set of products in the order) equals the basket of at least
#     MIN_MATCHING_CHARGEBACKS charged-back orders of this seller from buyers whose email is
#     blocked for this seller, or
#   - its browser (browser_guid) appears on a purchase from this seller by a buyer who already
#     charged this seller back (the device match, gp#5393). One person disputing many different
#     single products never repeats a basket, but comes back on the same browser.
# A hold withholds file access (is_access_revoked) and leaves a note on the purchase and an alert.
# Nothing is refunded and nothing is blocked: the seller or support restores access with the
# existing "restore access" action, and that decision is final for this purchase.
#
# Flipper flag `young_account_basket_hold`, off by default, enabled per seller. A single-product
# store matches on its one product, so the flag is turned on seller by seller, not globally.
# Fail-open: an exception never fails or delays a sale.
module Purchase::YoungAccountBasketHold
  FEATURE_FLAG = :young_account_basket_hold

  MAX_ACCOUNT_AGE = 7.days
  MIN_MATCHING_CHARGEBACKS = 2
  LOOKBACK = 180.days
  # Bound on charged-back rows read per evaluation.
  SAMPLE_LIMIT = 500

  NOTE_PREFIX = "Held by young-account basket rule"

  def hold_for_young_account_basket!
    return unless young_account_basket_hold_applicable?
    return if is_access_revoked?

    matches = young_account_basket_matches
    if matches >= MIN_MATCHING_CHARGEBACKS
      reason = "its basket matches #{matches} charged-back orders from blocked buyers on this seller"
      signal = "basket matches=#{matches}"
    elsif young_account_device_match?
      reason = "its browser was used by a buyer who charged back this seller"
      signal = "device"
    else
      return
    end

    update!(is_access_revoked: true)
    comments.create!(
      comment_type: Comment::COMMENT_TYPE_NOTE,
      author_name: "young_account_basket_hold",
      content: "#{NOTE_PREFIX}: account #{purchaser_id} is under #{MAX_ACCOUNT_AGE.in_days.to_i} days old and #{reason}. " \
               "Access is withheld, nothing was refunded. Restore access if this is a real customer."
    )
    ErrorNotifier.notify("young_account_basket_hold: purchase_id=#{id} seller_id=#{seller_id} purchaser_id=#{purchaser_id} signal=#{signal}")
  rescue StandardError => e
    ErrorNotifier.notify(e, purchase_id: id, seller_id:)
    nil
  end

  private
    def young_account_basket_hold_applicable?
      return false if seller.nil? || purchaser.nil?
      return false if free_purchase? || is_recurring_subscription_charge || is_gift_sender_purchase?
      return false unless purchaser.created_at > MAX_ACCOUNT_AGE.ago

      Feature.active?(FEATURE_FLAG, seller)
    end

    def young_account_basket_product_ids
      order_id = order_purchase&.order_id
      ids = order_id ? Purchase.joins(:order_purchase).where(order_purchases: { order_id: }).distinct.pluck(:link_id) : [link_id]
      ids.sort
    end

    # Number of distinct charged-back orders of this seller, by blocked buyers, with exactly this basket.
    #
    # The blocked-buyer filter runs in SQL, before the limit, so SAMPLE_LIMIT bounds blocked-buyer
    # rows rather than every charged-back row (gp#5475). Note the email normalization comes from
    # BlockedCustomerObject.comparable_email_sql, the SQL twin of the Ruby check this used to call:
    # blocked_customer_objects.object_value holds the comparable form that email_blocked? compares.
    #
    # Not-reversed and non-PayPal only: the rest of the risk surface (Purchase::Risk) counts a
    # chargeback the same way, and a PayPal dispute is seller-liability, so neither is evidence
    # that this seller lost money to this buyer.
    def young_account_basket_matches
      basket = young_account_basket_product_ids
      rows = Purchase.chargedback.where(seller_id:)
                     .excluding_paypal_processor
                     .not_chargeback_reversed
                     .where("purchases.chargeback_date >= ?", LOOKBACK.ago)
                     .where("purchases.purchaser_id IS NULL OR purchases.purchaser_id != ?", purchaser_id)
                     .where(link_id: basket)
                     .where(
                       "EXISTS (SELECT 1 FROM blocked_customer_objects bco " \
                       "WHERE bco.seller_id = purchases.seller_id " \
                       "AND bco.blocked_at IS NOT NULL " \
                       "AND bco.object_type = ? " \
                       "AND bco.object_value = #{BlockedCustomerObject.comparable_email_sql("purchases.email")})",
                       BlockedCustomerObject::SUPPORTED_OBJECT_TYPES[:email]
                     )
                     .order(chargeback_date: :desc).limit(SAMPLE_LIMIT)
                     .select(:id, :link_id)
      return 0 if rows.empty?

      order_by_purchase = OrderPurchase.where(purchase_id: rows.map(&:id)).pluck(:purchase_id, :order_id).to_h
      keys = rows.map { |p| order_by_purchase[p.id] ? [:order, order_by_purchase[p.id]] : [:purchase, p.id] }.uniq

      # Product sets for every candidate in two grouped queries rather than one per key.
      order_ids = keys.filter_map { |kind, key| key if kind == :order }
      purchase_ids = keys.filter_map { |kind, key| key if kind == :purchase }
      products_by_key = {}
      if order_ids.any?
        Purchase.joins(:order_purchase).where(order_purchases: { order_id: order_ids })
                .distinct.pluck("order_purchases.order_id", :link_id)
                .each { |order_id, link_id| (products_by_key[[:order, order_id]] ||= []) << link_id }
      end
      if purchase_ids.any?
        Purchase.where(id: purchase_ids).pluck(:id, :link_id)
                .each { |purchase_id, link_id| products_by_key[[:purchase, purchase_id]] = [link_id] }
      end

      keys.count { |key| (products_by_key[key] || []).sort == basket }
    end

    # True when this purchase's browser_guid is on another purchase from this seller by an email
    # that charged this seller back (same chargeback filters as the basket match). The block list is
    # not required: the 2026-12-04 return in gp#5393 came before its browser was blocked, and the
    # chargeback history already existed. Only chargebacks that exist now count, so it is predictive.
    def young_account_device_match?
      return false if browser_guid.blank?

      emails = Purchase.chargedback.where(seller_id:)
                       .excluding_paypal_processor
                       .not_chargeback_reversed
                       .where("purchases.chargeback_date >= ?", LOOKBACK.ago)
                       .where.not(email: [nil, ""])
                       .order(chargeback_date: :desc).limit(SAMPLE_LIMIT)
                       .pluck(:email).uniq
      return false if emails.empty?

      Purchase.where(seller_id:, browser_guid:, email: emails).where.not(id:).exists?
    end
end
