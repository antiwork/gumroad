# frozen_string_literal: true

class SubmitToIndexnowJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  ENDPOINT = "https://api.indexnow.org/indexnow"
  MAX_URLS_PER_SUBMISSION = 10_000

  def perform(product_ids)
    key = GlobalConfig.get("INDEXNOW_KEY")
    return if key.blank? || $redis.exists?(RedisKey.indexnow_quota_exhausted)

    urls = Link.where(id: Array.wrap(product_ids)).includes(:user).select { submittable?(_1) }.map(&:long_url).uniq
    return if urls.empty?

    # IndexNow requires every URL in a submission to share the `host` param — seller
    # subdomains (custom_permalink) don't match DOMAIN, so submissions are grouped per host.
    urls.group_by { |url| URI(url).host }.each do |host, host_urls|
      # The key file must live on the submitted host (IndexNow spec), so the
      # keyLocation follows each group's host; the route serves it on any host.
      key_location = URI.join(host_urls.first, "/#{key}.txt").to_s
      host_urls.each_slice(MAX_URLS_PER_SUBMISSION) do |url_list|
        response = HTTParty.post(
          ENDPOINT,
          body: { host:, key:, keyLocation: key_location, urlList: url_list }.to_json,
          headers: { "Content-Type" => "application/json; charset=utf-8" },
          timeout: 10
        )
        Rails.logger.info("SubmitToIndexnowJob response=#{response.code} urls=#{url_list.size}")
        if response.code == 429
          # The quota is daily and resets at midnight UTC, so retrying before then only spends requests.
          $redis.set(RedisKey.indexnow_quota_exhausted, "1", ex: seconds_until_utc_midnight)
          return
        end
        # Other failures (upstream errors) raise so Sidekiq retries.
        raise "IndexNow submission failed: #{response.code}" unless response.success?
      end
    end
  end

  private
    # Skips unproven sellers (the rule that noindexes their storefronts) and opted-out products, so the
    # daily quota goes to pages we want indexed. Proven sellers' removals still go out so engines drop them.
    def submittable?(product)
      return false if product.alive? && product.exclude_from_search?

      product.user.search_indexable?
    end

    def seconds_until_utc_midnight
      now = Time.current.utc
      (now.tomorrow.beginning_of_day - now).ceil
    end
end
