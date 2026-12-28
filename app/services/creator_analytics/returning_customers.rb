# frozen_string_literal: true

# How many of a seller's customers come back. A customer is one email address, and coming back means
# paying for another order on a later day (in the seller's time zone), so several products bought in
# one sitting are one visit. Membership renewals, installments, free orders and fully refunded
# orders are not purchases here.
class CreatorAnalytics::ReturningCustomers
  FEATURE_FLAG = :returning_customer_analytics
  RETURN_WINDOWS_IN_DAYS = [30, 60, 90].freeze
  SEARCH_OPTIONS = Purchase::CHARGED_SALES_SEARCH_OPTIONS.merge(
    exclude_non_original_subscription_purchases: true,
    price_greater_than: 0,
  )
  # Every row is held in memory at once, so this stops well before CreatorAnalytics::Pagination would.
  MAX_ORDER_PAGES = 5
  EMAILS_PER_QUERY = 10_000
  # Grouping by the plain field uses global ordinals: Elasticsearch numbers every email address in
  # the index again after each refresh, which takes 5-10 seconds for any seller. A script skips that.
  EMAIL_SOURCE = { email: { terms: { field: "email.raw", script: { source: "_value", lang: "painless" } } } }.freeze

  Order = Struct.new(:day, :product_id, :cents)

  def initialize(seller:, start_date:, end_date:)
    @seller = seller
    @start_date = start_date
    @end_date = end_date
  end

  # Raises CreatorAnalytics::Pagination::BudgetExceeded when the range holds too many orders.
  def as_json(*)
    { summary:, products: }
  end

  private
    attr_reader :seller, :start_date, :end_date

    def summary
      result = { customers: orders_in_range.size, returning_customers: 0, revenue_cents: 0, returning_revenue_cents: 0 }
      orders_in_range.each do |email, orders|
        first_day = orders.map(&:day).min
        returning_orders = customers_from_before.include?(email) ? orders : orders.select { _1.day > first_day }
        result[:revenue_cents] += orders.sum(&:cents)
        result[:returning_customers] += 1 if returning_orders.any?
        result[:returning_revenue_cents] += returning_orders.sum(&:cents)
      end
      result
    end

    def products
      totals = Hash.new { |hash, product_id| hash[product_id] = { customers: 0, returned: RETURN_WINDOWS_IN_DAYS.map { 0 } } }

      orders_in_range.each do |email, orders|
        order_days = orders_by_email.fetch(email).map(&:day)
        orders.group_by(&:product_id).each do |product_id, product_orders|
          bought_on = product_orders.map(&:day).min
          came_back_on = order_days.select { _1 > bought_on }.min
          total = totals[product_id]
          total[:customers] += 1
          RETURN_WINDOWS_IN_DAYS.each_with_index do |days, index|
            total[:returned][index] += 1 if came_back_on && came_back_on <= bought_on + days
          end
        end
      end

      seller.products_for_creator_analytics.filter_map do |product|
        next unless totals.key?(product.id)

        customers, returned = totals[product.id].values_at(:customers, :returned)
        {
          product_permalink: product.unique_permalink,
          product_name: product.name,
          customers:,
          returned_within_30_days: returned[0],
          returned_within_60_days: returned[1],
          returned_within_90_days: returned[2],
        }
      end
    end

    def orders_in_range
      @_orders_in_range ||= orders_by_email
        .transform_values { |orders| orders.select { _1.day <= end_date } }
        .reject { |_, orders| orders.empty? }
    end

    # Reads past the end of the range so that its last customers get their full return window too.
    def orders_by_email
      @_orders_by_email ||= begin
        range = CreatorAnalytics::DateQuery.day_range(
          field: :created_at, start_date:, end_date: end_date + RETURN_WINDOWS_IN_DAYS.max, timezone: seller.timezone
        )
        sources = [
          EMAIL_SOURCE,
          { day: { date_histogram: { field: "created_at", calendar_interval: "day", time_zone: seller.timezone_id, format: "yyyy-MM-dd" } } },
          { product_id: { terms: { field: "product_id" } } },
        ]
        aggs = {
          price_cents_total: { sum: { field: "price_cents" } },
          amount_refunded_cents_total: { sum: { field: "amount_refunded_cents" } },
        }
        result = Hash.new { |hash, email| hash[email] = [] }
        each_bucket(filters: [range], sources:, aggs:, max_pages: MAX_ORDER_PAGES) do |bucket|
          email, day, product_id = bucket["key"].values_at("email", "day", "product_id")
          cents = bucket["price_cents_total"]["value"].to_i - bucket["amount_refunded_cents_total"]["value"].to_i
          result[email] << Order.new(Date.iso8601(day), product_id, cents)
        end
        result
      end
    end

    def customers_from_before
      @_customers_from_before ||= begin
        before = CreatorAnalytics::DateQuery.before_day(field: :created_at, date: start_date, timezone: seller.timezone)
        orders_in_range.keys.each_slice(EMAILS_PER_QUERY).with_object(Set.new) do |emails, result|
          filters = [before, { terms: { "email.raw" => emails } }]
          each_bucket(filters:, sources: [EMAIL_SOURCE]) { result << _1["key"]["email"] }
        end
      end
    end

    def each_bucket(filters:, sources:, aggs: {}, max_pages: nil, &)
      query = PurchaseSearchService.new(SEARCH_OPTIONS.merge(seller:)).body[:query]
      query[:bool][:filter].concat(filters)
      composite = { size: ES_MAX_BUCKET_SIZE, sources: }
      pages = 0
      loop do
        if CreatorAnalytics::Pagination.exhausted?(pages:) || (max_pages && pages >= max_pages)
          raise CreatorAnalytics::Pagination::BudgetExceeded
        end

        response = Purchase.search(query:, size: 0, timeout: "30s", aggs: { page: { composite:, aggs: } }).response
        # A search that ran out of time still answers, with counts that are too low.
        raise CreatorAnalytics::Pagination::BudgetExceeded if response["timed_out"]

        page = response["aggregations"]["page"]
        page["buckets"].each(&)
        pages += 1
        break if page["buckets"].size < ES_MAX_BUCKET_SIZE

        composite[:after] = page["after_key"]
      end
    end
end
