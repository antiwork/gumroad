# frozen_string_literal: true

# Finds sellers whose cart orders repeatedly carry several free items beside a single priced one —
# padding that inflates the item count and hides the priced line from a dispute reviewer. This
# reports; suspending or holding a payout stays a human decision.
class Radar::SellerZeroPricePaddingScanService
  LOOKBACK_PERIOD = 30.days
  MIN_PADDED_ORDERS = 5
  MIN_FREE_ITEMS = 3
  MIN_PRICED_ITEM_CENTS = 2_000

  # Bundle contents are 0 USD by design, so they are left out of the item counts. Candidates are the
  # sellers with a recent order; only those have their full window read.
  ACTIVE_WINDOW = 2.days
  BATCH_SIZE = 200

  def self.call
    new.call
  end

  # => { sellers: [{ seller_id:, email:, created_at:, padded_orders:, priced_cents: [] }] }
  def call
    window = LOOKBACK_PERIOD.ago

    sellers = recently_active_seller_ids.each_slice(BATCH_SIZE).flat_map { |ids| padded_sellers(ids, window) }
    sellers.sort_by! { |seller| [-seller[:padded_orders], seller[:seller_id]] }
    identities = seller_identities(sellers.map { |seller| seller[:seller_id] })

    { sellers: sellers.map { |seller| seller.merge(identities.fetch(seller[:seller_id], {})) } }
  end

  private
    def padded_sellers(seller_ids, window)
      padded_orders(seller_ids, window).group_by(&:first).filter_map do |seller_id, rows|
        next if rows.size < MIN_PADDED_ORDERS

        { seller_id:, padded_orders: rows.size, priced_cents: rows.map(&:last).sort }
      end
    end

    # One row per order, [seller_id, priced item cents], for orders with exactly one priced item at
    # or above the floor and enough free ones.
    def padded_orders(seller_ids, window)
      ChargePurchase.joins(:charge, :purchase)
                    .merge(Purchase.successful.excluding_paypal_processor.not_is_bundle_product_purchase)
                    .where(charges: { seller_id: seller_ids })
                    .where("charges.created_at >= ?", window)
                    .group("charge_purchases.charge_id", "charges.seller_id")
                    .having("SUM(purchases.price_cents = 0) >= ?", MIN_FREE_ITEMS)
                    .having("SUM(purchases.price_cents > 0) = 1 AND MAX(purchases.price_cents) >= ?", MIN_PRICED_ITEM_CENTS)
                    .pluck("charges.seller_id", Arel.sql("MAX(purchases.price_cents)"))
    end

    def recently_active_seller_ids
      Charge.where("charges.created_at >= ?", ACTIVE_WINDOW.ago).where.not(seller_id: nil).distinct.pluck(:seller_id)
    end

    def seller_identities(seller_ids)
      return {} if seller_ids.empty?

      User.where(id: seller_ids).pluck(:id, :email, :created_at).to_h do |id, email, created_at|
        [id, { email:, created_at: }]
      end
    end
end
