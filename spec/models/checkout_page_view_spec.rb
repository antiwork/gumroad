# frozen_string_literal: true

require "spec_helper"

describe CheckoutPageView, :elasticsearch_wait_for_refresh do
  def add_view(body)
    EsClient.index(index: described_class.index_name, id: SecureRandom.uuid, body: { timestamp: Time.current.iso8601, product_id: 1, seller_id: 2 }.merge(body))
  end

  # The index is shared across examples, so assert only on this example's guids.
  def guids(*mine)
    EsClient.indices.refresh(index: described_class.index_name)
    EsClient.search(index: described_class.index_name, body: { size: 100, query: { terms: { browser_guid: mine } } })["hits"]["hits"].map { _1["_source"]["browser_guid"] }
  end

  it "has a strict mapping with no ip, email or url field" do
    expect { add_view(ip_address: "1.2.3.4") }.to raise_error(Elasticsearch::Transport::Transport::Errors::BadRequest)
  end

  describe ".erase!" do
    it "removes a user's documents and the given guests' documents, and nobody else's" do
      add_view(user_id: 7, browser_guid: "own")
      add_view(browser_guid: "guest")
      add_view(user_id: 8, browser_guid: "other")

      expect(described_class.erase!(user_id: 7, browser_guids: ["guest"])).to eq(2)
      expect(guids("own", "guest", "other")).to eq(["other"])
    end

    it "does nothing without an identity" do
      add_view(browser_guid: "x")
      expect(described_class.erase!).to eq(0)
      expect(guids("x")).to eq(["x"])
    end
  end

  describe ".delete_older_than!" do
    it "removes documents past the cutoff" do
      add_view(browser_guid: "old", timestamp: 14.months.ago.iso8601)
      add_view(browser_guid: "new")

      described_class.delete_older_than!(13.months.ago)
      expect(guids("old", "new")).to eq(["new"])
    end
  end
end
