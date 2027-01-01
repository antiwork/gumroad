# frozen_string_literal: true

class Integrations::CircleIntegrationService < Integrations::BaseIntegrationService
  def initialize
    @integration_name = Integration::CIRCLE
  end

  def activate(purchase)
    super { |integration| CircleApi.new(integration.api_key).add_member(integration.community_id, integration.space_group_id, purchase.email) }
  rescue CircleApi::InvalidKey => e
    Rails.logger.info("CircleIntegrationService: Purchase id #{purchase.id} not added to Circle: #{e.message}")
  end

  def deactivate(purchase)
    super { |integration| CircleApi.new(integration.api_key).remove_member(integration.community_id, purchase.email) }
  rescue CircleApi::InvalidKey => e
    Rails.logger.info("CircleIntegrationService: Purchase id #{purchase.id} not removed from Circle: #{e.message}")
  end
end
