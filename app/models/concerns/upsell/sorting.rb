# frozen_string_literal: true

module Upsell::Sorting
  extend ActiveSupport::Concern

  SORT_KEYS = ["name", "revenue", "uses", "status"]

  SORT_KEYS.each do |key|
    const_set(key.upcase, key)
  end

  # What an upsell earned its seller: the price of their own product, or the affiliate commission on
  # another seller's. Read from each purchase, because an upsell can switch between the two.
  REVENUE_CENTS_SQL = <<~SQL.squish
    SUM(IF(
      purchases.seller_id = upsells.seller_id,
      purchases.price_cents,
      (SELECT SUM(affiliate_credits.amount_cents) FROM affiliate_credits
        WHERE affiliate_credits.purchase_id = purchases.id AND affiliate_credits.affiliate_user_id = upsells.seller_id)
    ))
  SQL

  class_methods do
    def sorted_by(key: nil, direction: nil)
      direction = direction == "desc" ? "desc" : "asc"
      case key
      when NAME
        order(name: direction)
      when REVENUE
        left_outer_joins(:purchases_that_count_towards_volume)
          .group(:id)
          .order(Arel.sql("#{REVENUE_CENTS_SQL} #{direction}"))
      when USES
        left_outer_joins(:purchases_that_count_towards_volume)
          .group(:id)
          .order("SUM(purchases.quantity) #{direction}")
      when STATUS
        order(paused: direction)
      else
        all
      end
    end
  end
end
