# frozen_string_literal: true

class HandleResendEventJob
  include Sidekiq::Job
  # Runs on its own capsule (config/initializers/sidekiq.rb). resend_callbacks/sidekiq.go pushes
  # this job itself, so change its jobQueue with this queue.
  sidekiq_options retry: 5, queue: :email_events

  def perform(event_json)
    resend_event_info = ResendEventInfo.new(event_json)
    return if resend_event_info.invalid?

    HandleEmailEventInfo.perform(resend_event_info)
  end
end
