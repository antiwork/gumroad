# frozen_string_literal: true

# Rebuilds seller_lifecycle_daily (gp#5125, +50% GMV plan section 4). Reads purchases, followers,
# wishlist adds and installments; writes only its own table, in batches, one row per seller.
#
# users and purchases are frozen tables: nothing here may change them, and the whole pass is a
# set of grouped reads over a bounded window plus one upsert per batch of BATCH_SIZE sellers.
class SellerLifecycleDailyRefreshService
  include DatabaseRoleRouting
  # Every grouped read is bounded by the rows of one batch: the session budget is 5 minutes per
  # statement, and 1,000 sellers with heavy histories did not fit (gp#5447).
  BATCH_SIZE = 200
  # The index the grouped 365-day GMV read dives into. MySQL skips index dives at
  # `eq_range_index_dive_limit` (200 on production) IN-list values and, for this read, then picks
  # the seller-only index and filters a year of purchases row by row: 200 sellers timed out at
  # 280s on the replica while 199 sellers took 0.14s (gp#5447, 2026-12-09). FORCE INDEX keeps the
  # composite (seller_id, purchase_state, created_at) range that made the same 200 finish in
  # 0.15s, and 1,000 sellers in 0.92s.
  GMV_INDEX = "index_purchases_on_seller_id_and_purchase_state_and_created_at"
  ACTIVE_WINDOW = 60.days
  LAPSED_WINDOW = 180.days
  DEMAND_WINDOW = 24.hours
  # The plan's demand signal is more than 50 page views on a dormant product (gp#5125 section 4).
  # The read below is per seller over their whole catalogue, and the signal is only raised for a
  # seller this pass did not call active: an active seller has a sale to prove demand already, and
  # skipping them keeps the query off the sellers with the longest view history.
  PAGE_VIEW_SIGNAL_THRESHOLD = 50
  PAGE_VIEW_WINDOW = 30.days
  # A trailing-90-day "drop" below this is one cheap sale moving, not a seller going quiet.
  AT_RISK_FLOOR_CENTS = 10_000
  NET_GMV = "price_cents - fee_cents"

  # `user_id_range` limits the keyset walk to sellers with a user id in the range (a shard of the
  # nightly pass); `nil` walks every seller.
  def self.call(now: Time.current, seller_ids: nil, user_id_range: nil)
    new(now: now, seller_ids: seller_ids, user_id_range: user_id_range).call
  end

  def initialize(now: Time.current, seller_ids: nil, user_id_range: nil)
    @now = now
    @seller_ids = seller_ids
    @user_id_range = user_id_range
  end

  # Returns the number of rows written.
  def call
    written = 0

    each_batch_of_sellers do |ids|
      # Every read of a batch is a grouped scan over frozen tables and tolerates a second of lag, so
      # it runs on the replica. Without the pin the upsert of the previous batch is a recent write and
      # mysql2_proxy sends the next batch's reads to the primary for proxy_delay. 24 shards running
      # that way held the primary's ReadIOPS at its 16,000 ceiling and paged
      # production-master-5-6-23-read-iops-at-ceiling on 2026-12-11 (gp#5671).
      rows = rows_for_batch(ids)
      next if rows.empty?

      # MySQL has no unique_by: the ON DUPLICATE KEY update keys off the unique index on user_id.
      SellerLifecycleDaily.upsert_all(rows)
      # The Relaunch holdout is frozen in the pass that decides who is in the cohort, so assignment
      # happens at trigger rather than when a seller first acts (gp#5125).
      RelaunchCohortAssignmentService.call(rows, now:)
      written += rows.size
    end

    written
  end

  private
    attr_reader :now

    # A batch whose read hits the 5-minute statement budget is read again one seller at a time, so
    # one oversized seller costs only their own row and not the whole shard: the job's `retry: 1`
    # runs the same read and times out the same way, which left a 24th of the table at yesterday's
    # rows (gp#5860). A seller who still times out alone keeps yesterday's row, and the timeout goes
    # to Sentry with the seller id so it is fixed in the read and not by a hand re-run.
    def rows_for_batch(ids)
      with_replica_database { rows_for(ids) }
    rescue ActiveRecord::QueryAborted => e
      if ids.size == 1
        ErrorNotifier.notify(e, service: self.class.name, read: "seller_batch", seller_id: ids.first)
        return []
      end

      ids.flat_map { |id| rows_for_batch([id]) }
    end

    def each_batch_of_sellers(&block)
      if @seller_ids
        @seller_ids.each_slice(BATCH_SIZE, &block)
      else
        each_page_of_seller_ids(&block)
      end
    end

    # Sellers are everyone with a product on record, deleted products included: their audience and
    # buyers are still real, and Relaunch works by re-publishing what they already had. So the ids
    # come from links itself, not from a filtered scan of users.
    #
    # `User.where(id: Link.select(:user_id)).in_batches` rendered as
    # `SELECT users.* FROM users WHERE users.id IN (SELECT links.user_id ...) ORDER BY users.id
    # LIMIT 200`, and MySQL answered it by walking users in primary-key order to fill the LIMIT: 21.7s
    # for the first batch and 39.9s for two on the production replica (gp#5447, 2026-12-08), more than
    # one batch ever gets inside the 5-minute statement budget. A keyset over links.user_id reads the
    # index_links_on_user_id key directly ("Using index for group-by", a loose distinct scan): the
    # whole population walked in 23,440 pages in 46.5s on the same replica, 0.002-0.013s a page. The
    # EXISTS keeps the old scope's meaning exactly — a link whose user row is gone is not a seller —
    # and costs nothing: it is a primary-key probe per row.
    def each_page_of_seller_ids
      cursor = @user_id_range ? @user_id_range.begin - 1 : 0
      upper = @user_id_range&.end
      loop do
        ids = with_replica_database do
          Link.where.not(user_id: nil)
              .where("links.user_id > ?", cursor)
              .where(upper ? ["links.user_id <= ?", upper] : nil)
              .where("EXISTS (SELECT 1 FROM users WHERE users.id = links.user_id)")
              .distinct
              .order(:user_id)
              .limit(BATCH_SIZE)
              .pluck(:user_id)
        end
        break if ids.empty?

        yield ids
        break if ids.size < BATCH_SIZE

        cursor = ids.last
      end
    end

    def rows_for(ids)
      windows = gmv_windows(ids)
      last_sales = last_sales_for(ids, windows)
      audience = Follower.active.where(followed_id: ids).group(:followed_id).count
      installments = Installment.where(seller_id: ids).group(:seller_id).maximum(:published_at)
      lapsed_buyers = lapsed_buyer_counts(ids)
      demand = demand_signals(ids)
      accounts = User.where(id: ids)
                     .pluck(:id, :last_sign_in_at, :confirmed_at, :deleted_at, :user_risk_state, :banned_at)
                     .index_by(&:first)
      states = ids.index_with do |id|
        _30d, gmv_90d, _365d, gmv_prior_90d, = windows.fetch(id, [0, 0, 0, 0])
        state_for(last_sales[id], gmv_90d, gmv_prior_90d)
      end
      busy_products = page_view_sellers(ids.reject { |id| states[id] == "active" })

      ids.map do |id|
        last_sale_at = last_sales[id]
        gmv_30d, gmv_90d, gmv_365d, gmv_prior_90d, = windows.fetch(id, [0, 0, 0, 0])
        account = accounts[id]
        state = states[id]
        signals = demand.fetch(id, [])
        signals += ["page_views"] if busy_products.include?(id)

        {
          user_id: id,
          state:,
          last_sale_at: last_sale_at,
          net_gmv_30d_cents: gmv_30d.to_i,
          net_gmv_90d_cents: gmv_90d.to_i,
          net_gmv_365d_cents: gmv_365d.to_i,
          net_gmv_prior_90d_cents: gmv_prior_90d.to_i,
          reachable_audience_count: audience.fetch(id, 0),
          lapsed_buyer_count: lapsed_buyers.fetch(id, 0),
          last_installment_sent_at: installments[id],
          last_sign_in_at: account&.second,
          send_eligible: send_eligible?(account),
          demand_signal_at: signals.present? ? now : nil,
          demand_signals: signals.presence,
          computed_at: now,
          created_at: now,
          updated_at: now,
        }
      end
    end

    # A sale that still counts as money earned. A full refund or a lost chargeback takes the money
    # back but leaves purchase_state at successful, setting only stripe_refunded or chargeback_date,
    # so successful alone keeps a refunded seller looking active and ranks them on the Creator Desk.
    # Purchase.counts_towards_volume is that set, and it keeps free sales, which are real activity
    # for recency and add nothing to net GMV.
    def earned
      Purchase.counts_towards_volume
    end

    # trailing 30 / 90 / 365-day net GMV, plus the 90 days before the trailing 90 for the drop signal.
    def gmv_windows(ids)
      recent = earned.from("purchases FORCE INDEX (#{GMV_INDEX})")
                     .where(seller_id: ids).where("created_at >= ?", now - 365.days)

      recent.group(:seller_id).pluck(
        :seller_id,
        Arel.sql("MAX(created_at)"),
        arel_sum_since(now - 30.days),
        arel_sum_since(now - 90.days),
        Arel.sql("SUM(#{NET_GMV})"),
        arel_sum_between(now - 180.days, now - 90.days)
      ).to_h do |id, last_sale_at, gmv_30d, gmv_90d, gmv_365d, gmv_prior_90d|
        [id, [gmv_30d, gmv_90d, gmv_365d, gmv_prior_90d, last_sale_at]]
      end
    end

    # The 365-day read already holds the newest sale of every seller who sold in that window. Only
    # the rest need the all-time read.
    #
    # That read is one descending scan per seller that stops at their newest sale that still counts,
    # not a grouped MAX(created_at). The refund and chargeback conditions of counts_towards_volume
    # are not in the index, so MAX cannot take the last index entry and walks every purchase of the
    # seller: one seller with a very long purchase history and no sale in a year timed out at 300s alone
    # on the production replica, with or without a 365-day lower bound, while ORDER BY created_at
    # DESC LIMIT 1 with the same conditions answered in under 0.1s (gp#5860, 2026-12-11).
    #
    # That read needs the same FORCE INDEX as gmv_windows and for the same reason: at 200 IN-list
    # values MySQL stops diving indexes and walks the whole purchase history of each seller instead
    # of the (seller_id, purchase_state, created_at) range. Measured on the production replica
    # 2026-12-10 over the ~180 sellers of a batch with no sale in 365 days: 21.1s and 48.7s plain
    # against 0.41s and 0.91s forced, same 48 ids and the same timestamps. Ungrouped, this read put
    # the pass back on a ~4 minute pace per batch after gp#5447 fixed the GMV read (gp#5671).
    def last_sales_for(ids, windows)
      last_sales = windows.transform_values(&:last)
      older_ids = ids - last_sales.keys
      return last_sales if older_ids.empty?

      last_sales.merge(last_sale_per_seller(older_ids))
    end

    # One statement for the whole batch: a UNION ALL of one descending scan per seller, each of which
    # stops at that seller's first row. One query per seller instead would put 200 round trips in a
    # batch, which measured 3.52s against 0.34s for a single grouped read at that size (gp#5447,
    # 2026-12-06); the union kept that shape at 0.18s for 175 sellers on the production replica
    # (gp#5860, 2026-12-11).
    def last_sale_per_seller(older_ids)
      selects = older_ids.map do |id|
        earned.from("purchases FORCE INDEX (#{GMV_INDEX})")
              .where(seller_id: id)
              .select("#{id} AS seller_id", "created_at")
              .order(created_at: :desc)
              .limit(1)
              .to_sql
      end
      rows = Purchase.connection.select_all("(#{selects.join(') UNION ALL (')})")
      rows.each_with_object({}) do |row, result|
        next if row["created_at"].nil?

        result[row["seller_id"].to_i] = row["created_at"]
      end
    end

    def arel_sum_since(time)
      Arel.sql(Purchase.sanitize_sql_array([
                                             "SUM(CASE WHEN created_at >= ? THEN #{NET_GMV} ELSE 0 END)", time
                                           ]))
    end

    def arel_sum_between(from, to)
      Arel.sql(Purchase.sanitize_sql_array([
                                             "SUM(CASE WHEN created_at >= ? AND created_at < ? THEN #{NET_GMV} ELSE 0 END)", from, to
                                           ]))
    end

    def demand_signals(ids)
      signals = Hash.new { |hash, key| hash[key] = [] }
      since = now - DEMAND_WINDOW

      Follower.where(followed_id: ids).where("created_at >= ?", since)
              .distinct.pluck(:followed_id).each { |id| signals[id] << "new_follower" }

      WishlistProduct.joins(:product).where(links: { user_id: ids })
                     .where("wishlist_products.created_at >= ?", since)
                     .distinct.pluck("links.user_id").each { |id| signals[id] << "wishlist_add" }

      signals
    end

    # The count the lifecycle email quotes ("1,840 customers can still hear from you", gp#5125
    # section 4): the seller's own buyers whose last purchase is older than LAPSED_WINDOW. It is read
    # off audience_members, one row per (seller, email), so it counts people and not order rows, and
    # `max_purchase_created_at` is a column on that row: no purchase history is walked here.
    # Members with no purchase at all are followers, and already counted in reachable_audience_count.
    def lapsed_buyer_counts(ids)
      AudienceMember.where(seller_id: ids)
                    .where("max_purchase_created_at < ?", now - LAPSED_WINDOW)
                    .group(:seller_id)
                    .count
    end

    # Sellers with more than PAGE_VIEW_SIGNAL_THRESHOLD page views on their products in the window.
    # Views live in Elasticsearch (ProductPageView), never in MySQL, so this is one bucketed count
    # per batch rather than a join into a frozen table.
    #
    # A failed read answers "no seller", not an error: the pass still has to write the row, and a
    # missing signal on one night must not abort the whole night's table. The failure goes to Sentry
    # so a broken or missing index is visible instead of silently reading as "no traffic".
    def page_view_sellers(ids)
      return Set.new if ids.empty?

      body = {
        size: 0,
        query: { bool: { filter: [
          { terms: { seller_id: ids } },
          { range: { timestamp: { gte: (now - PAGE_VIEW_WINDOW).iso8601 } } },
        ], must_not: [ProductPageView.analytics_bot_exclusion] } },
        aggs: { by_seller: { terms: { field: "seller_id", size: ids.size, min_doc_count: PAGE_VIEW_SIGNAL_THRESHOLD + 1 } } },
      }
      buckets = EsClient.search(index: ProductPageView.index_name, body:)["aggregations"]["by_seller"]["buckets"]
      buckets.map { |bucket| bucket["key"] }.to_set
    rescue Elasticsearch::Transport::Transport::Error, Faraday::ConnectionFailed, Faraday::TimeoutError => e
      ErrorNotifier.notify(e, service: self.class.name, read: "product_page_views", sellers: ids.size)
      Set.new
    end

    def state_for(last_sale_at, gmv_90d, gmv_prior_90d)
      return "never_sold" if last_sale_at.nil?
      return "lapsed" if last_sale_at < now - LAPSED_WINDOW
      # Recency first: a seller quiet for 60 days or more is dormant whatever their GMV did.
      return "dormant" if last_sale_at < now - ACTIVE_WINDOW
      return "at_risk" if gmv_prior_90d >= AT_RISK_FLOOR_CENTS && gmv_90d * 2 <= gmv_prior_90d

      "active"
    end

    # A confirmed, live account that is neither suspended nor flagged: User#account_active? and not
    # User#flagged?, read off the columns this batch already has instead of instantiating each
    # seller (gp#5125). banned_at is kept as a further exclusion but nothing in the app writes it:
    # the only banned_at writers are on links (User::Risk), and the column holds no row newer than
    # 2013, so suspension has to be read from user_risk_state or it is not read at all. We may have
    # taken a flagged seller's listings down ourselves, so they get no relaunch mail (gp#7220).
    # Suppression is applied at send time by the mailer; this is the cheap nightly gate, not the
    # final word.
    def send_eligible?(account)
      return false if account.nil?

      _id, _last_sign_in_at, confirmed_at, deleted_at, user_risk_state, banned_at = account
      confirmed_at.present? && deleted_at.nil? && banned_at.nil? &&
        !User::SUSPENDED_STATES.include?(user_risk_state) &&
        !User::FLAGGED_STATES.include?(user_risk_state)
    end
end
