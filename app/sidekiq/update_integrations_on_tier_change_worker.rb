# frozen_string_literal: true

class UpdateIntegrationsOnTierChangeWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(subscription_id, previous_purchase_id = nil)
    subscription = Subscription.find(subscription_id)
    # After a reversal, the restored purchase is older than the one it replaces.
    previous_purchase = subscription.purchases.find(previous_purchase_id) if previous_purchase_id

    [Integrations::CircleIntegrationService, Integrations::DiscordIntegrationService].each do |integration_service|
      integration_service.new.update_on_tier_change(subscription, previous_purchase:)
    end
  end
end
