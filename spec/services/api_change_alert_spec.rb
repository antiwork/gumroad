# frozen_string_literal: true

require "spec_helper"

describe ApiChangeAlert do
  let(:user) { create(:user) }
  let(:application) { create(:oauth_application, name: "Sales Sync") }

  def record(kind: "page_changed", subject: "About")
    described_class.record(user:, application:, kind:, subject:)
  end

  def events = $redis.smembers(RedisKey.api_change_alert_events(user.id)).map { JSON.parse(_1) }

  before { Feature.activate_user(:api_change_alerts, user) }

  it "stores the change and schedules one email for a burst of changes" do
    freeze_time do
      record
      record
      record(kind: "receipt", subject: "Guide")

      expect(events).to contain_exactly(
        { "app" => "Sales Sync", "kind" => "page_changed", "subject" => "About" },
        { "app" => "Sales Sync", "kind" => "receipt", "subject" => "Guide" },
      )
      expect(SendApiChangeAlertJob.jobs.size).to eq(1)
      expect(SendApiChangeAlertJob).to have_enqueued_sidekiq_job(user.id).in(5.minutes)
    end
  end

  it "waits until an hour has passed since the last email" do
    freeze_time do
      $redis.set(RedisKey.api_change_alert_last_sent(user.id), 10.minutes.ago.to_i)

      record

      expect(SendApiChangeAlertJob).to have_enqueued_sidekiq_job(user.id).in(50.minutes)
    end
  end

  it "does nothing while the feature is off for the seller" do
    Feature.deactivate_user(:api_change_alerts, user)

    record

    expect(events).to be_empty
    expect(SendApiChangeAlertJob.jobs).to be_empty
  end

  it "ignores Gumroad's own agent application" do
    application.update!(is_first_party_agent_app: true)

    record

    expect(events).to be_empty
    expect(SendApiChangeAlertJob.jobs).to be_empty
  end

  it "reports a Redis failure instead of raising" do
    allow($redis).to receive(:sadd).and_raise(Redis::CannotConnectError)
    expect(ErrorNotifier).to receive(:notify).with(instance_of(Redis::CannotConnectError), user_id: user.id)

    expect { record }.not_to raise_error
  end
end
