# frozen_string_literal: true

# Emails a seller what an API token changed: a new webhook, a custom page or receipt text.
# A leaked token can do all three silently. Changes are grouped, at most one email per hour.
class ApiChangeAlert
  KINDS = %w[webhook page_added page_changed page_deleted receipt].freeze
  INTERVAL = 1.hour
  # An integration often makes several changes in a row; the first email waits for them.
  SETTLE_TIME = 5.minutes
  EVENTS_TTL = 1.day

  def self.record(user:, application:, kind:, subject:)
    raise ArgumentError, "Unknown kind: #{kind}" unless KINDS.include?(kind)
    return if application&.is_first_party_agent_app?
    return unless Feature.active?(:api_change_alerts, user)

    # A set, so the same change made many times is one line in the email.
    events_key = RedisKey.api_change_alert_events(user.id)
    $redis.sadd(events_key, { app: application&.name, kind:, subject: }.to_json)
    $redis.expire(events_key, EVENTS_TTL.to_i)
    schedule(user.id)
  rescue => e
    # The change is already saved, so the API call must not fail here.
    ErrorNotifier.notify(e, user_id: user.id)
  end

  def self.schedule(user_id)
    last_sent = $redis.get(RedisKey.api_change_alert_last_sent(user_id)).to_i
    wait = [last_sent + INTERVAL.to_i - Time.current.to_i, SETTLE_TIME.to_i].max
    # The key outlives the wait a little, so a lost job blocks later alerts only for a short time.
    return unless $redis.set(RedisKey.api_change_alert_scheduled(user_id), 1, nx: true, ex: wait + SETTLE_TIME.to_i)

    SendApiChangeAlertJob.perform_in(wait, user_id)
  end
  private_class_method :schedule
end
