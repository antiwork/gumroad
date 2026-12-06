# frozen_string_literal: true

require "spec_helper"

describe GdprBuyerErasureService, :elasticsearch_wait_for_refresh do
  let(:admin) { create(:user) }

  it "removes the guest's checkout page views and leaves other visitors' alone" do
    create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-erase-guid")
    %w[buyer-erase-guid buyer-keep-guid].each do |guid|
      EsClient.index(index: CheckoutPageView.index_name, id: SecureRandom.uuid, body: { product_id: 1, seller_id: 2, timestamp: Time.current.iso8601, browser_guid: guid })
    end

    service = described_class.new("guest@example.com", performed_by: admin)
    service.perform!

    EsClient.indices.refresh(index: CheckoutPageView.index_name)
    left = EsClient.search(index: CheckoutPageView.index_name, body: { query: { terms: { browser_guid: %w[buyer-erase-guid buyer-keep-guid] } } })["hits"]["hits"].map { _1["_source"]["browser_guid"] }
    expect(left).to eq(["buyer-keep-guid"])
    expect(service.counts[:checkout_page_views]).to eq(1)
  end

  it "deletes the guest's views on a rerun after the first run could not reach the index" do
    create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-rerun-guid")
    EsClient.index(index: CheckoutPageView.index_name, id: SecureRandom.uuid, body: { product_id: 1, seller_id: 2, timestamp: Time.current.iso8601, browser_guid: "buyer-rerun-guid" })

    allow(CheckoutPageView).to receive(:erase!).and_raise(Faraday::ConnectionFailed, "elasticsearch down")
    expect { described_class.new("guest@example.com", performed_by: admin).perform! }.to raise_error(Faraday::ConnectionFailed)

    allow(CheckoutPageView).to receive(:erase!).and_call_original
    described_class.new("guest@example.com", performed_by: admin).perform!

    EsClient.indices.refresh(index: CheckoutPageView.index_name)
    expect(EsClient.search(index: CheckoutPageView.index_name, body: { query: { terms: { browser_guid: %w[buyer-rerun-guid] } } })["hits"]["hits"]).to be_empty
  end

  it "retries a browser GUID step a timed-out run could not reach, on a rerun" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-timeout-guid")
    EsClient.index(index: CheckoutPageView.index_name, id: SecureRandom.uuid, body: { product_id: 1, seller_id: 2, timestamp: Time.current.iso8601, browser_guid: "buyer-timeout-guid" })

    allow(CheckoutPageView).to receive(:erase!).and_raise(ActiveRecord::StatementTimeout, "timed out")
    first_run = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(first_run[:skipped]).to eq([:checkout_page_views])
    expect(purchase.reload.browser_guid).to be_nil
    expect(purchase.reload.json_data[Purchase::GDPR_BROWSER_GUIDS_KEY]).to eq(["buyer-timeout-guid"])

    allow(CheckoutPageView).to receive(:erase!).and_call_original
    described_class.new("guest@example.com", performed_by: admin).perform!

    EsClient.indices.refresh(index: CheckoutPageView.index_name)
    expect(EsClient.search(index: CheckoutPageView.index_name, body: { query: { terms: { browser_guid: %w[buyer-timeout-guid] } } })["hits"]["hits"]).to be_empty
    # The run that finished the step drops the copy, so nothing is left to retry. Read the column
    # itself: the json_data reader answers {} for a NULL column.
    expect(Purchase.where(id: purchase.id).pick(:json_data)).to be_nil
  end

  it "leaves no browser GUID copy behind on a run that finishes every GUID step" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-clean-guid")

    described_class.new("guest@example.com", performed_by: admin).perform!

    expect(purchase.reload.browser_guid).to be_nil
    expect(Purchase.where(id: purchase.id).pick(:json_data).to_h).not_to have_key(Purchase::GDPR_BROWSER_GUIDS_KEY)
  end

  it "retries the discover searches a timed-out run could not reach, on a rerun" do
    create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-search-guid")
    search = DiscoverSearch.create!(query: "art", ip_address: "1.2.3.4", browser_guid: "buyer-search-guid")

    runs = 0
    allow_any_instance_of(described_class).to receive(:anonymize_discover_searches!).and_wrap_original do |original, *args|
      runs += 1
      raise ActiveRecord::StatementTimeout, "timed out" if runs == 1
      original.call(*args)
    end

    first_run = described_class.new("guest@example.com", performed_by: admin).perform!
    expect(first_run[:skipped]).to eq([:discover_searches])
    expect(search.reload.browser_guid).to eq("buyer-search-guid")

    described_class.new("guest@example.com", performed_by: admin).perform!

    expect(search.reload.browser_guid).to be_nil
    expect(search.reload.ip_address).to be_nil
  end

  it "records a skip rather than a clean run when a retry copy exists but holds no GUID" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-empty-guid")
    # The shape a run leaves when the row had no room in json_data for the GUIDs: the column is already
    # nulled and the retry key is there but empty.
    purchase.update_columns(browser_guid: nil, json_data: { Purchase::GDPR_BROWSER_GUIDS_KEY => [] })

    result = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(result[:skipped]).to include(:browser_guid_snapshot)
  end
end
