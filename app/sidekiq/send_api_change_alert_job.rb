# frozen_string_literal: true

class SendApiChangeAlertJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(user_id)
    events_key = RedisKey.api_change_alert_events(user_id)
    # The hour starts only when there is something to send: a run that finds nothing must not
    # delay the next alert. With changes waiting, both keys change before the read, so a change
    # that lands during this run schedules its own email, an hour from this one.
    hour_started = $redis.exists?(events_key)
    start_hour(user_id) if hour_started
    $redis.del(RedisKey.api_change_alert_scheduled(user_id))

    events = $redis.smembers(events_key)
    return if events.empty?

    # A change that landed after the check above, and saw this run still scheduled.
    start_hour(user_id) unless hour_started
    ContactingCreatorMailer.api_changes(user_id, events.sort).deliver_later(queue: "default")
    # Removed only after the email is queued: a retry may send twice, but never loses a change.
    $redis.srem(events_key, events)
  end

  private
    def start_hour(user_id)
      $redis.set(RedisKey.api_change_alert_last_sent(user_id), Time.current.to_i, ex: ApiChangeAlert::INTERVAL.to_i)
    end
end
