# frozen_string_literal: true

class PostToPingEndpointsWorker
  include Sidekiq::Job
  sidekiq_options retry: 20, queue: :critical

  def perform(purchase_id, url_parameters, resource_name = ResourceSubscription::SALE_RESOURCE_NAME, subscription_id = nil, additional_params = {})
    ApplicationRecord.connected_to(role: :writing) do
      if subscription_id.present?
        subscription = Subscription.find(subscription_id)
        return if resource_name == ResourceSubscription::SUBSCRIPTION_ENDED_RESOURCE_NAME && subscription.deactivated_at.blank?
        return if resource_name == ResourceSubscription::SUBSCRIPTION_RESTARTED_RESOURCE_NAME && subscription.termination_date.present?
        user = subscription.link.user
        ping_params = subscription.payload_for_ping_notification(resource_name:, additional_params:)
        ping_context = { resource_name:, subscription_id: subscription.id }
      else
        purchase = Purchase.find(purchase_id)
        return if resource_name == ResourceSubscription::ACCESS_REVOKED_RESOURCE_NAME && !purchase.is_access_revoked?
        return if resource_name == ResourceSubscription::ACCESS_RESTORED_RESOURCE_NAME && purchase.is_access_revoked?
        user = purchase.seller
        ping_params = purchase.payload_for_ping_notification(url_parameters: url_parameters.presence || purchase.url_parameters, resource_name:)
        ping_context = { resource_name:, purchase_id: purchase.id, subscription_id: purchase.subscription_id }
        mcp_sale = purchase if resource_name == ResourceSubscription::SALE_RESOURCE_NAME
      end

      targets = user.ping_notification_targets(resource_name)
      # Notified from the delivery path only. urls_for_ping_notification also backs the can_ping flag
      # on every sale JSON render, and a read has no business emailing anyone.
      notify_undeliverable_subscriptions(targets.undeliverable_subscriptions)

      post_urls = targets.post_urls
      if post_urls.any?
        # No URL vetting here: SsrfFilter.post in the individual worker validates the resolved IPs at
        # connect time (and per redirect hop), and a pre-check here meant a transient empty DNS lookup
        # silently dropped the ping with no retry (gp#2155).
        #
        # The fifth argument is gated so a consumer still on the four-argument `perform` never
        # receives it mid-rollout; activate :record_ping_deliveries once the deploy has finished.
        record_context = Feature.active?(:record_ping_deliveries)
        post_urls.each do |post_url, content_type|
          args = [post_url, ping_params.deep_stringify_keys, content_type, user.id]
          args << ping_context.stringify_keys if record_context
          PostToIndividualPingEndpointWorker.perform_async(*args)
        end
      end

      # Last, so a retry after a failure above does not queue the deliveries a second time.
      publish_mcp_sale_event(mcp_sale) if mcp_sale
    end
  end

  private
    # This queue is :critical, so nothing in here may reach the caller: a notifier failure must not
    # hold up the webhooks that DO work, and neither may a Sentry client that is itself down.
    def notify_undeliverable_subscriptions(subscriptions)
      UndeliverablePingSubscriptionNotifier.notify_all(subscriptions)
    rescue => e
      report(e)
    end

    # The same rule: an MCP event is an extra, and a failure here must not hold up the pings.
    def publish_mcp_sale_event(purchase)
      Mcp::Events.publish_sale(purchase)
    rescue => e
      report(e)
    end

    def report(error)
      ErrorNotifier.notify(error)
    rescue
      nil
    end
end
