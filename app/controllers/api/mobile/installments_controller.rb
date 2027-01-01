# frozen_string_literal: true

class Api::Mobile::InstallmentsController < Api::Mobile::BaseController
  before_action { doorkeeper_authorize! :mobile_api }
  before_action :fetch_installment, only: [:show]
  before_action :fetch_context_object, only: [:show]

  def show
    render json: { success: true, installment: @installment.installment_mobile_json_data(purchase: @purchase,
                                                                                         subscription: @subscription,
                                                                                         imported_customer: @imported_customer,
                                                                                         follower: @follower) }
  end

  private
    def fetch_installment
      @installment = Installment.find_by_external_id(params[:id])
      render json: { success: false, message: "Could not find installment" }, status: :not_found if @installment.nil?
    end

    def fetch_context_object
      if params[:purchase_id].present?
        purchase = Purchase.find_by_external_id(params[:purchase_id])
        @purchase = purchase if in_library?(purchase) && post_reaches_purchase?(purchase)
      elsif params[:subscription_id].present?
        subscription = Subscription.find_by_external_id(params[:subscription_id])
        @subscription = subscription if subscription_in_library?(subscription) && post_reaches_purchase?(subscription.original_purchase)
      elsif params[:imported_customer_id].present?
        imported_customer = ImportedCustomer.find_by_external_id(params[:imported_customer_id])
        @imported_customer = imported_customer if imported_customer_in_library?(imported_customer) && imported_customer.importing_user_id == @installment.user.id
      elsif params[:follower_id].present?
        follower = Follower.find_by_external_id(params[:follower_id])
        @follower = follower if follows_post_seller?(follower)
      end

      # A buyer or follower that is not the caller's gets the same answer as one that does not exist.
      # Without a context object there is no url redirect to serialize, so a
      # requested id that no longer resolves has to 404 rather than 500.
      if [@purchase, @subscription, @imported_customer, @follower].all?(&:nil?)
        render json: { success: false, message: "Could not find related object to the installment." }, status: :not_found
      end
    end

    # Serializing a post creates a content link for the purchase, so the pair has to be checked
    # first. Later edits to a post's audience, and the last post sent to new members, leave real
    # recipients outside the current filters.
    def post_reaches_purchase?(purchase)
      return false if purchase.nil? || purchase.seller_id != @installment.user.id
      return true if @installment.eligible_purchase?(purchase)
      return true if @installment.product_type? && @installment.link_id == purchase.link_id

      CreatorContactingCustomersEmailInfo.exists?(installment_id: @installment.id, purchase_id: [purchase.id, purchase.original_purchase.id])
    end

    def follows_post_seller?(follower)
      return false if follower.nil? || !library_owner.confirmed?
      return false if follower.followed_id != @installment.user.id || @installment.needs_purchase_to_access_content?

      follower.follower_user_id == library_owner.id || library_owner_email?(follower.email)
    end
end
