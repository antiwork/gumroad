# frozen_string_literal: true

# Finds sellers who just crossed a lifetime-sales milestone without a risk decision since the
# previous one, so a review that predates the sales ramp gets repeated. This reports; delaying a
# payout past a milestone is a separate money-policy call.
class Radar::SellerSalesMilestoneScanService
  MILESTONES = [100, 500, 1_000].freeze

  # Longer than the daily cadence so a missed run does not skip a crossing.
  CROSSING_WINDOW = 2.days
  RAMP_WINDOW = 30.days
  BATCH_SIZE = 200

  # A risk decision recorded by a person or by an enforcement path; a reset to not_reviewed is not one.
  REVIEW_COMMENT_TYPES = (Comment::RISK_STATE_COMMENT_TYPES - [Comment::COMMENT_TYPE_NOT_REVIEWED]).freeze

  def self.call
    new.call
  end

  # => { sellers: [{ seller_id:, email:, created_at:, milestone:, lifetime_sales:, recent_sales:,
  #                  lifetime_gross_cents:, last_reviewed_at: }] }
  def call
    sellers = recently_active_seller_ids.each_slice(BATCH_SIZE).flat_map { |ids| due_sellers(ids) }
    sellers.sort_by! { |seller| [-seller[:milestone], -seller[:recent_sales], seller[:seller_id]] }
    identities = seller_identities(sellers.map { |seller| seller[:seller_id] })

    { sellers: sellers.map { |seller| seller.merge(identities.fetch(seller[:seller_id], {})) } }
  end

  private
    def due_sellers(seller_ids)
      reviews = last_review_times(seller_ids)

      seller_ids.filter_map do |seller_id|
        # Capped at the top milestone so a large seller costs one bounded index read.
        lifetime_sales = sales_scope(seller_id).limit(MILESTONES.last).count
        milestone = MILESTONES.reverse.find { |m| lifetime_sales >= m }
        next unless milestone

        crossed_at = nth_sale_time(seller_id, milestone)
        next if crossed_at < CROSSING_WINDOW.ago

        previous = MILESTONES[MILESTONES.index(milestone) - 1] if milestone != MILESTONES.first
        reviewed_at = reviews[seller_id]
        next if reviewed_at && (previous.nil? || reviewed_at >= nth_sale_time(seller_id, previous))

        {
          seller_id:,
          milestone:,
          lifetime_sales: milestone == MILESTONES.last ? sales_scope(seller_id).count : lifetime_sales,
          recent_sales: sales_scope(seller_id).where("purchases.created_at >= ?", RAMP_WINDOW.ago).count,
          lifetime_gross_cents: sales_scope(seller_id).sum(:price_cents),
          last_reviewed_at: reviewed_at,
        }
      end
    end

    def sales_scope(seller_id)
      Purchase.successful.excluding_paypal_processor.where(seller_id:)
    end

    def nth_sale_time(seller_id, n)
      sales_scope(seller_id).order(:id).offset(n - 1).limit(1).pick(:created_at)
    end

    def recently_active_seller_ids
      Purchase.successful.excluding_paypal_processor.where("purchases.created_at >= ?", CROSSING_WINDOW.ago)
              .where.not(seller_id: nil).distinct.pluck(:seller_id)
    end

    def last_review_times(seller_ids)
      Comment.alive.where(commentable_type: "User", commentable_id: seller_ids, comment_type: REVIEW_COMMENT_TYPES)
             .group(:commentable_id).maximum(:created_at)
    end

    def seller_identities(seller_ids)
      return {} if seller_ids.empty?

      User.where(id: seller_ids).pluck(:id, :email, :created_at).to_h do |id, email, created_at|
        [id, { email:, created_at: }]
      end
    end
end
