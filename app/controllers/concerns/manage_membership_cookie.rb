# frozen_string_literal: true

# A guest proves a membership is theirs with the encrypted cookie the manage-membership page sets.
module ManageMembershipCookie
  RESTART_QUOTE_COOKIE_EXPIRY = 1.day

  private
    def manage_cookie_verifier
      ->(subscription) do
        cookie = cookies.encrypted[subscription.cookie_key]
        cookie.present? && ActiveSupport::SecurityUtils.secure_compare(cookie, subscription.external_id)
      end
    end

    # A refused trial reveals only that the trial is unavailable. Only a manage cookie
    # proves ownership and lets checkout show time left or credit for a plan change.
    def free_trial_quote_verifier
      manage = manage_cookie_verifier
      ->(subscription) do
        next true if manage.call(subscription)

        cookie = cookies.encrypted[restart_quote_cookie_key(subscription)]
        if cookie.present? && ActiveSupport::SecurityUtils.secure_compare(cookie, subscription.external_id)
          :trial_refused
        end
      end
    end

    def remember_free_trial_restart_refusals(purchase_responses, email)
      return if logged_in_user.present? || email.blank?

      purchase_responses.each_value do |response|
        next unless response.is_a?(Hash) && response[:error_code] == PurchaseErrorCode::FREE_TRIAL_RESTART_UNCONFIRMED

        # Embedded checkout cannot restore the cart or submit a paid order without this cookie.
        # A guid minted on this request means the browser sent none, so it will not keep the quote cookie either.
        if cookies[:_gumroad_guid].blank? || request.env[ApplicationController::MINTED_GUMROAD_GUID_ENV_KEY]
          response.delete(:cart_retained)
          response[:error_message] = "The free trial isn't available with this email. Sign in to continue."
          next
        end

        product = Link.find_by(unique_permalink: response[:permalink])
        subscription = product && Subscription.restartable_for_product_and_email(product:, email:)
        next if subscription.nil?

        cookies.encrypted[restart_quote_cookie_key(subscription)] = {
          value: subscription.external_id,
          httponly: true,
          expires: RESTART_QUOTE_COOKIE_EXPIRY.from_now
        }
      end
    end

    def restart_quote_cookie_key(subscription)
      "product_#{subscription.link.external_id_numeric}_restart_quote"
    end
end
