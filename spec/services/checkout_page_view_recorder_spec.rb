# frozen_string_literal: true

require "spec_helper"

describe CheckoutPageViewRecorder do
  let(:seller_a) { create(:user) }
  let(:seller_b) { create(:user) }
  let(:product_a) { create(:product, user: seller_a) }
  let(:product_b) { create(:product, user: seller_b) }
  let(:guid) { SecureRandom.uuid }

  def record(permalinks: [product_a.unique_permalink, product_b.unique_permalink], browser_guid: guid, logged_in_user: nil, current_seller_id: nil)
    described_class.new(permalinks:, browser_guid:, logged_in_user:, current_seller_id:, ip: "127.0.0.1").record!
  end

  def bodies
    ElasticsearchIndexerWorker.jobs.map { _1["args"].last }.select { _1["class_name"] == "CheckoutPageView" }.map { _1["body"] }
  end

  before { $redis.scan_each(match: "checkout_page_view:*") { $redis.del(_1) } }

  it "writes one document per cart line, each stamped with that line's own seller" do
    record

    expect(bodies.map { _1.slice("product_id", "seller_id") }).to contain_exactly(
      { "product_id" => product_a.id, "seller_id" => seller_a.id },
      { "product_id" => product_b.id, "seller_id" => seller_b.id },
    )
  end

  it "stores no ip, email or url" do
    record(logged_in_user: create(:user))

    expect(bodies.flat_map(&:keys).uniq).to match_array(%w[product_id seller_id timestamp country user_id browser_guid])
  end

  it "writes a single document for repeat loads inside the 30 minute window, per product" do
    record
    record
    record(permalinks: [product_a.unique_permalink])

    expect(bodies.size).to eq(2)
  end

  it "writes again once the window has passed" do
    record
    $redis.scan_each(match: "checkout_page_view:*") { $redis.del(_1) }
    record

    expect(bodies.size).to eq(4)
  end

  it "does nothing without a browser guid" do
    record(browser_guid: nil)

    expect(bodies).to be_empty
  end

  it "skips a seller's own lines and every line for a team member" do
    record(logged_in_user: seller_a, current_seller_id: seller_a.id)
    expect(bodies.map { _1["seller_id"] }).to eq([seller_b.id])

    ElasticsearchIndexerWorker.jobs.clear
    $redis.scan_each(match: "checkout_page_view:*") { $redis.del(_1) }
    record(logged_in_user: create(:user, is_team_member: true))
    expect(bodies).to be_empty
  end
end
