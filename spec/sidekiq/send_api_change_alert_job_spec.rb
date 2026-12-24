# frozen_string_literal: true

require "spec_helper"

describe SendApiChangeAlertJob do
  let(:user) { create(:user) }
  let(:events_key) { RedisKey.api_change_alert_events(user.id) }
  let(:event) { { app: "Sales Sync", kind: "page_changed", subject: "About" }.to_json }

  it "emails the stored changes once, clears them and starts the hour" do
    $redis.sadd(events_key, event)
    $redis.set(RedisKey.api_change_alert_scheduled(user.id), 1)

    freeze_time do
      expect { described_class.new.perform(user.id) }
        .to have_enqueued_mail(ContactingCreatorMailer, :api_changes).with(user.id, [event])

      expect($redis.get(RedisKey.api_change_alert_last_sent(user.id)).to_i).to eq(Time.current.to_i)
    end
    expect($redis.smembers(events_key)).to be_empty
    expect($redis.exists?(RedisKey.api_change_alert_scheduled(user.id))).to eq(false)

    expect { described_class.new.perform(user.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :api_changes)
  end

  it "keeps the changes when the email cannot be queued" do
    $redis.sadd(events_key, event)
    allow(ContactingCreatorMailer).to receive(:api_changes).and_raise(Redis::CannotConnectError)

    expect { described_class.new.perform(user.id) }.to raise_error(Redis::CannotConnectError)

    expect($redis.smembers(events_key)).to eq([event])
  end
end
