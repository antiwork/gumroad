# frozen_string_literal: true

require "spec_helper"

describe CreatorAnalytics::ReturningCustomers, :elasticsearch_wait_for_refresh do
  let(:seller) { create(:user, timezone: "UTC") }
  let(:book_one) { create(:product, user: seller, name: "Book one", price_cents: 100) }
  let(:book_two) { create(:product, user: seller, name: "Book two", price_cents: 100) }

  def buy(product, email, at, **attributes)
    create(:purchase, link: product, email:, created_at: at, **attributes)
  end

  def report(start_date: Date.new(2026, 1, 1), end_date: Date.new(2026, 1, 31))
    index_model_records(Purchase)
    described_class.new(seller:, start_date:, end_date:).as_json
  end

  def row(result, product)
    result[:products].find { _1[:product_permalink] == product.unique_permalink }
  end

  it "counts customers who had already bought on an earlier day, and their share of the revenue" do
    buy(book_one, "before@example.com", Time.utc(2025, 6, 1))
    buy(book_two, "before@example.com", Time.utc(2026, 1, 5))
    buy(book_one, "twice@example.com", Time.utc(2026, 1, 2))
    buy(book_two, "twice@example.com", Time.utc(2026, 1, 20))
    buy(book_one, "once@example.com", Time.utc(2026, 1, 3))

    expect(report[:summary]).to eq(customers: 3, returning_customers: 2, revenue_cents: 400, returning_revenue_cents: 200)
  end

  it "counts per product who bought anything again within 30, 60 and 90 days, also after the range ends" do
    { "a" => 30, "b" => 31, "c" => 60, "d" => 90, "e" => 91 }.each do |name, days|
      buy(book_one, "#{name}@example.com", Time.utc(2026, 1, 31))
      buy(book_two, "#{name}@example.com", Time.utc(2026, 1, 31) + days.days)
    end

    result = report

    expect(row(result, book_one)).to eq(
      product_permalink: book_one.unique_permalink,
      product_name: "Book one",
      customers: 5,
      returned_within_30_days: 1,
      returned_within_60_days: 3,
      returned_within_90_days: 4,
    )
    expect(row(result, book_two)).to be_nil
    expect(result[:summary]).to include(customers: 5, returning_customers: 0)
  end

  it "treats orders on the same day in the seller's time zone as one visit" do
    seller.update!(timezone: "Pacific Time (US & Canada)")
    buy(book_one, "sameday@example.com", Time.utc(2026, 1, 10, 20))
    buy(book_two, "sameday@example.com", Time.utc(2026, 1, 11, 4))

    result = report

    expect(result[:summary]).to include(customers: 1, returning_customers: 0)
    expect(row(result, book_one)).to include(customers: 1, returned_within_90_days: 0)
  end

  it "ignores free, refunded, charged back and failed orders, and other sellers' orders" do
    buy(book_one, "reader@example.com", Time.utc(2026, 1, 1))
    buy(create(:product, user: seller, price_cents: 0), "reader@example.com", Time.utc(2026, 1, 2))
    buy(book_two, "reader@example.com", Time.utc(2026, 1, 3), stripe_refunded: true)
    buy(book_two, "reader@example.com", Time.utc(2026, 1, 4), chargeback_date: Time.utc(2026, 1, 5))
    buy(book_two, "reader@example.com", Time.utc(2026, 1, 5), purchase_state: "failed")
    buy(create(:product), "reader@example.com", Time.utc(2026, 1, 6))

    result = report

    expect(result[:summary]).to eq(customers: 1, returning_customers: 0, revenue_cents: 100, returning_revenue_cents: 0)
    expect(result[:products].size).to eq(1)
  end

  it "does not count a membership renewal as coming back" do
    membership = create(:membership_product, user: seller)
    signup = create(:membership_purchase, link: membership, price_cents: 100, email: "member@example.com", created_at: Time.utc(2026, 1, 1))
    create(:purchase, link: membership, subscription: signup.subscription, email: "member@example.com", created_at: Time.utc(2026, 1, 31), price_cents: 100)

    result = report

    expect(result[:summary]).to include(customers: 1, returning_customers: 0)
    expect(row(result, membership)).to include(customers: 1, returned_within_30_days: 0)
  end

  it "counts a membership that starts with a free trial from its first payment" do
    membership = create(:membership_product, :with_free_trial_enabled, user: seller)
    trial = create(:free_trial_membership_purchase, link: membership, email: "member@example.com", created_at: Time.utc(2026, 1, 1))
    create(:free_trial_membership_purchase, link: membership, email: "left@example.com", created_at: Time.utc(2026, 1, 1))
    [Time.utc(2026, 1, 8), Time.utc(2026, 2, 8)].each do |charged_at|
      create(:purchase, link: membership, subscription: trial.subscription, email: "member@example.com", created_at: charged_at, price_cents: 300)
    end
    buy(book_one, "member@example.com", Time.utc(2026, 1, 20))

    result = report

    expect(result[:summary]).to eq(customers: 1, returning_customers: 1, revenue_cents: 400, returning_revenue_cents: 100)
    expect(row(result, membership)).to include(customers: 1, returned_within_30_days: 1)
    expect(report(start_date: Date.new(2026, 1, 10))[:summary]).to include(customers: 1, returning_customers: 1, revenue_cents: 100)
  end

  it "counts a membership whose first month was free from its first payment" do
    membership = create(:membership_product, user: seller)
    signup = create(:membership_purchase, link: membership, price_cents: 0, email: "member@example.com", created_at: Time.utc(2026, 1, 1), referrer: "https://t.co/abc")
    [Time.utc(2026, 2, 1), Time.utc(2026, 3, 1)].each do |charged_at|
      create(:purchase, link: membership, subscription: signup.subscription, email: "member@example.com", created_at: charged_at, price_cents: 300, referrer: "https://t.co/abc")
    end

    expect(report[:summary]).to include(customers: 0)
    february = report(start_date: Date.new(2026, 2, 1), end_date: Date.new(2026, 2, 28))
    expect(february[:summary]).to eq(customers: 1, returning_customers: 0, revenue_cents: 300, returning_revenue_cents: 0)
    expect(row(february, membership)).to include(customers: 1, returned_within_90_days: 0)
    expect(february[:referrers]).to match([include(referrer: "Twitter", customers: 1)])
    expect(report(start_date: Date.new(2026, 3, 1), end_date: Date.new(2026, 3, 31))[:summary]).to include(customers: 0)
  end

  it "still counts the first payment of a membership after its plan changed" do
    membership = create(:membership_product, user: seller)
    signup = create(:membership_purchase, link: membership, price_cents: 100, email: "member@example.com", created_at: Time.utc(2026, 1, 1))
    create(:purchase, link: membership, subscription: signup.subscription, email: "member@example.com", created_at: Time.utc(2026, 1, 31), price_cents: 100)
    signup.subscription.update_current_plan!(new_variants: membership.tiers, new_price: membership.default_price, skip_preparing_for_charge: true)

    expect(signup.reload.is_archived_original_subscription_purchase).to eq(true)
    expect(report[:summary]).to eq(customers: 1, returning_customers: 0, revenue_cents: 100, returning_revenue_cents: 0)
  end

  it "does not count a later payment in the place of a refunded first one" do
    membership = create(:membership_product, :with_free_trial_enabled, user: seller)
    trial = create(:free_trial_membership_purchase, link: membership, email: "member@example.com", created_at: Time.utc(2026, 1, 1))
    { Time.utc(2026, 1, 8) => true, Time.utc(2026, 1, 15) => false }.each do |charged_at, stripe_refunded|
      create(:purchase, link: membership, subscription: trial.subscription, email: "member@example.com", created_at: charged_at, price_cents: 300, stripe_refunded:)
    end

    expect(report[:summary]).to include(customers: 0)
  end

  it "counts each new customer under the referrer of their first order" do
    buy(book_one, "a@example.com", Time.utc(2026, 1, 1), referrer: "https://t.co/abc")
    buy(book_two, "a@example.com", Time.utc(2026, 1, 11), referrer: "direct")
    buy(book_one, "b@example.com", Time.utc(2026, 1, 1), referrer: "https://twitter.com/abc")
    buy(book_two, "b@example.com", Time.utc(2026, 3, 1), referrer: "https://twitter.com/abc")
    buy(book_one, "c@example.com", Time.utc(2026, 1, 1), was_product_recommended: true)

    expect(report[:referrers]).to eq([
                                       { referrer: "Twitter", customers: 2, returned_within_30_days: 1, returned_within_60_days: 2, returned_within_90_days: 2 },
                                       { referrer: "Recommended by Gumroad", customers: 1, returned_within_30_days: 0, returned_within_60_days: 0, returned_within_90_days: 0 },
                                     ])
  end

  it "leaves customers who had bought before the range out of the referrers" do
    buy(book_one, "before@example.com", Time.utc(2025, 6, 1), referrer: "https://t.co/abc")
    buy(book_two, "before@example.com", Time.utc(2026, 1, 5), referrer: "direct")

    result = report

    expect(result[:summary]).to include(customers: 1)
    expect(result[:referrers]).to eq([])
  end

  it "takes the referrer of the earliest order when a customer's first day has several" do
    buy(book_one, "reader@example.com", Time.utc(2026, 1, 1, 10), referrer: "direct")
    buy(book_two, "reader@example.com", Time.utc(2026, 1, 1, 9), referrer: "https://t.co/abc")

    expect(report[:referrers]).to match([include(referrer: "Twitter", customers: 1)])
  end

  it "takes partial refunds out of the revenue" do
    buy(book_one, "reader@example.com", Time.utc(2026, 1, 1)).refund_partial_purchase!(40, seller.id)

    expect(report[:summary]).to include(customers: 1, revenue_cents: 60)
  end

  it "gives the same counts when Elasticsearch answers in several pages" do
    stub_const("ES_MAX_BUCKET_SIZE", 2)
    stub_const("#{described_class}::VALUES_PER_QUERY", 1)
    buy(book_one, "a@example.com", Time.utc(2025, 1, 1))
    3.times { |day| buy(book_one, "a@example.com", Time.utc(2026, 1, 1 + day)) }
    buy(book_two, "b@example.com", Time.utc(2026, 1, 1))
    membership = create(:membership_product, :with_free_trial_enabled, user: seller)
    %w[c@example.com d@example.com].each do |email|
      trial = create(:free_trial_membership_purchase, link: membership, email:, created_at: Time.utc(2026, 1, 1))
      [Time.utc(2026, 1, 8), Time.utc(2026, 1, 15)].each do |charged_at|
        create(:purchase, link: membership, subscription: trial.subscription, email:, created_at: charged_at, price_cents: 100)
      end
    end

    expect(report[:summary]).to eq(customers: 4, returning_customers: 1, revenue_cents: 600, returning_revenue_cents: 300)
  end

  it "raises instead of returning partial counts when there are too many orders" do
    stub_const("ES_MAX_BUCKET_SIZE", 1)
    stub_const("#{described_class}::MAX_ORDER_PAGES", 1)
    buy(book_one, "a@example.com", Time.utc(2026, 1, 1))
    buy(book_one, "b@example.com", Time.utc(2026, 1, 1))

    expect { report }.to raise_error(CreatorAnalytics::Pagination::BudgetExceeded)
  end

  it "does not build global ordinals for every email address in the index" do
    buy(book_one, "reader@example.com", Time.utc(2025, 6, 1))
    index_model_records(Purchase)
    # Global ordinals exist only for an index with more than one segment, so this order gets its own.
    buy(book_one, "reader@example.com", Time.utc(2026, 1, 5)).__elasticsearch__.index_document

    result = described_class.new(seller:, start_date: Date.new(2026, 1, 1), end_date: Date.new(2026, 1, 31)).as_json

    expect(result[:summary]).to include(customers: 1, returning_customers: 1)
    stats = EsClient.indices.stats(index: Purchase.index_name, metric: "fielddata", fielddata_fields: "email.raw")
    expect(stats.dig("_all", "total", "fielddata", "fields")).to be_empty
  end

  it "returns zeroes without any orders" do
    expect(report).to eq(summary: { customers: 0, returning_customers: 0, revenue_cents: 0, returning_revenue_cents: 0 }, products: [], referrers: [])
  end
end
