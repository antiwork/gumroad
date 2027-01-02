# frozen_string_literal: true

require "spec_helper"

describe SellerLifecycleDailyRefreshService do
  let(:now) { Time.zone.parse("2026-12-08 04:10:00") }
  let(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller) }

  before do
    MerchantAccount.find_or_create_by!(
      user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id
    ) { _1.charge_processor_alive_at = Time.current }
  end

  # One product per sale so each sale can carry its own price; the factory computes the fee.
  def buy!(days_ago:, price_cents: 1_000)
    link = create(:product, user: seller, price_cents: price_cents)
    purchase = create(:purchase, link: link)
    purchase.update_columns(created_at: now - days_ago.days)
    purchase
  end

  def net_of(purchase)
    purchase.price_cents - purchase.fee_cents
  end

  def refresh!(seller_ids: [seller.id])
    described_class.call(now: now, seller_ids: seller_ids)
  end

  def lifecycle_for(user)
    SellerLifecycleDaily.find_by(user_id: user.id)
  end

  # One audience_members row per (seller, email): the shape the lapsed-buyer count reads.
  def audience_member!(last_purchase_days_ago:, email: nil)
    create(
      :audience_member,
      seller:,
      email: email || generate(:email),
      purchases: [{ created_at: (now - last_purchase_days_ago.days).iso8601 }],
    )
  end

  it "marks a seller with a recent sale active and records trailing net GMV" do
    purchase = buy!(days_ago: 10, price_cents: 2_000)

    expect(refresh!).to eq(1)

    row = lifecycle_for(seller)
    expect(row.state).to eq("active")
    expect(row.last_sale_at).to be_within(1.second).of(now - 10.days)
    expect(row.net_gmv_30d_cents).to eq(net_of(purchase))
    expect(row.net_gmv_90d_cents).to eq(net_of(purchase))
    expect(row.net_gmv_365d_cents).to eq(net_of(purchase))
    expect(row.net_gmv_365d_cents).to be > 0
  end

  it "counts only successful sales" do
    failed = create(:failed_purchase, link: product)
    failed.update_columns(created_at: now - 5.days)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("never_sold")
    expect(row.net_gmv_30d_cents).to eq(0)
  end

  it "marks a seller with no sale in 180 days lapsed and keeps the sale in the 365-day window" do
    purchase = buy!(days_ago: 200, price_cents: 4_000)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("lapsed")
    expect(row.net_gmv_90d_cents).to eq(0)
    expect(row.net_gmv_365d_cents).to eq(net_of(purchase))
  end

  it "marks a seller whose trailing 90 days fell by half at_risk" do
    earlier = buy!(days_ago: 120, price_cents: 20_000)
    recent = buy!(days_ago: 10, price_cents: 2_000)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("at_risk")
    expect(row.net_gmv_prior_90d_cents).to eq(net_of(earlier))
    expect(row.net_gmv_90d_cents).to eq(net_of(recent))
  end

  it "marks a seller quiet for 60+ days dormant even when their trailing 90 days halved" do
    buy!(days_ago: 150, price_cents: 20_000)
    buy!(days_ago: 100, price_cents: 1_000)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("dormant")
    expect(row.last_sale_at).to be_within(1.second).of(now - 100.days)
  end

  it "reads the last sale of a seller with no sale in 365 days from all time" do
    buy!(days_ago: 400)

    refresh!

    expect(lifecycle_for(seller).last_sale_at).to be_within(1.second).of(now - 400.days)
  end

  it "records reachable audience and the demand signals of the last 24 hours" do
    buy!(days_ago: 200)
    create(:follower, followed_id: seller.id, created_at: now - 1.hour, confirmed_at: now - 1.hour)
    wishlist = create(:wishlist, user: create(:user))
    create(:wishlist_product, wishlist: wishlist, product: product, created_at: now - 1.hour)

    refresh!

    row = lifecycle_for(seller)
    expect(row.reachable_audience_count).to eq(1)
    expect(row.demand_signals).to match_array(%w[new_follower wishlist_add])
    expect(row.demand_signal_at).to be_within(1.second).of(now)
  end

  describe "the lapsed-buyer count" do
    it "counts the buyers whose last purchase is older than the lapsed window" do
      buy!(days_ago: 400)
      audience_member!(last_purchase_days_ago: 200)
      audience_member!(last_purchase_days_ago: 201)
      audience_member!(last_purchase_days_ago: 30)

      refresh!

      expect(lifecycle_for(seller).lapsed_buyer_count).to eq(2)
    end

    # A follower never bought anything, so they are in reachable_audience_count and not here: this
    # count is of the people who can be told "you used to buy from me".
    it "does not count a member with no purchase, or one at exactly the window edge" do
      create(:audience_member, seller:, follower: {})
      audience_member!(last_purchase_days_ago: described_class::LAPSED_WINDOW.in_days.to_i)

      refresh!

      expect(lifecycle_for(seller).lapsed_buyer_count).to eq(0)
    end

    it "counts only the seller's own buyers across a batch of several sellers" do
      other = create(:user)
      create(:product, user: other)
      audience_member!(last_purchase_days_ago: 200)
      create(:audience_member, seller: other, purchases: [{ created_at: (now - 300.days).iso8601 }])

      described_class.call(now:, seller_ids: [seller.id, other.id])

      expect(lifecycle_for(seller).lapsed_buyer_count).to eq(1)
      expect(lifecycle_for(other).lapsed_buyer_count).to eq(1)
    end
  end

  describe "the page-view signal", :elasticsearch_wait_for_refresh do
    def add_page_views!(count:, days_ago: 1)
      count.times { add_page_view(product, (now - days_ago.days).iso8601) }
    end

    it "raises page_views for a quiet seller with more than 50 views in the window" do
      buy!(days_ago: 100)
      add_page_views!(count: described_class::PAGE_VIEW_SIGNAL_THRESHOLD + 1)

      refresh!

      row = lifecycle_for(seller)
      expect(row.state).to eq("dormant")
      expect(row.demand_signals).to include("page_views")
      expect(row.demand_signal_at).to be_within(1.second).of(now)
    end

    it "does not raise page_views at exactly 50 views" do
      buy!(days_ago: 100)
      add_page_views!(count: described_class::PAGE_VIEW_SIGNAL_THRESHOLD)

      refresh!

      expect(lifecycle_for(seller).demand_signals).to be_blank
    end

    it "does not raise page_views for historical Bytespider traffic" do
      buy!(days_ago: 100)
      (described_class::PAGE_VIEW_SIGNAL_THRESHOLD + 1).times do
        add_page_view(product, (now - 1.day).iso8601, browser_fingerprint: ProductPageView::BYTESPIDER_FINGERPRINT)
      end

      refresh!

      expect(lifecycle_for(seller).demand_signals).to be_blank
    end

    it "ignores views older than the window" do
      buy!(days_ago: 100)
      add_page_views!(count: described_class::PAGE_VIEW_SIGNAL_THRESHOLD + 1, days_ago: 40)

      refresh!

      expect(lifecycle_for(seller).demand_signals).to be_blank
    end

    # A seller with a sale already has proof of demand, and this signal is meant to surface the
    # sellers who have interest and nothing to show for it.
    it "does not raise page_views for an active seller" do
      buy!(days_ago: 10)
      add_page_views!(count: described_class::PAGE_VIEW_SIGNAL_THRESHOLD + 10)

      refresh!

      row = lifecycle_for(seller)
      expect(row.state).to eq("active")
      expect(row.demand_signals).to be_blank
    end

    # One bad night of the view index must not cost the whole night's table.
    it "still writes the row when the view read fails" do
      buy!(days_ago: 100)
      allow(EsClient).to receive(:search).and_raise(Faraday::ConnectionFailed.new("connection refused"))
      allow(ErrorNotifier).to receive(:notify)

      expect(refresh!).to eq(1)

      row = lifecycle_for(seller)
      expect(row.state).to eq("dormant")
      expect(row.demand_signals).to be_blank
      expect(ErrorNotifier).to have_received(:notify)
        .with(instance_of(Faraday::ConnectionFailed), hash_including(read: "product_page_views"))
    end
  end

  # The enumeration used to be `User.where(id: Link.select(:user_id)).in_batches`, which MySQL ran as a
  # primary-key walk of users filtered by an IN (subquery): 21.7s for the first 200 sellers on the
  # production replica, so no run ever reached its first upsert (gp#5447). It is a keyset over
  # links.user_id now, and a seller with several products must still appear in exactly one page.
  it "pages the whole seller population once each, in id order, with no seller repeated" do
    other = create(:user)
    create(:product, user: other)
    create(:product, user: other)
    buy!(days_ago: 10)
    stub_const("SellerLifecycleDailyRefreshService::BATCH_SIZE", 1)

    pages = []
    described_class.new(now: now).send(:each_batch_of_sellers) { |ids| pages << ids }

    expect(pages.flatten).to eq(pages.flatten.sort)
    expect(pages.flatten).to include(seller.id, other.id)
    expect(pages.flatten.count(seller.id)).to eq(1)
    expect(pages.flatten.count(other.id)).to eq(1)
    expect(pages.size).to be > 1
  end

  it "walks only the sellers inside a user id range, ends included" do
    other = create(:user)
    create(:product, user: other)
    buy!(days_ago: 10)
    low, high = [seller.id, other.id].minmax

    pages = []
    described_class.new(now: now, user_id_range: high..high).send(:each_batch_of_sellers) { |ids| pages << ids }
    expect(pages.flatten).to eq([high])

    pages = []
    described_class.new(now: now, user_id_range: low..high).send(:each_batch_of_sellers) { |ids| pages << ids }
    expect(pages.flatten).to include(low, high)
  end

  it "writes one row per seller however often it runs" do
    buy!(days_ago: 10)

    2.times { refresh! }

    expect(SellerLifecycleDaily.where(user_id: seller.id).count).to eq(1)
  end

  it "marks an unbanned confirmed account eligible to send" do
    buy!(days_ago: 10)

    refresh!

    expect(lifecycle_for(seller).send_eligible).to be(true)
  end

  # users.banned_at is not the suspension flag: nothing in the app writes it (the only writers are
  # on links), so eligibility has to read user_risk_state and deleted_at (gp#5125).
  it "marks a suspended seller ineligible to send" do
    buy!(days_ago: 10)
    seller.update_column(:user_risk_state, User::SUSPENDED_STATES.first)

    refresh!

    expect(lifecycle_for(seller).send_eligible).to be(false)
  end

  User::FLAGGED_STATES.each do |risk_state|
    it "marks a #{risk_state} seller ineligible to send and keeps them out of the Relaunch cohort" do
      buy!(days_ago: 400, price_cents: 4_000)
      create(:follower, followed_id: seller.id, created_at: now - 40.days, confirmed_at: now - 40.days)
      seller.update_column(:user_risk_state, risk_state)

      refresh!

      expect(lifecycle_for(seller)).to have_attributes(state: "lapsed", send_eligible: false)
      expect(Marketing::HoldoutAssignment.where(user_id: seller.id)).to be_empty
    end
  end

  it "marks a deleted seller ineligible to send" do
    buy!(days_ago: 10)
    seller.update_column(:deleted_at, now - 1.day)

    refresh!

    expect(lifecycle_for(seller).send_eligible).to be(false)
  end

  it "keeps a suspended seller out of the Relaunch cohort" do
    buy!(days_ago: 400, price_cents: 4_000)
    create(:follower, followed_id: seller.id, created_at: now - 40.days, confirmed_at: now - 40.days)
    seller.update_column(:user_risk_state, User::SUSPENDED_STATES.first)

    refresh!

    expect(Marketing::HoldoutAssignment.where(program: Marketing::HoldoutAssignment::RELAUNCH_V1).count).to eq(0)
  end

  # The Relaunch coin is frozen in the pass that decides who is in the cohort, so a seller is assigned
  # when they trigger, not when they first open Relaunch (gp#5125).
  it "freezes a Relaunch assignment for a seller it puts in the cohort" do
    purchase = buy!(days_ago: 400, price_cents: 4_000)
    # A seller with no audience cannot be mailed, so they are not in the trial yet.
    create(:follower, followed_id: seller.id, created_at: now - 40.days, confirmed_at: now - 40.days)

    refresh!

    assignment = Marketing::HoldoutAssignment.find_by(user_id: seller.id, program: Marketing::HoldoutAssignment::RELAUNCH_V1)
    expect(assignment).to have_attributes(
      dormancy_band: "lapsed_12m_plus",
      gmv_band: Marketing::HoldoutAssignment.gmv_band_for(net_of(purchase))
    )
  end

  # A refund leaves purchase_state at successful and sets only stripe_refunded, so this pass must
  # read the money back out: a fully refunded sale is not activity and not GMV.
  it "does not count a fully refunded sale as a sale or as GMV" do
    purchase = buy!(days_ago: 10, price_cents: 2_000)
    purchase.update_columns(stripe_refunded: true)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("never_sold")
    expect(row.last_sale_at).to be_nil
    expect(row.net_gmv_30d_cents).to eq(0)
    expect(row.net_gmv_90d_cents).to eq(0)
    expect(row.net_gmv_365d_cents).to eq(0)
  end

  it "does not count a lost chargeback as a sale or as GMV" do
    purchase = buy!(days_ago: 10, price_cents: 2_000)
    purchase.update_columns(chargeback_date: now - 5.days)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("never_sold")
    expect(row.last_sale_at).to be_nil
    expect(row.net_gmv_365d_cents).to eq(0)
  end

  it "still counts a won chargeback as a sale and as GMV" do
    purchase = buy!(days_ago: 10, price_cents: 2_000)
    purchase.update_columns(chargeback_date: now - 5.days)
    purchase.update!(chargeback_reversed: true)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("active")
    expect(row.last_sale_at).to be_within(1.second).of(now - 10.days)
    expect(row.net_gmv_365d_cents).to eq(net_of(purchase))
  end

  # A free sale is real activity, so it keeps a seller's recency even though it adds no GMV.
  it "keeps a free sale for recency" do
    buy!(days_ago: 10, price_cents: 0)

    refresh!

    row = lifecycle_for(seller)
    expect(row.state).to eq("active")
    expect(row.last_sale_at).to be_within(1.second).of(now - 10.days)
    expect(row.net_gmv_365d_cents).to eq(0)
  end

  it "does not put an active seller in the Relaunch cohort" do
    buy!(days_ago: 10)
    create(:follower, followed_id: seller.id, created_at: now - 40.days, confirmed_at: now - 40.days)

    refresh!

    expect(Marketing::HoldoutAssignment.where(program: Marketing::HoldoutAssignment::RELAUNCH_V1).count).to eq(0)
  end

  # gp#5671: the upsert of one batch is a write, and mysql2_proxy sends every later read on the
  # thread to the primary for proxy_delay. Left unpinned, 24 shards of the nightly pass held the
  # primary's ReadIOPS at its 16,000 ceiling and paged the read-IOPS alarm on 2026-12-11, so both
  # the seller walk and each batch's reads ask for the replica explicitly.
  it "reads the seller walk and each batch on the replica, not the primary" do
    allow(ApplicationRecord).to receive(:replica_roles_configured?).and_return(true)
    role = nil
    allow(ApplicationRecord).to receive(:connected_to).and_wrap_original do |_method, **options, &block|
      previous = role
      role = options[:role]
      block.call
    ensure
      role = previous
    end
    reads = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql = payload[:sql].to_s
      next unless sql.match?(/\ASELECT/i)
      reads << [sql, role]
    end
    begin
      # A range walk, so the id enumeration runs as well as the batch reads.
      described_class.call(now: now, user_id_range: 0..seller.id)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    walk_and_batch = reads.select { |sql, _| sql.match?(/FROM `?links`?/i) || sql.match?(/FROM purchases/i) }
    expect(walk_and_batch.map(&:first).grep(/FROM `?links`?/i)).not_to be_empty
    expect(walk_and_batch.map(&:first).grep(/FROM purchases/i)).not_to be_empty
    expect(walk_and_batch.map(&:last).uniq).to eq([:reading])
  end

  # gp#5447: a batch of exactly BATCH_SIZE sellers is where the GMV read timed out in production.
  # MySQL skips index dives at `eq_range_index_dive_limit` IN-list values (200 there), lost the
  # composite range on purchases, and then filtered a year of rows one by one. FORCE INDEX is the
  # fix, so the SQL that the job really runs has to carry it.
  it "reads the batch GMV through the composite seller index" do
    sql = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql << payload[:sql] if payload[:sql].to_s.include?("price_cents")
    end
    begin
      refresh!
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    gmv_reads = sql.grep(/FROM purchases/i)
    expect(gmv_reads).not_to be_empty
    expect(gmv_reads).to all(include("FORCE INDEX (#{described_class::GMV_INDEX})"))
  end

  # gp#5671: the all-time last-sale read is the same shape as the GMV read and had lost the same
  # index. A seller whose last sale is older than the 365-day window takes the second path in
  # last_sales_for, which walked that seller's whole purchase history: 21.1s and 48.7s for one
  # batch plain against 0.41s and 0.91s forced on the production replica (2026-12-10). Both reads
  # of purchases in one rows_for now carry the forced index.
  it "reads the all-time last sale through the composite seller index too" do
    buy!(days_ago: 400)
    other = create(:user)
    create(:product, user: other)

    sql = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql << payload[:sql] if payload[:sql].to_s.match?(/FROM purchases/i)
    end
    begin
      refresh!(seller_ids: [seller.id, other.id])
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    # One GMV read for the batch, then one union of last-sale scans for the sellers with no sale in
    # 365 days (one subquery each, one statement).
    expect(sql.size).to eq(2)
    expect(sql).to all(include("FORCE INDEX (#{described_class::GMV_INDEX})"))
  end

  # gp#5860: a grouped MAX(created_at) through counts_towards_volume walked every purchase of one
  # seller with a very long purchase history and timed out at 300s alone. The read is a descending scan
  # that stops at the newest sale that still counts.
  describe "the all-time last sale" do
    it "reads it as a descending scan that stops at one row" do
      buy!(days_ago: 400)

      sql = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        sql << payload[:sql] if payload[:sql].to_s.match?(/FROM purchases/i)
      end
      begin
        refresh!
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      last_sale_read = sql.last
      expect(last_sale_read).to match(/ORDER BY .*created_at.* DESC/i)
      expect(last_sale_read).to match(/LIMIT 1/i)
      expect(last_sale_read).not_to match(/MAX\(/i)
      expect(lifecycle_for(seller).last_sale_at).to be_within(1.second).of(now - 400.days)
    end

    it "skips newer refunded and lost-chargeback sales to the newest sale that counts" do
      buy!(days_ago: 500)
      buy!(days_ago: 420).update_columns(stripe_refunded: true)
      buy!(days_ago: 410).update_columns(chargeback_date: now - 405.days)

      refresh!

      expect(lifecycle_for(seller).last_sale_at).to be_within(1.second).of(now - 500.days)
    end

    it "leaves last_sale_at empty for a seller who never sold" do
      refresh!

      expect(lifecycle_for(seller).last_sale_at).to be_nil
    end
  end

  # gp#5860: one oversized seller made a whole batch hit the statement budget, and the job's single
  # retry ran the same read again, so the shard lost its range. A timed-out batch is read again one
  # seller at a time, and only a seller who still times out alone is skipped.
  describe "a batch read that times out" do
    let(:other) { create(:user) }

    before do
      create(:product, user: other)
      allow(ErrorNotifier).to receive(:notify)
    end

    it "writes every other seller of the batch and reports the one that timed out" do
      buy!(days_ago: 10)
      service = described_class.new(now:, seller_ids: [seller.id, other.id])
      allow(service).to receive(:rows_for).and_call_original
      allow(service).to receive(:rows_for).with(match_array([seller.id, other.id]))
        .and_raise(ActiveRecord::StatementTimeout)
      allow(service).to receive(:rows_for).with([other.id])
        .and_raise(ActiveRecord::StatementTimeout)

      expect(service.call).to eq(1)

      expect(lifecycle_for(seller).state).to eq("active")
      expect(lifecycle_for(other)).to be_nil
      expect(ErrorNotifier).to have_received(:notify).once
        .with(instance_of(ActiveRecord::StatementTimeout), hash_including(read: "seller_batch", seller_id: other.id))
    end

    it "does not split a batch that does not time out" do
      service = described_class.new(now:, seller_ids: [seller.id, other.id])
      allow(service).to receive(:rows_for).and_call_original

      expect(service.call).to eq(2)

      expect(service).to have_received(:rows_for).once
      expect(ErrorNotifier).not_to have_received(:notify)
    end
  end
end
