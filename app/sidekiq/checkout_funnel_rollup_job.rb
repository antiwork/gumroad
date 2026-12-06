# frozen_string_literal: true

# Rolls the checkout_page_views index up into checkout_funnel_daily: per product and UTC day, the
# unique visitors (distinct browser_guid) and how many of them did not buy that product.
#
# A visitor is abandoned when no successful purchase of the product, by the same browser_guid, the
# same signed-in user or the same cart email, falls between their first visit that day and
# Cart::ABANDONED_IF_UPDATED_BEFORE_AGO after their last. Re-runs the last RECOMPUTE_DAYS days so
# late purchases settle; no history before the index existed is backfilled.
class CheckoutFunnelRollupJob
  include Sidekiq::Job
  include RecurringLockTtl

  sidekiq_options retry: 3, queue: :low, lock: :until_executed
  recurring_lock_ttl max_attempt: 2.hours

  RECOMPUTE_DAYS = 3
  BATCH_SIZE = 1_000
  RETENTION = 13.months

  def perform
    today = Time.current.utc.to_date
    (today - (RECOMPUTE_DAYS - 1)..today).each { roll_up(_1) }
    CheckoutPageView.delete_older_than!(RETENTION.ago)
  end

  def roll_up(date)
    visits = visits_for(date)
    # A failed read is nil, not empty: an empty read cannot tell "no visits" from "no index", and
    # the delete below would then empty every seller's rows for the day.
    return if visits.nil?

    abandoned_visits = visits.each_slice(BATCH_SIZE).flat_map { |batch| unconverted(batch) }

    visitors = visits.group_by { _1[:product_id] }
    abandoned = abandoned_visits.group_by { _1[:product_id] }
    now = Time.current
    rows = visitors.map do |product_id, product_visits|
      {
        seller_id: product_visits.first[:seller_id], product_id:, date:,
        visitors: product_visits.size, abandoned: abandoned.fetch(product_id, []).size,
        computed_at: now, created_at: now, updated_at: now,
      }
    end
    # `where.not(product_id: [])` renders `1=1`, so an empty list here deletes every row for the
    # day. Prune only against a read that returned visits: an empty or failed read is not evidence
    # that the day had none.
    CheckoutFunnelDaily.where(date:).where.not(product_id: visitors.keys).delete_all if visitors.any?
    CheckoutFunnelDaily.upsert_all(rows) if rows.any?
  end

  private
    # One entry per (product, browser_guid) seen that day.
    def visits_for(date)
      range = { range: { timestamp: { gte: date.beginning_of_day.utc.iso8601, lt: (date + 1).beginning_of_day.utc.iso8601 } } }
      sources = [
        { product_id: { terms: { field: "product_id" } } },
        { seller_id: { terms: { field: "seller_id" } } },
        { browser_guid: { terms: { field: "browser_guid" } } },
      ]
      visits = []
      after_key = nil
      loop do
        composite = { size: ES_MAX_BUCKET_SIZE, sources: }
        composite[:after] = after_key if after_key
        body = {
          size: 0, query: range,
          aggs: { pairs: {
            composite:,
            aggs: { first_at: { min: { field: "timestamp" } }, last_at: { max: { field: "timestamp" } }, user: { max: { field: "user_id" } } },
          } },
        }
        agg = EsClient.search(index: CheckoutPageView.index_name, body:)["aggregations"]["pairs"]
        agg["buckets"].each do |bucket|
          key = bucket["key"]
          visits << {
            product_id: key["product_id"], seller_id: key["seller_id"], browser_guid: key["browser_guid"],
            first_at: Time.at(bucket["first_at"]["value"] / 1000.0).utc, last_at: Time.at(bucket["last_at"]["value"] / 1000.0).utc,
            user_id: bucket["user"]["value"]&.to_i,
          }
        end
        break if agg["buckets"].size < ES_MAX_BUCKET_SIZE

        after_key = agg["after_key"]
      end
      visits
    rescue Elasticsearch::Transport::Transport::Errors::NotFound => e
      # Nil, not []: the caller must be able to tell a missing index from a day with no visits.
      ErrorNotifier.notify(e, job: self.class.name, date: date.iso8601, index: CheckoutPageView.index_name)
      nil
    end

    def unconverted(batch)
      guids = batch.map { _1[:browser_guid] }.uniq
      product_ids = batch.map { _1[:product_id] }.uniq
      user_ids = batch.filter_map { _1[:user_id] }.uniq
      # No purchase outside this span can match a visit in this batch: every match window below
      # starts at a first_at and ends a day after a last_at. Bounding the queries to it is what
      # keeps them off the statement clock: an email with a long purchase history for a batch
      # product made `purchases_by(:email, ...)` scan rows no visit could ever match, and the whole
      # job died on MySQL's 5-minute max_execution_time for four nights in a row.
      window = batch.map { _1[:first_at] }.min..(batch.map { _1[:last_at] }.max + Cart::ABANDONED_IF_UPDATED_BEFORE_AGO)

      emails_by_guid = Cart.where(browser_guid: guids).where.not(email: nil).pluck(:browser_guid, :email).group_by(&:first).transform_values { |rows| rows.map { _2.downcase }.uniq }
      emails = emails_by_guid.values.flatten.uniq
      by_guid = purchases_by(:browser_guid, guids, product_ids, window)
      by_user = purchases_by(:purchaser_id, user_ids, product_ids, window)
      # MySQL matches emails case-insensitively; the hash lookups below must too.
      by_email = purchases_by(:email, emails, product_ids, window)

      batch.reject do |visit|
        window = visit[:first_at]..(visit[:last_at] + Cart::ABANDONED_IF_UPDATED_BEFORE_AGO)
        matches = by_guid[[visit[:browser_guid], visit[:product_id]]].to_a
        matches += by_user[[visit[:user_id], visit[:product_id]]].to_a if visit[:user_id]
        emails_by_guid.fetch(visit[:browser_guid], []).each { matches += by_email[[_1, visit[:product_id]]].to_a }
        matches.any? { window.cover?(_1) }
      end
    end

    # { [value, product_id] => [created_at, ...] }
    def purchases_by(column, values, product_ids, window)
      return {} if values.empty?

      Purchase.all_success_states.where(column => values, link_id: product_ids, created_at: window)
        .pluck(column, :link_id, :created_at)
        .group_by { |value, product_id, _| [column == :email ? value.downcase : value, product_id] }
        .transform_values { |rows| rows.map(&:last) }
    end
end
