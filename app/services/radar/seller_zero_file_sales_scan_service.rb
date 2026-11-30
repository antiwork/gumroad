# frozen_string_literal: true

# Finds sellers taking real money on listings that deliver nothing on Gumroad — no files, no rich
# content, no license key, no shipment. That is the shape of a payment door where the buyer pays for
# a service delivered elsewhere, which a dispute-rate scan never sees. This reports; suspending or
# holding a payout stays a human decision.
class Radar::SellerZeroFileSalesScanService
  LOOKBACK_PERIOD = 30.days
  MIN_PAID_SALES = 30
  MIN_PRICE_CENTS = 1_000
  EXCLUDED_NATIVE_TYPES = [Link::NATIVE_TYPE_MEMBERSHIP, *Link::SERVICE_TYPES].freeze

  # Candidates are sellers who sold recently; only those have their full window read, so the scan
  # never runs a platform-wide GROUP BY over purchases. Longer than the daily cadence so a missed
  # run does not skip a day of sellers.
  ACTIVE_WINDOW = 2.days
  BATCH_SIZE = 200

  def self.call
    new.call
  end

  # => { sellers: [{ seller_id:, email:, created_at:, paid_sales:, listings: }] }
  def call
    window = LOOKBACK_PERIOD.ago

    sellers = recently_active_seller_ids.each_slice(BATCH_SIZE).flat_map { |ids| flagged_sellers(ids, window) }
    sellers.sort_by! { |seller| [-seller[:paid_sales], seller[:seller_id]] }
    identities = seller_identities(sellers.map { |seller| seller[:seller_id] })

    { sellers: sellers.map { |seller| seller.merge(identities.fetch(seller[:seller_id], {})) } }
  end

  private
    def flagged_sellers(seller_ids, window)
      sales_by_link = delivery_candidate_sales(seller_ids, window)
      empty_ids = empty_link_ids(sales_by_link.keys)

      sales_by_link.slice(*empty_ids).group_by { |_, row| row[:seller_id] }.filter_map do |seller_id, rows|
        paid_sales = rows.sum { |_, row| row[:sales] }
        next if paid_sales < MIN_PAID_SALES

        { seller_id:, paid_sales:, listings: rows.size }
      end
    end

    def recently_active_seller_ids
      Purchase.paid.excluding_paypal_processor.where("purchases.created_at >= ?", ACTIVE_WINDOW.ago)
              .where.not(seller_id: nil).distinct.pluck(:seller_id)
    end

    # { link_id => { seller_id:, sales: } } for listings that could carry a delivery-less sale.
    # Bundles with items are excluded: their delivery is the items, not files on the bundle itself.
    def delivery_candidate_sales(seller_ids, window)
      Purchase.paid.excluding_paypal_processor
              .where("purchases.created_at >= ?", window).where(seller_id: seller_ids)
              .joins(:link).merge(candidate_links)
              .group(:link_id, :seller_id).count
              .to_h { |(link_id, seller_id), sales| [link_id, { seller_id:, sales: }] }
    end

    def candidate_links
      Link.visible.where("links.price_cents >= ?", MIN_PRICE_CENTS)
          .where.not(native_type: EXCLUDED_NATIVE_TYPES)
          .not_is_recurring_billing.not_is_tiered_membership.not_is_licensed.not_is_physical
          .where.not(id: BundleProduct.alive.select(:bundle_id))
    end

    def empty_link_ids(link_ids)
      return [] if link_ids.empty?

      with_files = ProductFile.alive.where(link_id: link_ids).distinct.pluck(:link_id)
      Link.where(id: link_ids - with_files).includes(:alive_rich_contents).reject(&:has_content?).map(&:id)
    end

    def seller_identities(seller_ids)
      return {} if seller_ids.empty?

      User.where(id: seller_ids).pluck(:id, :email, :created_at).to_h do |id, email, created_at|
        [id, { email:, created_at: }]
      end
    end
end
