# frozen_string_literal: true

# Reads the rollup in checkout_funnel_daily. It only holds the seller's own product lines, so
# nothing here can reveal what else a buyer had in their cart. Days are UTC.
class CreatorAnalytics::CheckoutFunnel
  CSV_HEADERS = ["Date (UTC)", "Product", "Checkout visitors", "Abandoned", "Provisional"].freeze

  def initialize(user:, dates:)
    @user = user
    @dates = dates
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
      rows.each { |row| csv << [row[:date], row[:product_name], row[:visitors], row[:abandoned], row[:provisional]] }
    end
  end

  private
    def rows
      @_rows ||= begin
        products = @user.products_for_creator_analytics.index_by(&:id)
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
