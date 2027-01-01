# frozen_string_literal: true

class Api::V2::SubscribersController < Api::V2::BaseController
  before_action -> { doorkeeper_authorize!(:view_sales) }, only: %i[index show]
  before_action -> { doorkeeper_authorize!(:manage_memberships) }, only: :manage_session
  # `doorkeeper_authorize!` also lets the legacy `account` scope through. A page that can change
  # what a saved card pays needs a grant that names it: no older scope told the seller about it.
  before_action(only: :manage_session) { require_oauth_scope! :manage_memberships }
  before_action(only: :manage_session) { render_account_inactive unless current_resource_owner.account_active? }
  before_action :fetch_product, only: :index

  RESULTS_PER_PAGE = 100

  def index
    subscriptions = Subscription.where(link_id: @product.id).active
    if !params[:email].nil? && !params[:email].is_a?(String)
      return error_400("Invalid email.")
    end
    if params[:email].present?
      # Email-filter via a join-based id subquery rather than chaining
      # `.where(purchases: { email: })` onto the includes-loaded relation.
      # The chained form switches Rails from `preload` → `eager_load`
      # (LEFT OUTER JOIN), which restricts the in-memory `purchases`
      # association to email-matched rows only — corrupting downstream
      # callers (`Subscription#purchases_for_sales_api_ids`,
      # `#pending_failure?`) that expect every purchase on the subscription.
      email = params[:email].strip
      matched_ids = subscriptions.joins(:purchases).where(purchases: { email: }).distinct.pluck(:id)
      subscriptions = Subscription.where(id: matched_ids)
    end
    subscriptions = subscriptions.includes(:link, :user, :purchases, :original_purchase, :true_original_purchase, last_payment_option: [:price]).order(created_at: :desc, id: :desc)

    if params[:page_key].present?
      begin
        last_record_created_at, last_record_id = decode_page_key(params[:page_key])
      rescue ArgumentError
        return error_400("Invalid page_key.")
      end
      subscriptions = subscriptions.where("created_at <= ? and id < ?", last_record_created_at, last_record_id)
    end

    if params[:paginated].in?(["1", "true"]) || params[:page_key].present?
      paginated_subscriptions = subscriptions.limit(RESULTS_PER_PAGE + 1).to_a
      has_next_page = paginated_subscriptions.size > RESULTS_PER_PAGE
      paginated_subscriptions = paginated_subscriptions.first(RESULTS_PER_PAGE)
      additional_response = has_next_page ? pagination_info(paginated_subscriptions.last) : {}

      success_with_object(:subscribers, paginated_subscriptions, additional_response)
    else
      success_with_object(:subscribers, subscriptions)
    end
  end

  def show
    subscription = seller_subscription
    if subscription
      success_with_object(:subscriber, subscription.as_json.merge(scheduled_change: scheduled_change(subscription)))
    else
      error_with_subscription
    end
  end

  # A link that opens the manage page for a buyer who is signed in on the seller's own site.
  def manage_session
    return head :not_found unless Feature.active?(Subscription::MANAGE_SESSIONS_FEATURE, current_resource_owner)

    subscription = seller_subscription
    return error_with_subscription unless subscription
    return render_response(false, message: "This membership has ended.") unless subscription.manageable?

    expires_at = Subscription::MANAGE_SESSION_VALIDITY.from_now
    url = Rails.application.routes.url_helpers.manage_subscription_url(
      subscription.external_id,
      host: UrlService.domain_with_protocol,
      manage_session: subscription.manage_session(expires_at:)
    )
    success_with_object(:manage_session, { url:, expires_at: })
  end

  private
    def seller_subscription
      subscription = Subscription.find_by_external_id(params[:id])
      subscription if subscription&.link&.user == current_resource_owner
    end

    # The list leaves it out, because it would cost one more query for each subscriber.
    def scheduled_change(subscription)
      plan_change = subscription.scheduled_plan_change
      return unless plan_change && subscription.alive?(include_pending_cancellation: false)

      tier = plan_change.tier
      {
        effective_as_of: subscription.end_time_of_last_paid_period,
        tier: (tier && { id: tier.external_id, name: tier.name }),
        recurrence: plan_change.recurrence,
        price_cents: plan_change.perceived_price_cents,
        quantity: plan_change.quantity,
      }
    end

    def error_with_subscription(subscription = nil)
      error_with_object(:subscriber, subscription)
    end
end
