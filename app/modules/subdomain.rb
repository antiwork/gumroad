# frozen_string_literal: true

module Subdomain
  USERNAME_REGEXP = /[a-z0-9-]+/

  class << self
    def find_seller_by_request(request)
      find_seller_by_hostname(request.host)
    end

    def find_seller_by_hostname(hostname)
      if subdomain_request?(hostname)
        subdomain = hostname.split(".", 2)[0]

        return User.alive.find_by(external_id: subdomain) if /^[0-9]+$/.match?(subdomain)

        find_seller_by_username(subdomain)
      end
    end

    def find_seller_by_username(username, scope: User.alive)
      username = username.to_s
      return if username.blank?

      # Convert hyphens to underscores before looking up with usernames.
      # Related conversation: https://git.io/JJgBN
      scope.find_by(username: username.tr("-", "_"))
    end

    def from_username(username)
      return unless username.present?
      "#{username.tr("_", "-")}.#{ROOT_DOMAIN}"
    end

    # True when hostname is a seller subdomain of ours, e.g. "seller.gumroad.com".
    # Shape only: it does not check that a seller with that username exists.
    # Case and a trailing dot are ignored.
    def subdomain_host?(hostname)
      return false unless hostname.is_a?(String)

      subdomain_request?(hostname.downcase.delete_suffix(".")).present?
    end

    private
      def subdomain_request?(hostname)
        # Strip port from ROOT_DOMAIN in development and test environments since request.host doesn't contain port.
        domain = if Rails.env.development? || Rails.env.test?
          URI("#{PROTOCOL}://#{ROOT_DOMAIN}").host
        else
          ROOT_DOMAIN
        end

        # Allows lowercase letters, numbers and hyphens (to support usernames with underscores).
        # Subdomain should contain at least one letter.
        hostname =~ /\A#{USERNAME_REGEXP.source}\.#{Regexp.escape(domain)}\z/
      end
  end
end
