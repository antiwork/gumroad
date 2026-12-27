# frozen_string_literal: true

require "digest"

class ProductPageView
  include Elasticsearch::Model

  # Older crawler views remain indexed, so seller-facing counts exclude their recorded fingerprint.
  BYTESPIDER_USER_AGENT = "Mozilla/5.0 (compatible; Bytespider; spider-feedback@bytedance.com) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/70.0.0.0 Safari/537.36"
  BYTESPIDER_FINGERPRINT = Digest::MD5.hexdigest([BYTESPIDER_USER_AGENT, nil].join(","))

  def self.analytics_bot_exclusion
    { term: { browser_fingerprint: BYTESPIDER_FINGERPRINT } }
  end

  index_name "product_page_views#{ENV.fetch("ES_INDEX_SUFFIX", "")}"

  def self.index_name_from_body(body)
    USE_ES_ALIASES ? "#{index_name}-#{body["timestamp"].first(7)}" : index_name
  end

  # Production keeps one index for each month. A search through the alias reads all of them, so a
  # caller that knows its dates should name the months. An index is named by the date written in
  # the event's timestamp, in the time zone of the writer, so it can be a day off the UTC date.
  def self.index_names_for_dates(start_date, end_date)
    return [index_name] unless USE_ES_ALIASES

    first_month = (start_date - 1.day).beginning_of_month
    last_month = (end_date + 1.day).beginning_of_month
    (first_month..last_month).select { _1.day == 1 }.map { "#{index_name}-#{_1.strftime("%Y-%m")}" }
  end

  settings number_of_shards: 1, number_of_replicas: 0

  mapping dynamic: :strict do
    indexes :product_id, type: :long
    indexes :country, type: :keyword
    indexes :state, type: :keyword
    indexes :referrer_domain, type: :keyword
    indexes :timestamp, type: :date
    indexes :seller_id, type: :long
    indexes :user_id, type: :long
    indexes :ip_address, type: :keyword
    indexes :url, type: :keyword
    indexes :browser_guid, type: :keyword
    indexes :browser_fingerprint, type: :keyword
    indexes :referrer, type: :keyword
  end
end
