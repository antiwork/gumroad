# frozen_string_literal: true

# Rack::SSL is skipped for hosts other than DOMAIN (custom domains and domains.gumroad.com), so
# it never adds `Secure` to cookies set there. This adds it to every cookie of a response to a
# request that arrived over HTTPS, and leaves plain-HTTP responses alone.
class SecureCookiesOnHttps
  def initialize(app)
    @app = app
  end

  def call(env)
    status, headers, body = @app.call(env)
    flag_cookies!(headers) if Rack::Request.new(env).scheme == "https"
    [status, headers, body]
  end

  private
    def flag_cookies!(headers)
      cookies = headers["Set-Cookie"] || headers["set-cookie"]
      return if cookies.blank?

      key = headers.key?("Set-Cookie") ? "Set-Cookie" : "set-cookie"
      list = cookies.is_a?(Array) ? cookies : cookies.split("\n")
      flagged = list.map { |cookie| cookie.match?(/;\s*secure\s*(;|\z)/i) ? cookie : "#{cookie}; secure" }
      headers[key] = cookies.is_a?(Array) ? flagged : flagged.join("\n")
    end
end
