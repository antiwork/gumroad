# frozen_string_literal: true

# A guest proves a membership is theirs with the encrypted cookie the manage-membership page sets.
module ManageMembershipCookie
  private
    def manage_cookie_verifier
      ->(subscription) do
        cookie = cookies.encrypted[subscription.cookie_key]
        cookie.present? && ActiveSupport::SecurityUtils.secure_compare(cookie, subscription.external_id)
      end
    end
end
