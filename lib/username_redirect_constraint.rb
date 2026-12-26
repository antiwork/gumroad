# frozen_string_literal: true

class UsernameRedirectConstraint
  def self.matches?(request)
    Subdomain.find_renamed_seller_by_request(request).present?
  end
end
