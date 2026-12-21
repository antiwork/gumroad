# frozen_string_literal: true

# One notice per broken seller endpoint. A successful delivery clears the incident, so a later
# failure can be reported again. Resource subscriptions use a different notice and are excluded.
class FailedPingDeliveryNotifier
  ENQUEUE_THROTTLE = 1.hour
  SEND_CLAIM_TTL = 10.minutes
  SENT = "sent"

  SETTLE_IF_HELD = <<~LUA
    if redis.call('GET', KEYS[1]) == ARGV[1] then
      return redis.call('SET', KEYS[1], ARGV[2])
    end
    return nil
  LUA

  RELEASE_IF_HELD = <<~LUA
    if redis.call('GET', KEYS[1]) == ARGV[1] then
      return redis.call('DEL', KEYS[1])
    end
    return 0
  LUA

  # Cancel a pending warning on recovery. Keep the hourly limit if the mailer
  # already claimed or sent the warning, even across repeated successful tests.
  RESET_INCIDENT = <<~LUA
    local queued = tonumber(redis.call('GET', KEYS[2]))
    if redis.call('DEL', KEYS[1]) == 1 then
      redis.call('SET', KEYS[2], ARGV[2], 'XX', 'KEEPTTL')
    elseif queued and queued < tonumber(ARGV[1]) then
      redis.call('DEL', KEYS[2])
    end
  LUA

  def self.eligible?(delivery)
    return false if delivery.nil? || delivery.succeeded? || delivery.purchase_id.blank?
    return false unless delivery.resource_name == ResourceSubscription::SALE_RESOURCE_NAME

    seller = ApplicationRecord.connected_to(role: :writing) { User.find_by(id: delivery.user_id) }
    seller&.account_active? && seller.notification_endpoint == delivery.post_url
  end

  def self.notify(delivery)
    return unless eligible?(delivery)

    notified = RedisKey.failed_ping_delivery_notified(delivery.user_id, delivery.post_url)
    return if $redis.get(notified) == SENT

    enqueued = RedisKey.failed_ping_delivery_enqueued(delivery.user_id, delivery.post_url)
    return unless $redis.set(enqueued, delivery.id, nx: true, ex: ENQUEUE_THROTTLE.to_i)

    begin
      ContactingCreatorMailer.failed_ping_delivery(delivery.id).deliver_later(queue: "low")
    rescue
      $redis.eval(RELEASE_IF_HELD, keys: [enqueued], argv: [delivery.id])
      raise
    end
  rescue => e
    report(e)
  end

  def self.reset(delivery)
    return unless eligible_success?(delivery)

    reset_incident(delivery)
  rescue => e
    report(e)
  end

  def self.reset_after_test(seller, url, response_code:)
    return unless seller.notification_endpoint == url

    # A warning already in the mail queue checks for a later successful delivery.
    delivery = seller.ping_deliveries.create!(post_url: url, resource_name: "test", response_code:, succeeded: true)
    reset_incident(delivery)
  rescue => e
    report(e)
  end

  def self.reset_incident(delivery)
    notified = RedisKey.failed_ping_delivery_notified(delivery.user_id, delivery.post_url)
    enqueued = RedisKey.failed_ping_delivery_enqueued(delivery.user_id, delivery.post_url)
    $redis.eval(RESET_INCIDENT, keys: [notified, enqueued], argv: [delivery.id, SENT])
  end
  private_class_method :reset_incident

  def self.recovered_since?(delivery)
    PingDelivery.where(user_id: delivery.user_id, post_url: delivery.post_url, succeeded: true)
      .where("id > ?", delivery.id).exists?
  end

  def self.claim_send(delivery)
    token = SecureRandom.hex(16)
    key = RedisKey.failed_ping_delivery_notified(delivery.user_id, delivery.post_url)
    $redis.set(key, token, nx: true, ex: SEND_CLAIM_TTL.to_i) ? token : nil
  rescue => e
    report(e)
    token
  end

  def self.record_sent(delivery, token)
    return if token.blank?

    key = RedisKey.failed_ping_delivery_notified(delivery.user_id, delivery.post_url)
    # A successful ping can clear a claim while the email is being sent. Never restore a marker
    # for that old incident after success has reset it.
    $redis.eval(SETTLE_IF_HELD, keys: [key], argv: [token, SENT])
  rescue => e
    report(e)
  end

  def self.release_claim(delivery, token)
    return if token.blank?

    key = RedisKey.failed_ping_delivery_notified(delivery.user_id, delivery.post_url)
    $redis.eval(RELEASE_IF_HELD, keys: [key], argv: [token])
  rescue => e
    report(e)
  end

  def self.eligible_success?(delivery)
    delivery&.succeeded? && delivery.resource_name == ResourceSubscription::SALE_RESOURCE_NAME &&
      delivery.purchase_id.present? &&
      ApplicationRecord.connected_to(role: :writing) { User.find_by(id: delivery.user_id)&.notification_endpoint } == delivery.post_url
  end
  private_class_method :eligible_success?

  def self.report(error)
    ErrorNotifier.notify(error)
  rescue
    nil
  end
  private_class_method :report
end
