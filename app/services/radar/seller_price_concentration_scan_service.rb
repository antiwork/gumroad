# frozen_string_literal: true

# Finds sellers whose paid sales pile onto a handful of fixed prices in a small catalog — the shape
# of a storefront reselling an off-platform price list, which a dispute-rate scan never sees. This
# reports; suspending or holding a payout stays a human decision.
class Radar::SellerPriceConcentrationScanService
  LOOKBACK_PERIOD = 90.days

  # Thresholds tightened on 2026-12-03 before the scan was first scheduled (gp#5198). Un-tightened,
  # the scan flagged 653 sellers a day — a share of 60% across a 14-listing catalog is an ordinary
  # small shop, not a reseller. These cuts bring a first run to about a hundred sellers; the per-seller
  # dedupe in AlertOnSellersWithConcentratedPricesJob keeps each later day to the handful that changed.
  MIN_PAID_SALES = 200
  MAX_DISTINCT_PRICES = 5
  MIN_PRICE_CENTS = 1_000
  CONCENTRATION_THRESHOLD = 0.8
  MAX_CATALOG_SIZE = 5

  # A platform-wide 90-day GROUP BY over purchases does not finish, so candidates are the sellers who
  # sold recently and only those have their full window read. Longer than the daily cadence so a
  # missed run does not skip a day of sellers.
  ACTIVE_WINDOW = 2.days
  BATCH_SIZE = 200

  def self.call
    new.call
  end

  # => { sellers: [{ seller_id:, email:, created_at:, paid_sales:, concentrated_sales:, share:,
  #                  prices_cents:, listings: }] }
  def call
    window = LOOKBACK_PERIOD.ago
    candidate_ids = recently_active_seller_ids

    sellers = candidate_ids.each_slice(BATCH_SIZE).flat_map { |ids| concentrated_sellers(ids, window) }
    sellers.sort_by! { |seller| [-seller[:share], -seller[:paid_sales], seller[:seller_id]] }
    identities = seller_identities(sellers.map { |seller| seller[:seller_id] })

    { sellers: sellers.map { |seller| seller.merge(identities.fetch(seller[:seller_id], {})) } }
  end

  private
    def concentrated_sellers(seller_ids, window)
      totals = paid_sales_counts(seller_ids, window)
      prices = price_counts(totals.keys, window)
      listings = listing_counts(totals.keys)

      totals.filter_map do |seller_id, paid_sales|
        listing_count = listings.fetch(seller_id, 0)
        next if listing_count > MAX_CATALOG_SIZE

        top = prices.fetch(seller_id, {}).select { |price_cents, _| price_cents >= MIN_PRICE_CENTS }
                    .max_by(MAX_DISTINCT_PRICES) { |price_cents, count| [count, price_cents] }
        concentrated = top.sum { |_, count| count }
        share = concentrated.to_f / paid_sales
        next if share < CONCENTRATION_THRESHOLD

        {
          seller_id:,
          paid_sales:,
          concentrated_sales: concentrated,
          share: share.round(4),
          prices_cents: top.map(&:first).sort,
          listings: listing_count,
        }
      end
    end

    def recently_active_seller_ids
      Purchase.paid.excluding_paypal_processor.where("purchases.created_at >= ?", ACTIVE_WINDOW.ago)
              .where.not(seller_id: nil).distinct.pluck(:seller_id)
    end

    def paid_scope(window)
      Purchase.paid.excluding_paypal_processor.where("purchases.created_at >= ?", window).where.not(seller_id: nil)
    end

    def paid_sales_counts(seller_ids, window)
      paid_scope(window).where(seller_id: seller_ids).group(:seller_id).having("COUNT(*) >= ?", MIN_PAID_SALES).count
    end

    def price_counts(seller_ids, window)
      return {} if seller_ids.empty?

      paid_scope(window).where(seller_id: seller_ids).group(:seller_id, :price_cents).count
                        .each_with_object({}) do |((seller_id, price_cents), count), memo|
        (memo[seller_id] ||= {})[price_cents] = count
      end
    end

    def listing_counts(seller_ids)
      return {} if seller_ids.empty?

      Link.visible.where(user_id: seller_ids).group(:user_id).count
    end

    def seller_identities(seller_ids)
      return {} if seller_ids.empty?

      User.where(id: seller_ids).pluck(:id, :email, :created_at).to_h do |id, email, created_at|
        [id, { email:, created_at: }]
      end
    end
end
