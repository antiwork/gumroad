# frozen_string_literal: true

class UnsubscribeAndFailWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(subscription_id)
    subscription = Subscription.find(subscription_id)
    return if !subscription.alive?(include_pending_cancellation: false) ||
              subscription.is_test_subscription ||
              !subscription.overdue_for_charge?

    result = subscription.unsubscribe_and_fail!(only_if_overdue: true)
    if result == :payment_pending
      self.class.perform_in(ChargeProcessor::TIME_TO_COMPLETE_SCA, subscription_id)
    elsif result == :mandate_recovered && subscription.reload.overdue_for_charge?
      RecurringChargeWorker.perform_async(subscription.id)
    end
  end
end
