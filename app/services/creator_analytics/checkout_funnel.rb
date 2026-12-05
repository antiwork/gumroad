# frozen_string_literal: true

# Reads the rollup in checkout_funnel_daily. It only holds the seller's own product lines, so
# nothing here can reveal what else a buyer had in their cart. Days are UTC.
class CreatorAnalytics::CheckoutFunnel
  CSV_HEADERS = ["Date (UTC)", "Product", "Checkout visitors", "Abandoned", "Provisional", "Bought", "Drop-off rate"].freeze

  def initialize(user:, dates:, product_permalinks: nil)
    @user = user
    @dates = dates
    @product_permalinks = product_permalinks
  end

  def as_json(*)
    {
      since: CheckoutFunnelDaily.where(seller_id: @user.id).minimum(:date),
      rows:,
    }
  end

  def to_csv
    CSV.generate do |csv|
      csv << CSV_HEADERS
      rows.each do |row|
        visitors, abandoned = row.values_at(:visitors, :abandoned)
        rate = visitors.positive? ? (100.0 * abandoned / visitors).round(1) : 0
        csv << [row[:date], row[:product_name], visitors, abandoned, row[:provisional], visitors - abandoned, "#{rate}%"]
      end
    end
  end

  private
    def rows
      @_rows ||= begin
        scope = @user.products_for_creator_analytics
        scope = scope.where(unique_permalink: @product_permalinks) if @product_permalinks
        products = scope.index_by(&:id)
        CheckoutFunnelDaily.where(seller_id: @user.id, product_id: products.keys, date: @dates.first..@dates.last)
          .order(:date, :product_id).map do |row|
          product = products.fetch(row.product_id)
          {
            date: row.date.iso8601, product_permalink: product.unique_permalink, product_name: product.name,
            visitors: row.visitors, abandoned: row.abandoned, provisional: CheckoutFunnelDaily.provisional?(row.date),
          }
        end
      end
    end
end
