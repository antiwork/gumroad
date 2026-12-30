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

  it "takes partial refunds out of the revenue" do
    buy(book_one, "reader@example.com", Time.utc(2026, 1, 1)).refund_partial_purchase!(40, seller.id)

    expect(report[:summary]).to include(customers: 1, revenue_cents: 60)
  end

  it "gives the same counts when Elasticsearch answers in several pages" do
    stub_const("ES_MAX_BUCKET_SIZE", 2)
    stub_const("#{described_class}::EMAILS_PER_QUERY", 1)
    buy(book_one, "a@example.com", Time.utc(2025, 1, 1))
    3.times { |day| buy(book_one, "a@example.com", Time.utc(2026, 1, 1 + day)) }
    buy(book_two, "b@example.com", Time.utc(2026, 1, 1))

    expect(report[:summary]).to eq(customers: 2, returning_customers: 1, revenue_cents: 400, returning_revenue_cents: 300)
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
    expect(report).to eq(summary: { customers: 0, returning_customers: 0, revenue_cents: 0, returning_revenue_cents: 0 }, products: [])
  end
end
