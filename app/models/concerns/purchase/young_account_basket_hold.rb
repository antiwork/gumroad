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
#     blocked for this seller.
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
    return if matches < MIN_MATCHING_CHARGEBACKS

    update!(is_access_revoked: true)
    comments.create!(
      comment_type: Comment::COMMENT_TYPE_NOTE,
      author_name: "young_account_basket_hold",
      content: "#{NOTE_PREFIX}: account #{purchaser_id} is under #{MAX_ACCOUNT_AGE.in_days.to_i} days old and its basket " \
               "matches #{matches} charged-back orders from blocked buyers on this seller. Access is withheld, " \
               "nothing was refunded. Restore access if this is a real customer."
    )
    ErrorNotifier.notify("young_account_basket_hold: purchase_id=#{id} seller_id=#{seller_id} purchaser_id=#{purchaser_id} matches=#{matches}")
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
    def young_account_basket_matches
      basket = young_account_basket_product_ids
      purchase_ids = blocked_buyer_chargeback_purchase_ids(basket)
      return 0 if purchase_ids.empty?

      order_by_purchase = OrderPurchase.where(purchase_id: purchase_ids).pluck(:purchase_id, :order_id).to_h
      order_ids = order_by_purchase.values.uniq
      lone_purchase_ids = purchase_ids.reject { |id| order_by_purchase.key?(id) }

      basket_by_order = order_baskets(order_ids)
      basket_by_purchase = lone_purchase_ids.empty? ? {} : Purchase.where(id: lone_purchase_ids).pluck(:id, :link_id).to_h

      keys = purchase_ids.map { |id| order_by_purchase.key?(id) ? [:order, order_by_purchase[id]] : [:purchase, id] }.uniq
      keys.count do |kind, key|
        ids = kind == :order ? basket_by_order.fetch(key, []) : [basket_by_purchase[key]]
        ids.compact.sort == basket
      end
    end

    # Charged-back rows of this seller whose buyer is blocked, newest first, up to SAMPLE_LIMIT.
    # The blocked-buyer test runs as a join condition, so the cap bounds blocked-buyer rows rather
    # than every charged-back row of the seller. Chargebacks the seller did not lose are not
    # evidence a buyer blocked them: a reversed chargeback was won by the seller, and a PayPal
    # dispute is seller-liability (see User::Risk.not_paypal_processor_sql).
    def blocked_buyer_chargeback_purchase_ids(basket)
      Purchase.chargedback.where(seller_id:)
             .excluding_paypal_processor
             .not_chargeback_reversed
             .where("purchases.chargeback_date >= ?", LOOKBACK.ago)
             .where("purchases.purchaser_id IS NULL OR purchases.purchaser_id != ?", purchaser_id)
             .where(link_id: basket)
             .where(blocked_buyer_condition)
             .order(chargeback_date: :desc)
             .limit(SAMPLE_LIMIT)
             .pluck(:id)
    end

    # SQL twin of BlockedCustomerObject.email_blocked?, so the filter can run inside the query.
    def blocked_buyer_condition
      comparable_email = BlockedCustomerObject.comparable_email_sql(purchases_table: "purchases")
      ["EXISTS (SELECT 1 FROM blocked_customer_objects " \
       "WHERE blocked_customer_objects.seller_id = purchases.seller_id " \
       "AND blocked_customer_objects.blocked_at IS NOT NULL " \
       "AND blocked_customer_objects.object_type = ? " \
       "AND blocked_customer_objects.object_value = #{comparable_email})",
       BlockedCustomerObject::SUPPORTED_OBJECT_TYPES[:email]]
    end

    # Product ids of each order in one grouped query, keyed by order id.
    def order_baskets(order_ids)
      return {} if order_ids.empty?

      Purchase.joins(:order_purchase)
              .where(order_purchases: { order_id: order_ids })
              .distinct
              .pluck("order_purchases.order_id", :link_id)
              .group_by(&:first)
              .transform_values { |pairs| pairs.map(&:last).uniq.sort }
    end
end
