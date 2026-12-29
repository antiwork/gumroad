# frozen_string_literal: true

class Settings::AdvancedController < Settings::BaseController
  before_action :authorize

  def show
    render inertia: "Settings/Advanced/Show", props: settings_presenter.advanced_props
  end

  def update
    embedded_checkout_sites, unusable_sites = EmbeddedCheckoutSites.parse(params[:embedded_checkout_sites])
    if unusable_sites.any?
      return redirect_to settings_advanced_path, alert: "#{unusable_sites.first.truncate(100)} is not a website address we can use. Write it like https://example.com."
    end
    if embedded_checkout_sites.size > EmbeddedCheckoutSites::MAX_SITES
      return redirect_to settings_advanced_path, alert: "You can list up to #{EmbeddedCheckoutSites::MAX_SITES} websites."
    end

    begin
      BlockedCustomerObject.transaction do
        block_customer_emails
      end

      if @invalid_blocked_email.present?
        return redirect_to settings_advanced_path, alert: "The email #{@invalid_blocked_email} cannot be blocked as it is invalid."
      end
    rescue => e
      ErrorNotifier.notify(e)
      logger.error "Couldn't block customer emails: #{e.message}"
      return redirect_to settings_advanced_path, alert: "Sorry, something went wrong. Please try again."
    end

    begin
      current_seller.with_lock do
        current_seller.embedded_checkout_sites = embedded_checkout_sites if saves_embedded_checkout_sites?
        current_seller.update(advanced_params)
      end
    rescue => e
      ErrorNotifier.notify(e)
      return redirect_to settings_advanced_path, alert: "Something broke. We're looking into what happened. Sorry about this!"
    end

    if params[:domain].present?
      custom_domain = current_seller.custom_domain || current_seller.build_custom_domain
      custom_domain.domain = params[:domain]
      custom_domain.verify(allow_incrementing_failed_verification_attempts_count: false)
      begin
        error_message = custom_domain.errors.full_messages.to_sentence unless custom_domain.save
      rescue ActiveRecord::RecordNotUnique
        error_message = "The custom domain is already in use."
      end
      if error_message
        return redirect_to settings_advanced_path, alert: error_message
      end
    elsif params[:domain] == "" && current_seller.custom_domain.present?
      current_seller.custom_domain.mark_deleted!
    end

    if current_seller.save
      redirect_to settings_advanced_path, status: :see_other, notice: "Your account has been updated!"
    else
      redirect_to settings_advanced_path, alert: current_seller.errors.full_messages.to_sentence
    end
  end

  # Whatever the receiver has been verifying against stops verifying the moment this returns, so
  # the new secret is only ever shown to the seller who asked for it. The seller's lock serializes
  # concurrent enable, rotate and disable calls, including two first-time enables racing to create
  # the setting under its unique user_id index.
  def rotate_ping_signing_secret
    secret = SecureRandom.hex(PingSigningSetting::SECRET_BYTES)
    current_seller.with_lock do
      setting = current_seller.ping_signing_setting || current_seller.build_ping_signing_setting
      setting.update!(secret:)
    end

    render json: { success: true, secret: }
  end

  def disable_ping_signing
    current_seller.with_lock { current_seller.ping_signing_setting&.destroy }

    render json: { success: true }
  end

  private
    def advanced_params
      params.require(:user).permit(:notification_endpoint)
    end

    # A page opened before the setting existed sends no list, and must not empty it.
    def saves_embedded_checkout_sites?
      params[:embedded_checkout_sites].is_a?(String) && Feature.active?(CheckoutPresenter::EMBEDDED_CHECKOUT_FEATURE, current_seller)
    end

    def block_customer_emails
      set_emails_to_block
      set_invalid_blocked_email_if_exists
      return if @invalid_blocked_email.present?

      if @emails_to_block.any?
        previously_blocked_emails = current_seller.blocked_customer_objects.active.email.pluck(:object_value)
        emails_to_unblock = previously_blocked_emails - @emails_to_block
        current_seller.blocked_customer_objects.active.email.where(object_value: emails_to_unblock).find_each(&:unblock!)
        @emails_to_block.each { |email| BlockedCustomerObject.block_email!(email:, seller_id: current_seller.id) }
      else
        current_seller.blocked_customer_objects.active.find_each(&:unblock!)
      end
    end

    def set_emails_to_block
      @emails_to_block = (params[:blocked_customer_emails].presence || "").split(/[\r\n]+/)
    end

    def set_invalid_blocked_email_if_exists
      @invalid_blocked_email = @emails_to_block.detect { |email| !EmailFormatValidator.valid?(email) }
    end

    def authorize
      super([:settings, :advanced, current_seller])
    end
end
