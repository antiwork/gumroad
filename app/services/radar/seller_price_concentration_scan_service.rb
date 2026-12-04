# frozen_string_literal: true

# Finds sellers whose paid sales pile onto a handful of fixed prices in a small catalog — the shape
# of a storefront reselling an off-platform price list, which a dispute-rate scan never sees. This
# reports; suspending or holding a payout stays a human decision.
#
# The scan runs in three narrowing stages, cheapest first, because a single statement covering a
# batch of sellers reads every row those sellers ever wrote: one batch of 200 active sellers took
# longer than the 5-minute statement limit and killed the whole job (gumroad-private#5305, measured
# 2026-12-04). Each stage only has to look at what the stage before it left:
#
#   candidates (sold in the last 2 days)                 ~7,400   5s
#   >= MIN_PAID_SALES successful sales in the window     ~2,000  13s   index-only count
#   catalog of MAX_CATALOG_SIZE listings or fewer        ~870    30s
#   paid count and price histogram, 20 sellers at once   ~120    45s
#
class Radar::SellerPriceConcentrationScanService
  LOOKBACK_PERIOD = 90.days
  MIN_PAID_SALES = 200
  MAX_DISTINCT_PRICES = 5
  MIN_PRICE_CENTS = 1_000
  CONCENTRATION_THRESHOLD = 0.9
  MAX_CATALOG_SIZE = 14

  # A platform-wide 90-day GROUP BY over purchases does not finish, so candidates are the sellers who
  # sold recently and only those have their full window read. Longer than the daily cadence so a
  # missed run does not skip a day of sellers.
  ACTIVE_WINDOW = 2.days

  # Sellers per index-only count statement. This stage reads no purchase rows, so the list can be
  # long without costing anything: 7,400 candidates take ~13s in batches this size.
  CANDIDATE_BATCH_SIZE = 1_000

  # Sellers per statement once rows are read. The cost of a batch is the sum of its sellers' rows, so
  # a large account in the list is what fills the statement budget; 20 keeps the worst observed batch
  # at 26s, well inside the 5-minute limit in config/database.yml.
  BATCH_SIZE = 20

  # The one index that serves a seller's purchases inside the window: (seller_id, purchase_state,
  # created_at). Forced, because with a 1,000-id IN list the optimizer picks index_purchases_on_seller_id
  # alone and reads every purchase the seller ever made — 5 sellers took 5.1s that way and 0.1s with it.
  SELLER_INDEX = "index_purchases_on_seller_id_and_purchase_state_and_created_at"

  def self.call
    new.call
  end

  # => { sellers: [{ seller_id:, email:, created_at:, paid_sales:, concentrated_sales:, share:,
  #                  prices_cents:, listings: }] }
  def call
    window = LOOKBACK_PERIOD.ago
    listings = listing_counts(paid_floor_seller_ids(recently_active_seller_ids, window))

    sellers = listings.each_slice(BATCH_SIZE).flat_map do |pairs|
      concentrated_sellers(pairs.map(&:first), window, pairs.to_h)
    end

    sellers.sort_by! { |seller| [-seller[:share], -seller[:paid_sales], seller[:seller_id]] }
    identities = seller_identities(sellers.map { |seller| seller[:seller_id] })

    { sellers: sellers.map { |seller| seller.merge(identities.fetch(seller[:seller_id], {})) } }
  end

  private
    def concentrated_sellers(seller_ids, window, listings)
      paid = paid_sales_counts(seller_ids, window)
      prices = price_counts(paid.keys, window)

      paid.filter_map do |seller_id, paid_sales|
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
          listings: listings.fetch(seller_id, 0),
        }
      end
    end

    def recently_active_seller_ids
      Purchase.paid.excluding_paypal_processor.where("purchases.created_at >= ?", ACTIVE_WINDOW.ago)
              .where.not(seller_id: nil).distinct.pluck(:seller_id)
    end

    # Index-only: counts a seller's successful sales in the window without reading a purchase row.
    # Refunded and zero-price sales still pass here, so the result is a superset of the paid count and
    # is narrowed by paid_sales_counts in the row-reading stage.
    def paid_floor_seller_ids(seller_ids, window)
      seller_ids.each_slice(CANDIDATE_BATCH_SIZE).flat_map do |ids|
        seller_scope(window).where(purchase_state: "successful").where(seller_id: ids)
                            .group(:seller_id).having("COUNT(*) >= ?", MIN_PAID_SALES).count.keys
      end
    end

    # Reads a seller's rows, so it only runs on the sellers the cheap stages left.
    def paid_sales_counts(seller_ids, window)
      return {} if seller_ids.empty?

      Purchase.paid.excluding_paypal_processor.from("purchases FORCE INDEX(#{SELLER_INDEX})")
              .where("purchases.created_at >= ?", window).where(seller_id: seller_ids)
              .group(:seller_id).having("COUNT(*) >= ?", MIN_PAID_SALES).count
    end

    def price_counts(seller_ids, window)
      return {} if seller_ids.empty?

      Purchase.paid.excluding_paypal_processor.from("purchases FORCE INDEX(#{SELLER_INDEX})")
              .where("purchases.created_at >= ?", window).where(seller_id: seller_ids)
              .group(:seller_id, :price_cents).count
              .each_with_object({}) do |((seller_id, price_cents), count), memo|
        (memo[seller_id] ||= {})[price_cents] = count
      end
    end

    def listing_counts(seller_ids)
      return {} if seller_ids.empty?

      counts = Link.visible.where(user_id: seller_ids).group(:user_id).count
      # A seller with sales but no visible listing left (every product unpublished or deleted) has
      # no row in the grouped count. It is still a report: the old code read 0 for it and 0 passes
      # the catalog check, so keep it here rather than dropping it from the survivor set.
      seller_ids.each_with_object({}) do |seller_id, memo|
        count = counts.fetch(seller_id, 0)
        memo[seller_id] = count if count <= MAX_CATALOG_SIZE
      end
    end

    def seller_scope(window)
      Purchase.from("purchases FORCE INDEX(#{SELLER_INDEX})")
              .where("purchases.created_at >= ?", window).where.not(seller_id: nil)
    end

    def seller_identities(seller_ids)
      return {} if seller_ids.empty?

      User.where(id: seller_ids).pluck(:id, :email, :created_at).to_h do |id, email, created_at|
        [id, { email:, created_at: }]
      end
    end
end
