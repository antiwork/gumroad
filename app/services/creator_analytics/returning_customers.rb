# frozen_string_literal: true

# How many of a seller's customers come back. A customer is one email address, and coming back means
# paying for another order on a later day (in the seller's time zone), so several products bought in
# one sitting are one visit. A membership or an installment plan is one order, on the day of its
# first payment. Free orders and fully refunded orders are not orders here.
class CreatorAnalytics::ReturningCustomers
  FEATURE_FLAG = :returning_customer_analytics
  RETURN_WINDOWS_IN_DAYS = [30, 60, 90].freeze
  SEARCH_OPTIONS = Purchase::CHARGED_SALES_SEARCH_OPTIONS.merge(price_greater_than: 0)
  # Every row is held in memory at once, so this stops well before CreatorAnalytics::Pagination would.
  MAX_ORDER_PAGES = 5
  VALUES_PER_QUERY = 10_000
  # Grouping by the plain field uses global ordinals: Elasticsearch numbers every email address in
  # the index again after each refresh, which takes 5-10 seconds for any seller. A script skips that.
  EMAIL_SOURCE = { email: { terms: { field: "email.raw", script: { source: "_value", lang: "painless" } } } }.freeze

  SUBSCRIPTION_SOURCE = { subscription_id: { terms: { field: "subscription_id" } } }.freeze
  ORIGINAL = { term: { not_subscription_or_original_subscription_purchase: true } }.freeze

  Order = Struct.new(:day, :first_at, :product_id, :referrer, :cents)

  def initialize(seller:, start_date:, end_date:)
    @seller = seller
    @start_date = start_date
    @end_date = end_date
  end

  # Raises CreatorAnalytics::Pagination::BudgetExceeded when the range holds too many orders.
  def as_json(*)
    { summary:, products:, referrers: }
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

    # For each product: who bought it in the range, and who of them bought anything from the seller again.
    def products
      counts = empty_counts
      orders_in_range.each do |email, orders|
        orders.group_by(&:product_id).each do |product_id, product_orders|
          count_customer(counts[product_id], email, bought_on: product_orders.map(&:day).min)
        end
      end

      seller.products_for_creator_analytics.filter_map do |product|
        next unless counts.key?(product.id)

        { product_permalink: product.unique_permalink, product_name: product.name, **counts[product.id] }
      end
    end

    # Each new customer counts once, under the referrer of their very first order. Later orders often
    # come from an email or a bookmark, which did not bring that customer.
    def referrers
      counts = empty_counts
      orders_in_range.each do |email, orders|
        next if customers_from_before.include?(email)

        first_order = orders.min_by(&:first_at)
        count_customer(counts[first_order.referrer], email, bought_on: first_order.day)
      end

      counts.map { |referrer, count| { referrer:, **count } }.sort_by { [-_1[:customers], _1[:referrer]] }
    end

    def empty_counts
      Hash.new do |hash, key|
        hash[key] = { customers: 0, returned_within_30_days: 0, returned_within_60_days: 0, returned_within_90_days: 0 }
      end
    end

    def count_customer(count, email, bought_on:)
      count[:customers] += 1
      came_back_on = orders_by_email.fetch(email).map(&:day).select { _1 > bought_on }.min
      return if came_back_on.nil?

      RETURN_WINDOWS_IN_DAYS.each do |days|
        count[:"returned_within_#{days}_days"] += 1 if came_back_on <= bought_on + days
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
        sources = [
          EMAIL_SOURCE,
          { day: { date_histogram: { field: "created_at", calendar_interval: "day", time_zone: seller.timezone_id, format: "yyyy-MM-dd" } } },
          { product_id: { terms: { field: "product_id" } } },
          { referrer_domain: { terms: { field: "referrer_domain" } } },
        ]
        aggs = {
          first_at: { min: { field: "created_at" } },
          price_cents_total: { sum: { field: "price_cents" } },
          amount_refunded_cents_total: { sum: { field: "amount_refunded_cents" } },
        }
        result = Hash.new { |hash, email| hash[email] = [] }
        each_bucket(filters: [in_range_or_window, first_payments_filter], sources:, aggs:, max_pages: MAX_ORDER_PAGES) do |bucket|
          email, day, product_id, referrer_domain = bucket["key"].values_at("email", "day", "product_id", "referrer_domain")
          cents = bucket["price_cents_total"]["value"].to_i - bucket["amount_refunded_cents_total"]["value"].to_i
          result[email] << Order.new(Date.iso8601(day), bucket["first_at"]["value"], product_id, Referrer.name_for(referrer_domain), cents)
        end
        result
      end
    end

    def customers_from_before
      @_customers_from_before ||= orders_in_range.keys.each_slice(VALUES_PER_QUERY).with_object(Set.new) do |emails, result|
        filters = [before_range, { terms: { "email.raw" => emails } }]
        each_bucket(filters:, sources: [EMAIL_SOURCE]) { result << _1["key"]["email"] }
      end
    end

    # Leaves out renewals and later installments. The first payment is the original purchase, unless
    # nothing was paid for that one: a free trial, a free first month, or the uncharged original that
    # takes the place of the paid one after a change of plan.
    def first_payments_filter
      { bool: { should: [
        ORIGINAL,
        *first_payment_ids_without_paid_original.each_slice(VALUES_PER_QUERY).map { |ids| { terms: { id: ids } } },
      ] } }
    end

    def first_payment_ids_without_paid_original
      # Refunded payments too, or the next renewal would pass for the first payment.
      options = SEARCH_OPTIONS.slice(:state, :price_greater_than)
      aggs = { first_payment_id: { min: { field: "id" } } }
      ids = {}
      each_bucket(options:, filters: [in_range_or_window, { bool: { must_not: ORIGINAL } }], sources: [SUBSCRIPTION_SOURCE], aggs:) do |bucket|
        ids[bucket["key"]["subscription_id"]] = bucket["first_payment_id"]["value"].to_i
      end

      ids.keys.each_slice(VALUES_PER_QUERY) do |subscription_ids|
        paid_earlier = { bool: { should: [ORIGINAL, before_range] } }
        each_bucket(options: options.merge(subscription_ids:), filters: [paid_earlier], sources: [SUBSCRIPTION_SOURCE]) do |bucket|
          ids.delete(bucket["key"]["subscription_id"])
        end
      end
      ids.values
    end

    def in_range_or_window
      CreatorAnalytics::DateQuery.day_range(
        field: :created_at, start_date:, end_date: end_date + RETURN_WINDOWS_IN_DAYS.max, timezone: seller.timezone
      )
    end

    def before_range
      CreatorAnalytics::DateQuery.before_day(field: :created_at, date: start_date, timezone: seller.timezone)
    end

    def each_bucket(sources:, options: SEARCH_OPTIONS, filters: [], aggs: {}, max_pages: nil, &)
      query = PurchaseSearchService.new(options.merge(seller:)).body[:query]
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
