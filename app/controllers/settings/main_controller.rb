# frozen_string_literal: true

class Settings::MainController < Settings::BaseController
  include ActiveSupport::NumberHelper


  before_action :authorize

  def show
    render inertia: "Settings/Main/Show", props: settings_presenter.main_props
  end

  def update
    feature_announcements_result = nil
    current_seller.with_lock do
      current_seller.assign_attributes(user_params)

      # Re-entering the address already awaiting confirmation must not re-run the
      # reconfirmation, which rotates the token and retires the link already sent.
      # Validating first compares it in the normalized form that gets saved.
      if current_seller.unconfirmed_email.present? && current_seller.valid? &&
         current_seller.email == current_seller.unconfirmed_email
        current_seller.restore_attributes([:email])
      end

      current_seller.save!
      feature_announcements_result = update_feature_announcements
    end

    if params[:user][:email] == current_seller.email
      current_seller.update!(unconfirmed_email: nil)
    end

    if current_seller.refund_policy_settings_editable?
      current_seller.refund_policy.update!(
        max_refund_period_in_days: seller_refund_policy_params[:max_refund_period_in_days],
        fine_print: seller_refund_policy_params[:fine_print],
      )
    end

    current_seller.update_purchasing_power_parity_excluded_products!(params[:user][:purchasing_power_parity_excluded_product_ids])
    current_seller.update_product_level_support_emails!(params[:user][:product_level_support_emails])

    notice = if feature_announcements_result == :stale
      "Your account has been updated, but Feature announcements changed elsewhere, so that setting was not saved."
    else
      "Your account has been updated!"
    end
    redirect_to settings_main_path, status: :see_other, notice:
  rescue ActiveRecord::RecordInvalid => e
    error_message = e.record.errors.full_messages.to_sentence.presence ||
      "Something broke. We're looking into what happened. Sorry about this!"
    redirect_to settings_main_path, alert: error_message
  rescue StandardError => e
    ErrorNotifier.notify(e)
    error_message = current_seller.errors.full_messages.to_sentence.presence ||
      "Something broke. We're looking into what happened. Sorry about this!"
    redirect_to settings_main_path, alert: error_message
  end

  def resend_confirmation_email
    if current_seller.unconfirmed_email.present? || !current_seller.confirmed?
      # resend_confirmation_instructions (not send_) clears any stale SendGrid
      # suppression on the address first, so a resend can't be silently dropped.
      current_seller.resend_confirmation_instructions
      respond_to do |format|
        # The dashboard's confirm-your-email banner triggers the resend in place —
        # a redirect to the Settings page would yank the seller away from wherever
        # they were, so it gets a JSON acknowledgment instead.
        format.json { render json: { success: true } }
        format.html { redirect_to settings_main_path, status: :see_other, notice: "Confirmation email resent!" }
      end
      return
    end
    respond_to do |format|
      format.json { render json: { success: false } }
      format.html { redirect_to settings_main_path, alert: "Sorry, something went wrong. Please try again." }
    end
  end

  private
    def user_params
      permitted_params = [
        :email,
        :enable_payment_email,
        :enable_payment_push_notification,
        :enable_recurring_subscription_charge_email,
        :enable_recurring_subscription_charge_push_notification,
        :enable_free_downloads_email,
        :enable_free_downloads_push_notification,
        :announcement_notification_enabled,
        :disable_comments_email,
        :disable_reviews_email,
        :disable_review_reminders,
        :review_reminder_message,
        :disable_buyer_refund_requests,
        :hide_gumroad_app_links,
        :support_email,
        :locale,
        :timezone,
        :currency_type,
        :purchasing_power_parity_enabled,
        :purchasing_power_parity_limit,
        :purchasing_power_parity_payment_verification_disabled,
        :show_nsfw_products,
        :disable_affiliate_requests,
      ]
      permitted_params << :username if policy([:settings, :main, current_seller]).update_username?

      params.require(:user).permit(permitted_params)
    end

    # The form sends the version it rendered, so a tab opened before an unsubscribe link was
    # used can't switch the emails back on. Clients that don't send the field change nothing.
    def update_feature_announcements
      return unless params[:user].key?(:feature_announcements_subscribed)

      FeatureAnnouncementSubscription.update_from_settings!(
        current_seller,
        subscribed: ActiveModel::Type::Boolean.new.cast(params[:user][:feature_announcements_subscribed]) || false,
        rendered_version: Integer(params[:user][:feature_announcements_version].to_s, exception: false) || -1
      )
    end

    def seller_refund_policy_params
      params[:user][:seller_refund_policy]&.permit(:max_refund_period_in_days, :fine_print)
    end

    def product_level_support_emails_params
      params[:user][:product_level_support_emails]&.permit(:email, { product_ids: [] })
    end

    def fetch_discover_sales(seller)
      PurchaseSearchService.search(
        seller:,
        price_greater_than: 0,
        recommended: true,
        state: "successful",
        exclude_bundle_product_purchases: true,
        aggs: { price_cents_total: { sum: { field: "price_cents" } } }
      ).aggregations["price_cents_total"]["value"]
    end

    def authorize
      super([:settings, :main, current_seller])
    end
end
