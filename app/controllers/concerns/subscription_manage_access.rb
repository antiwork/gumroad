# frozen_string_literal: true

# What lets a browser manage a subscription without a login.
module SubscriptionManageAccess
  private
    def manages_subscription?(subscription, manage_session: params[:manage_session])
      cookie = cookies.encrypted[subscription.cookie_key]
      return true if cookie.present? && ActiveSupport::SecurityUtils.secure_compare(cookie, subscription.external_id)

      subscription.manage_session?(manage_session)
    end
end
