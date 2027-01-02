# frozen_string_literal: true

class Api::Mobile::InstallmentsController < Api::Mobile::BaseController
  before_action { doorkeeper_authorize! :mobile_api }
  before_action :fetch_installment, only: [:show]
  before_action :fetch_context_object, only: [:show]

  def show
    render json: { success: true, installment: @installment.installment_mobile_json_data(purchase: @purchase,
                                                                                         subscription: @subscription,
                                                                                         imported_customer: @imported_customer) }
  end

  private
    def fetch_installment
      @installment = Installment.alive.published.find_by_external_id(params[:id])
      render json: { success: false, message: "Could not find installment" }, status: :not_found if @installment.nil?
    end

    def fetch_context_object
      if params[:purchase_id].present?
        purchase = Purchase.find_by_external_id(params[:purchase_id])
        @purchase = purchase if in_library?(purchase, post: @installment)
      elsif params[:subscription_id].present?
        subscription = Subscription.find_by_external_id(params[:subscription_id])
        @subscription = subscription if subscription_in_library?(subscription, post: @installment)
      elsif params[:imported_customer_id].present?
        imported_customer = ImportedCustomer.find_by_external_id(params[:imported_customer_id])
        @imported_customer = imported_customer if imported_customer_in_library?(imported_customer, post: @installment)
      elsif params[:follower_id].present?
        is_shared_post = eligible_follower?(Follower.find_by_external_id(params[:follower_id]))
      else
        # The notification that an affiliate gets names no purchase and no follower.
        is_shared_post = shared_post_in_library?(@installment)
      end

      # A buyer or follower that is not the caller's gets the same answer as one that does not exist.
      if [@purchase, @subscription, @imported_customer].all?(&:nil?) && !is_shared_post
        render json: { success: false, message: "Could not find related object to the installment." }, status: :not_found
      end
    end

    def eligible_follower?(follower)
      return false if follower.nil? || !library_owner.confirmed?
      return false unless follower.followed_id == @installment.user.id
      return false unless follower.follower_user_id == library_owner.id || library_owner_email?(follower.email)

      return false unless @installment.audience_type? || @installment.follower_type?

      @installment.available_to_mobile_audience?(follower.email)
    end
end
