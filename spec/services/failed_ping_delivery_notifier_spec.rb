# frozen_string_literal: true

require "spec_helper"

describe FailedPingDeliveryNotifier do
  let(:endpoint) { "https://example.com/hook?token=private" }
  let(:seller) { create(:user, notification_endpoint: endpoint) }
  let(:purchase) { create(:free_purchase, seller:, link: create(:product, user: seller)) }
  let(:failure) { create(:ping_delivery, user: seller, purchase:, post_url: endpoint, response_code: 403, succeeded: false) }

  it "enqueues one render for a burst of failed sales" do
    expect do
      3.times { described_class.notify(failure) }
    end.to have_enqueued_mail(ContactingCreatorMailer, :failed_ping_delivery).once.with(failure.id)
  end

  it "does not notify for a successful delivery or a different endpoint" do
    success = create(:ping_delivery, user: seller, purchase:, post_url: endpoint)
    app_endpoint_failure = create(:ping_delivery, user: seller, purchase:, post_url: "https://app.example.com/hook", succeeded: false)

    expect do
      described_class.notify(success)
      described_class.notify(app_endpoint_failure)
    end.not_to have_enqueued_mail(ContactingCreatorMailer, :failed_ping_delivery)
  end

  it "clears the incident after a successful ping but keeps the hourly notice floor" do
    token = described_class.claim_send(failure)
    described_class.record_sent(failure, token)
    key = RedisKey.failed_ping_delivery_notified(seller.id, endpoint)
    enqueued = RedisKey.failed_ping_delivery_enqueued(seller.id, endpoint)
    $redis.set(enqueued, "queued", ex: described_class::ENQUEUE_THROTTLE.to_i)
    expect($redis.get(key)).to eq(described_class::SENT)

    success = create(:ping_delivery, user: seller, purchase:, post_url: endpoint)
    described_class.reset(success)

    expect($redis.exists?(key)).to be false
    expect do
      described_class.notify(create(:ping_delivery, user: seller, purchase:, post_url: endpoint, response_code: 403, succeeded: false))
    end.not_to have_enqueued_mail(ContactingCreatorMailer, :failed_ping_delivery)

    $redis.del(enqueued)
    expect do
      described_class.notify(create(:ping_delivery, user: seller, purchase:, post_url: endpoint, response_code: 403, succeeded: false))
    end.to have_enqueued_mail(ContactingCreatorMailer, :failed_ping_delivery).once
  end

  it "rearms a repaired endpoint after a successful test without lifting the hourly floor" do
    token = described_class.claim_send(failure)
    described_class.record_sent(failure, token)
    notified = RedisKey.failed_ping_delivery_notified(seller.id, endpoint)
    enqueued = RedisKey.failed_ping_delivery_enqueued(seller.id, endpoint)
    $redis.set(enqueued, "queued", ex: described_class::ENQUEUE_THROTTLE.to_i)

    described_class.reset_after_test(seller, endpoint, response_code: 200)

    expect($redis.exists?(notified)).to be false
    expect($redis.exists?(enqueued)).to be true
  end

  it "allows a new failure after a successful test canceled an unsent notice" do
    described_class.notify(failure)
    described_class.reset_after_test(seller, endpoint, response_code: 204)
    later_failure = create(:ping_delivery, user: seller, purchase:, post_url: endpoint, response_code: 403, succeeded: false)

    expect { described_class.notify(later_failure) }.to have_enqueued_mail(ContactingCreatorMailer, :failed_ping_delivery).with(later_failure.id)
    expect(ContactingCreatorMailer.failed_ping_delivery(failure.id).message).to be_a(ActionMailer::Base::NullMail)
    expect(ContactingCreatorMailer.failed_ping_delivery(later_failure.id).to).to eq([seller.email])
  end

  it "does not restore a sent marker if success clears the claim during delivery" do
    token = described_class.claim_send(failure)
    described_class.reset(create(:ping_delivery, user: seller, purchase:, post_url: endpoint))

    described_class.record_sent(failure, token)

    expect($redis.exists?(RedisKey.failed_ping_delivery_notified(seller.id, endpoint))).to be false
  end
end
