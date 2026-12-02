# frozen_string_literal: true

class CheckoutPageView
  include Elasticsearch::Model

  index_name "checkout_page_views#{ENV.fetch("ES_INDEX_SUFFIX", "")}"

  settings number_of_shards: 1, number_of_replicas: 0

  mapping dynamic: :strict do
    indexes :product_id, type: :long
    indexes :seller_id, type: :long
    indexes :user_id, type: :long
    indexes :country, type: :keyword
    indexes :timestamp, type: :date
    indexes :browser_guid, type: :keyword
  end

  # Delete the documents of a buyer who asked to be erased. `browser_guids` is for guests, who have
  # no user_id.
  def self.erase!(user_id: nil, browser_guids: [])
    filters = []
    filters << { term: { user_id: } } if user_id
    filters << { terms: { browser_guid: browser_guids } } if browser_guids.present?
    return 0 if filters.empty?

    EsClient.delete_by_query(
      index: index_name,
      conflicts: "proceed",
      refresh: true,
      body: { query: { bool: { should: filters, minimum_should_match: 1 } } }
    )["deleted"].to_i
  end

  def self.delete_older_than!(time)
    EsClient.delete_by_query(
      index: index_name,
      conflicts: "proceed",
      body: { query: { range: { timestamp: { lt: time.utc.iso8601 } } } }
    )["deleted"].to_i
  end
end
