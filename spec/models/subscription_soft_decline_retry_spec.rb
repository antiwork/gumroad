# frozen_string_literal: true

require "spec_helper"

describe Subscription, "#schedule_soft_decline_retry" do
  let(:original) { create(:membership_purchase) }
  let(:subscription) { original.subscription }
  let(:purchase) { create(:failed_purchase, subscription:, link: subscription.link, is_original_subscription_purchase: false) }

  before do
    allow(subscription).to receive(:end_time_of_last_paid_period).and_return(1.hour.ago)
    allow(subscription).to receive(:schedule_charge)
  end

  it "schedules one retry for the first soft decline" do
    subscription.schedule_soft_decline_retry(purchase)
    expect(subscription).to have_received(:schedule_charge).once
  end

  it "stops after the retry cap" do
    stub_const("Subscription::MAX_SOFT_DECLINE_RETRIES", 1)
    create(:failed_purchase, subscription:, link: subscription.link, is_original_subscription_purchase: false, created_at: 30.minutes.ago)
    subscription.schedule_soft_decline_retry(purchase)
    expect(subscription).not_to have_received(:schedule_charge)
  end

  it "does not retry past the grace period" do
    allow(subscription).to receive(:end_time_of_last_paid_period).and_return(Subscription::ALLOWED_TIME_BEFORE_FAIL_AND_UNSUBSCRIBE.ago + 1.hour)
    subscription.schedule_soft_decline_retry(purchase)
    expect(subscription).not_to have_received(:schedule_charge)
  end
end
