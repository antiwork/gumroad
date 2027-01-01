# frozen_string_literal: true

class UpdateIntegrationsOnTierChangeWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(subscription_id, previous_purchase_id = nil)
    subscription = Subscription.find(subscription_id)
    # Refusals and reversals break the order of the paid plans in the purchase history.
    previous_purchase = subscription.purchases.find(previous_purchase_id) if previous_purchase_id

    [Integrations::CircleIntegrationService, Integrations::DiscordIntegrationService].each do |integration_service|
      integration_service.new.update_on_tier_change(subscription, previous_purchase:)
    end
  end
end
