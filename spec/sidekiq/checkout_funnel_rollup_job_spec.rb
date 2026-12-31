# frozen_string_literal: true

require "spec_helper"

describe CheckoutFunnelRollupJob, :elasticsearch_wait_for_refresh do
  let(:seller) { create(:user) }
  let(:other_seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:other_product) { create(:product, user: other_seller) }
  let(:now) { Time.utc(2026, 11, 20, 12) }

  def visit(product, guid, at: now - 2.hours, user_id: nil)
    EsClient.index(
      index: CheckoutPageView.index_name,
      id: SecureRandom.uuid,
      body: { product_id: product.id, seller_id: product.user_id, timestamp: at.iso8601, browser_guid: guid, user_id: }
    )
  end

  def purchase(product, at:, **attrs)
    create(:purchase, link: product, created_at: at, **attrs)
  end

  def row(product, date = now.to_date)
    CheckoutFunnelDaily.find_by(product_id: product.id, date:)
  end

  before do
    # The index is shared across examples; start from nothing.
    EsClient.delete_by_query(index: CheckoutPageView.index_name, conflicts: "proceed", refresh: true, body: { query: { match_all: {} } })
    travel_to(now)
  end

  it "runs on the long workers, which deploys do not restart" do
    expect(described_class.sidekiq_options["queue"]).to eq(:long)
  end

  it "counts unique visitors, not page loads" do
    3.times { visit(product, "g1") }
    visit(product, "g2")

    described_class.new.perform

    expect(row(product)).to have_attributes(seller_id: seller.id, visitors: 2, abandoned: 2)
  end

  it "does not count a visitor who bought, matched by browser_guid" do
    visit(product, "g1")
    visit(product, "g2")
    purchase(product, at: now - 1.hour, browser_guid: "g1")

    described_class.new.perform

    expect(row(product)).to have_attributes(visitors: 2, abandoned: 1)
  end

  it "matches by the signed-in user" do
    buyer = create(:user)
    visit(product, "g1", user_id: buyer.id)
    purchase(product, at: now - 1.hour, purchaser: buyer, browser_guid: "elsewhere")

    described_class.new.perform

    expect(row(product)).to have_attributes(visitors: 1, abandoned: 0)
  end

  it "matches by the email on the visitor's cart" do
    create(:cart, :guest, browser_guid: "g1", email: "Buyer@Example.com")
    visit(product, "g1")
    purchase(product, at: now - 1.hour, email: "buyer@example.com", browser_guid: "elsewhere")

    described_class.new.perform

    expect(row(product)).to have_attributes(visitors: 1, abandoned: 0)
  end

  it "only credits a purchase of the same product" do
    visit(product, "g1")
    purchase(other_product, at: now - 1.hour, browser_guid: "g1")

    described_class.new.perform

    expect(row(product)).to have_attributes(visitors: 1, abandoned: 1)
  end

  it "credits a purchase up to 24 hours after the last visit, not later and not before the first visit" do
    visit(product, "late", at: now - 10.hours)
    visit(product, "too-late", at: now - 10.hours)
    visit(product, "earlier", at: now - 3.hours)
    purchase(product, at: now - 10.hours + 23.hours, browser_guid: "late")
    purchase(product, at: now - 10.hours + 25.hours, browser_guid: "too-late")
    purchase(product, at: now - 4.hours, browser_guid: "earlier")

    # Two days on, the job re-runs the day and settles it.
    travel_to(now + 1.day)
    described_class.new.perform

    expect(row(product)).to have_attributes(visitors: 3, abandoned: 2)
  end

  it "keeps a mixed cart's sellers apart: each seller's row holds only that seller's line" do
    visit(product, "g1")
    visit(other_product, "g1")
    purchase(other_product, at: now - 1.hour, browser_guid: "g1")

    described_class.new.perform

    expect(row(product)).to have_attributes(seller_id: seller.id, visitors: 1, abandoned: 1)
    expect(row(other_product)).to have_attributes(seller_id: other_seller.id, visitors: 1, abandoned: 0)
  end

  it "is idempotent and re-settles a day when a later purchase arrives" do
    visit(product, "g1")
    described_class.new.perform
    expect(row(product).abandoned).to eq(1)

    purchase(product, at: now - 1.hour, browser_guid: "g1")
    described_class.new.perform
    described_class.new.perform

    expect(CheckoutFunnelDaily.where(product_id: product.id).count).to eq(1)
    expect(row(product)).to have_attributes(visitors: 1, abandoned: 0)
  end

  it "does not backfill days outside the recompute window" do
    visit(product, "g1", at: now - 10.days)

    described_class.new.perform

    expect(CheckoutFunnelDaily.where(product_id: product.id)).to be_empty
  end

  it "drops documents older than the retention window" do
    visit(product, "ancient", at: now - 14.months)

    described_class.new.perform

    EsClient.indices.refresh(index: CheckoutPageView.index_name)
    expect(EsClient.count(index: CheckoutPageView.index_name, body: { query: { term: { browser_guid: "ancient" } } })["count"]).to eq(0)
  end

  it "keeps every seller's rows for a day when the index is missing" do
    stale = CheckoutFunnelDaily.create!(
      seller_id: other_seller.id, product_id: other_product.id, date: now.to_date,
      visitors: 5, abandoned: 4, computed_at: now - 1.day
    )
    visit(product, "g1")

    allow(EsClient).to receive(:search).and_raise(Elasticsearch::Transport::Transport::Errors::NotFound.new("[404] no such index"))
    expect(ErrorNotifier).to receive(:notify).at_least(:once)

    described_class.new.perform

    expect(row(product)).to be_nil
    expect(stale.reload).to have_attributes(visitors: 5, abandoned: 4)
  end

  it "counts every page of a day that arrives in pages, and prunes only the rows it did not refresh" do
    stub_const("ES_MAX_BUCKET_SIZE", 2)
    other = create(:product, user: other_seller)
    3.times { |i| visit(product, "g#{i}") }
    visit(product, "g0")
    visit(other, "g0")
    # A row for a product with no visits today: it must go, whichever page it would have been on.
    gone = create(:product, user: seller)
    stale = CheckoutFunnelDaily.create!(
      seller_id: seller.id, product_id: gone.id, date: now.to_date,
      visitors: 9, abandoned: 9, computed_at: now - 1.day
    )

    described_class.new.perform

    expect(row(product)).to have_attributes(seller_id: seller.id, visitors: 3, abandoned: 3)
    expect(row(other)).to have_attributes(seller_id: other_seller.id, visitors: 1, abandoned: 1)
    expect(CheckoutFunnelDaily.exists?(stale.id)).to be(false)
  end

  it "does not prune a day whose read came back empty" do
    stale = CheckoutFunnelDaily.create!(
      seller_id: seller.id, product_id: product.id, date: now.to_date,
      visitors: 7, abandoned: 3, computed_at: now - 1.day
    )

    described_class.new.perform

    expect(stale.reload).to have_attributes(visitors: 7, abandoned: 3, computed_at: now - 1.day)
  end
end
