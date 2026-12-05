# frozen_string_literal: true

# Writes one Elasticsearch document per checkout cart line, stamped with that line's own seller, so a
# seller's reads only ever see their own lines. Same skips as LinksController#increment_views; that
# path has no Do Not Track or consent check either, so none is added here. No ip, email or url is stored.
class CheckoutPageViewRecorder
  DEDUPE_WINDOW = 30.minutes

  def initialize(permalinks:, browser_guid:, logged_in_user:, current_seller_id:, ip:)
    @permalinks = permalinks.uniq
    @browser_guid = browser_guid
    @logged_in_user = logged_in_user
    @current_seller_id = current_seller_id
    @ip = ip
  end

  def record!
    return if @browser_guid.blank? || @permalinks.empty?

    lines = Link.where(unique_permalink: @permalinks).pluck(:id, :user_id)
    lines = lines.reject { |_, seller_id| own_line?(seller_id) }
    lines = lines.select { |product_id, _| first_in_window?(product_id) }
    return if lines.empty?

    country = GeoIp.lookup(@ip)&.country_name
    timestamp = Time.current.iso8601
    lines.each do |product_id, seller_id|
      ElasticsearchIndexerWorker.perform_async("index", {
        class_name: "CheckoutPageView",
        id: SecureRandom.uuid,
        body: { product_id:, seller_id:, timestamp:, country:, user_id: @logged_in_user&.id, browser_guid: @browser_guid },
      }.deep_stringify_keys)
    end
  end

  private
    def own_line?(seller_id)
      @logged_in_user.present? && (seller_id == @current_seller_id || @logged_in_user.is_team_member?)
    end

    # Reloads within the window write nothing, so the raw count is already near the unique count.
    def first_in_window?(product_id)
      $redis.set("checkout_page_view:#{@browser_guid}:#{product_id}", 1, nx: true, ex: DEDUPE_WINDOW.to_i)
    end
end
