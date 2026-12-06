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
end
