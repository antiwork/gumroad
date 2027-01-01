# frozen_string_literal: true

class SubmitToIndexnowJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  ENDPOINT = "https://api.indexnow.org/indexnow"
  MAX_URLS_PER_SUBMISSION = 10_000

  def perform(product_ids, search_removal = false)
    key = GlobalConfig.get("INDEXNOW_KEY")
    return if key.blank? || $redis.exists?(RedisKey.indexnow_quota_exhausted)

    # The first sale or compliance approval can still be missing on a replica.
    products = ApplicationRecord.connected_to(role: :writing) do
      Link.where(id: Array.wrap(product_ids)).includes(:user).group_by(&:user).flat_map do |seller, links|
        eligible = seller.search_indexable?
        # Older submissions predate the per-product marker. A compliance record proves prior eligibility.
        allow_removals = eligible || ((search_removal || links.any? { !_1.alive? }) && seller.comments.exists?(comment_type: Comment::COMMENT_TYPE_COMPLIANT))
        links.select { submittable?(_1, eligible:, allow_removals:, search_removal:) }
      end
    end
    by_url = products.index_by(&:long_url)
    urls = by_url.keys
    return if urls.empty?

    # IndexNow requires every URL in a submission to share the `host` param — seller
    # subdomains (custom_permalink) don't match DOMAIN, so submissions are grouped per host.
    urls.group_by { |url| URI(url).host }.each do |host, host_urls|
      next if $redis.exists?(RedisKey.indexnow_rate_limited(host))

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
          if (delay = retry_after_seconds(response.headers["retry-after"]))
            $redis.set(RedisKey.indexnow_rate_limited(host), "1", ex: delay)
            break
          end

          # Without a wait time, the daily limit we see on Gumroad spans seller subdomains.
          $redis.set(RedisKey.indexnow_quota_exhausted, "1", ex: seconds_until_utc_midnight)
          return
        end
        # Other failures (upstream errors) raise so Sidekiq retries.
        raise "IndexNow submission failed: #{response.code}" unless response.success?

        $redis.pipelined do |pipeline|
          url_list.each do |url|
            product = by_url.fetch(url)
            marker = RedisKey.indexnow_submitted(product.id)
            product.alive? && !product.exclude_from_search? ? pipeline.set(marker, "1", ex: 1.year.to_i) : pipeline.del(marker)
          end
        end
      end
    end
  end

  private
    def submittable?(product, eligible:, allow_removals:, search_removal:)
      # A removed page could have been indexed before the seller lost eligibility.
      if !product.alive? || (search_removal && product.exclude_from_search?)
        return allow_removals || $redis.exists?(RedisKey.indexnow_submitted(product.id))
      end

      eligible && product.published? && !product.exclude_from_search?
    end

    def retry_after_seconds(header)
      return if header.blank?

      seconds = header.match?(/\A\d+\z/) ? header.to_i : (Time.httpdate(header) - Time.current).ceil
      seconds.clamp(1, (2**63 - 1) / 1000 - Time.current.to_i - 1)
    rescue ArgumentError
      nil
    end

    def seconds_until_utc_midnight
      now = Time.current.utc
      (now.tomorrow.beginning_of_day - now).ceil
    end
end
