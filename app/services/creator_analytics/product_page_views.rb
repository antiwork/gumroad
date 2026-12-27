# frozen_string_literal: true

class CreatorAnalytics::ProductPageViews
  # Page views fill hundreds of shards, and old months are read from disk. One search over years
  # of them holds most search threads of every node, and other searches wait. So search a year of
  # months at a time, on few shards of a node at once.
  MONTHS_PER_SEARCH = 12
  MAX_CONCURRENT_SHARD_REQUESTS = 3

  def initialize(user:, products:, dates:, interval: "day")
    # Interval validation and the hourly range bound mirror CreatorAnalytics::Sales
    # so both halves of the analytics dashboard obey the same policy.
    unless CreatorAnalytics::Sales::VALID_INTERVALS.include?(interval)
      raise ArgumentError, "interval must be one of: #{CreatorAnalytics::Sales::VALID_INTERVALS.join(", ")}"
    end
    if interval == "hour" && (dates.last - dates.first).to_i > CreatorAnalytics::Sales::MAX_HOURLY_DATE_RANGE_DAYS
      raise ArgumentError, "date range cannot exceed #{CreatorAnalytics::Sales::MAX_HOURLY_DATE_RANGE_DAYS} days for the hour interval"
    end

    @user = user
    @products = products
    @dates = dates
    @interval = interval
    @query = {
      bool: {
        filter: [{ terms: { product_id: @products.map(&:id) } }],
        must: [CreatorAnalytics::DateQuery.day_range(field: :timestamp, start_date: @dates.first, end_date: @dates.last, timezone: @user.timezone)],
        must_not: [ProductPageView.analytics_bot_exclusion]
      }
    }
  end

  def by_product_and_date
    sources = [
      { product_id: { terms: { field: "product_id" } } },
      date_histogram_source
    ]
    paginate(sources:).each_with_object({}) do |bucket, result|
      key = [
        bucket["key"]["product_id"],
        bucket_date_key(bucket)
      ]
      # At a DST fall-back the same local hour occurs twice, so two Elasticsearch
      # buckets can map onto the same wall-clock key; add instead of overwriting.
      result[key] = (result[key] || 0) + bucket["doc_count"]
    end
  end

  def by_product_and_country_and_state
    sources = [
      { product_id: { terms: { field: "product_id" } } },
      { country: { terms: { field: "country", missing_bucket: true } } },
      { state: { terms: { field: "state", missing_bucket: true } } }
    ]
    paginate(sources:).each_with_object({}) do |bucket, result|
      key = [
        bucket["key"]["product_id"],
        bucket["key"]["country"].presence,
        bucket["key"]["state"].presence,
      ]
      # Each search covers some of the months, so the same place can come back more than once.
      result[key] = (result[key] || 0) + bucket["doc_count"]
    end
  end

  def by_product_and_referrer_and_date
    sources = [
      { product_id: { terms: { field: "product_id" } } },
      { referrer_domain: { terms: { field: "referrer_domain" } } },
      date_histogram_source
    ]
    paginate(sources:).each_with_object(Hash.new(0)) do |bucket, hash|
      key = [
        bucket["key"]["product_id"],
        bucket["key"]["referrer_domain"],
        bucket_date_key(bucket),
      ]
      # See by_product_and_date: the DST fall-back hour needs adding, not overwriting.
      hash[key] += bucket["doc_count"]
    end
  end

  private
    def date_histogram_source
      histogram = { time_zone: @user.timezone_id, field: "timestamp", calendar_interval: @interval }
      # Hourly buckets are keyed by epoch milliseconds and formatted in Ruby (see
      # bucket_date_key). An offset-less hour string is ambiguous at a DST fall-back,
      # and Elasticsearch rejects the query when the formatted composite after_key no
      # longer parses back to the same instant.
      histogram[:format] = "yyyy-MM-dd" unless @interval == "hour"
      { date: { date_histogram: histogram } }
    end

    def bucket_date_key(bucket)
      value = bucket["key"]["date"]
      return value unless @interval == "hour"

      # Convert the bucket's epoch timestamp to a wall-clock hour in the seller's
      # timezone, e.g. "2026-07-16T13:00", matching CreatorAnalytics::Sales keys.
      Time.at(value.to_i / 1000).in_time_zone(@user.timezone).strftime("%Y-%m-%dT%H:%M")
    end

    def paginate(sources:)
      buckets = []
      full_pages = 0
      ProductPageView.index_names_for_dates(@dates.first, @dates.last).each_slice(MONTHS_PER_SEARCH) do |indices|
        body = build_body(sources)
        loop do
          # Out of budget means the walk cannot finish inside this request; stop rather than let
          # Rack::Timeout SIGTERM the worker mid-page with the buckets half-converted.
          raise CreatorAnalytics::Pagination::BudgetExceeded if CreatorAnalytics::Pagination.exhausted?(pages: full_pages)

          # Nil when none of these months has an index yet.
          response_agg = search(body, indices).aggregations.composite_agg
          break if response_agg.nil?

          buckets.concat(response_agg.buckets)
          break if response_agg.buckets.size < ES_MAX_BUCKET_SIZE

          full_pages += 1
          body[:aggs][:composite_agg][:composite][:after] = response_agg["after_key"]
        end
      end
      buckets
    rescue Elasticsearch::Transport::Transport::Errors::NotFound
      []
    end

    def search(body, indices)
      ProductPageView.search(
        body,
        index: indices.join(","),
        ignore_unavailable: true,
        max_concurrent_shard_requests: MAX_CONCURRENT_SHARD_REQUESTS
      )
    end

    def build_body(sources)
      {
        query: @query,
        size: 0,
        timeout: "60s",
        aggs: { composite_agg: { composite: { size: ES_MAX_BUCKET_SIZE, sources: } } }
      }
    end
end
