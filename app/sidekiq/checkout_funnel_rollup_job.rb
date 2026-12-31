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

  # The long workers are not restarted by deploys. A night's roll-up takes 87 to 113 minutes and
  # every deploy on the regular workers killed it mid-run, leaving the days it had not written
  # yet stale (gp#7117).
  sidekiq_options retry: 3, queue: :long, lock: :until_executed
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
    # A day is ~700k visits across ~470k products. Counting them as they stream past keeps this to
    # two integer tallies per product: holding the day's visits and their groups at once needed
    # ~880MB and the OOM killer ended the job (and left no retry entry behind) on 2026-12-06.
    visitors = Hash.new(0)
    sellers = {}
    abandoned = Hash.new(0)
    # A failed read must not look like an empty day: an empty read cannot tell "no visits" from
    # "no index", and pruning against it would empty every seller's rows. `visits_for` answers
    # false and nothing is written.
    read = visits_for(date) do |batch|
      batch.each_slice(BATCH_SIZE) do |slice|
        slice.each do |visit|
          visitors[visit[:product_id]] += 1
          sellers[visit[:product_id]] ||= visit[:seller_id]
        end
        uncollected = unconverted(slice)
        uncollected.each { |visit| abandoned[visit[:product_id]] += 1 }
      end
    end
    return unless read
    return if visitors.empty?

    now = Time.current
    rows = visitors.map do |product_id, count|
      {
        seller_id: sellers[product_id], product_id:, date:,
        visitors: count, abandoned: abandoned[product_id],
        computed_at: now, created_at: now, updated_at: now,
      }
    end
    rows.each_slice(BATCH_SIZE) { CheckoutFunnelDaily.upsert_all(_1) }
    # Prune by timestamp rather than `where.not(product_id: <every product>)`: a day's product list
    # is ~470k ids, and any row this run did not refresh still carries an older `computed_at`.
    CheckoutFunnelDaily.where(date:).where("computed_at < ?", now).delete_all
  end

  private
    # One entry per (product, browser_guid) seen that day, yielded one ES page at a time so the
    # caller never holds the whole day. Answers true when the read finished, false when it failed.
    def visits_for(date)
      range = { range: { timestamp: { gte: date.beginning_of_day.utc.iso8601, lt: (date + 1).beginning_of_day.utc.iso8601 } } }
      sources = [
        { product_id: { terms: { field: "product_id" } } },
        { seller_id: { terms: { field: "seller_id" } } },
        { browser_guid: { terms: { field: "browser_guid" } } },
      ]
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
        batch = agg["buckets"].map do |bucket|
          key = bucket["key"]
          {
            product_id: key["product_id"], seller_id: key["seller_id"], browser_guid: key["browser_guid"],
            first_at: Time.at(bucket["first_at"]["value"] / 1000.0).utc, last_at: Time.at(bucket["last_at"]["value"] / 1000.0).utc,
            user_id: bucket["user"]["value"]&.to_i,
          }
        end
        yield batch if batch.any?
        break if agg["buckets"].size < ES_MAX_BUCKET_SIZE

        after_key = agg["after_key"]
      end
      true
    rescue Elasticsearch::Transport::Transport::Errors::NotFound => e
      # False, not an empty page: the caller must be able to tell a missing index from a day with
      # no visits, and must write nothing when the index is gone.
      ErrorNotifier.notify(e, job: self.class.name, date: date.iso8601, index: CheckoutPageView.index_name)
      false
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
