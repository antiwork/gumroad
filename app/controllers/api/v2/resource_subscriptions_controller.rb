# frozen_string_literal: true

class Api::V2::ResourceSubscriptionsController < Api::V2::BaseController
  before_action(only: [:index, :create, :destroy, :test_event]) { doorkeeper_authorize! :view_sales }

  def index
    resource_name = params[:resource_name]

    if ResourceSubscription.valid_resource_name?(resource_name)
      resource_subscriptions = current_resource_owner.resource_subscriptions.alive.where(resource_name:)
      if ActiveModel::Type::Boolean.new.cast(params[:current_oauth_application_only])
        resource_subscriptions = resource_subscriptions.where(oauth_application_id: doorkeeper_token.application_id)
      end

      success_with_object(:resource_subscriptions, resource_subscriptions)
    else
      render_response(false, message: "Valid resource_name parameter required")
    end
  end

  def create
    resource_name = params[:resource_name]
    post_url = params[:post_url]

    return error_with_post_url(post_url) unless ResourceSubscription.valid_post_url?(post_url)

    if ResourceSubscription.valid_resource_name?(resource_name)
      resource_subscription = ResourceSubscription.create!(
        user: current_resource_owner,
        oauth_application: OauthApplication.find(doorkeeper_token.application.id),
        resource_name:,
        post_url:
      )
      # Only the host: the rest of the URL can hold a secret.
      alert_seller_of_api_change("webhook", "Sends #{resource_name.humanize.downcase} details to #{URI.parse(post_url).host}")
      success_with_resource_subscription(resource_subscription)
    else
      error_with_subscription_resource(resource_subscription)
    end
  end

  def destroy
    # Scoped to the token's own user and application, like test_event below. The id is an
    # obfuscated row id, so matching on it alone let any user's token for the same OAuth
    # application delete another user's subscription.
    resource_subscription = current_resource_owner.resource_subscriptions
      .where(oauth_application_id: doorkeeper_token.application_id)
      .find_by_external_id(params[:id])

    if resource_subscription
      # Deleting twice is not an error, but keep the first deleted_at: it is when the
      # subscription was actually revoked.
      resource_subscription.mark_deleted! if resource_subscription.alive?
      success_with_resource_subscription(nil)
    else
      error_with_object(:resource_subscription, nil)
    end
  end

  # Posts a sample payload marked test: true to this subscription's own post_url. Never touches a
  # purchase or charge, so refund/dispute handlers can be exercised without moving money.
  def test_event
    resource_subscription = current_resource_owner.resource_subscriptions.alive
      .where(oauth_application_id: doorkeeper_token.application_id)
      .find_by_external_id(params[:id])
    return error_with_object(:resource_subscription, nil) if resource_subscription.nil?

    test_event = ResourceSubscription::TestEvent.new(resource_subscription)
    test_event.deliver
    render_response(true,
                    message: "A test #{resource_subscription.resource_name} event has been queued for #{resource_subscription.post_url}.",
                    source: test_event.from_last_event? ? "last_event" : "sample",
                    payload: test_event.payload)
  end

  def error_with_subscription_resource(resource_name)
    render_response(false, message: "Unable to subscribe to '#{resource_name}'.")
  end

  def error_with_post_url(post_url)
    render_response(false, message: "Invalid post URL '#{post_url}'")
  end

  def success_with_resource_subscription(resource_subscription)
    success_with_object(:resource_subscription, resource_subscription)
  end
end
