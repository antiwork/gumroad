# frozen_string_literal: true

class SecureCookiesOnHttps
  def initialize(app)
    @app = app
  end

  def call(env)
    status, headers, body = @app.call(env)
    flag_cookies!(headers) if secure_request?(env)
    [status, headers, body]
  end

  private
    def secure_request?(env)
      return true if Rack::Request.new(env).scheme == "https"

      # The production edge redirects HTTP for its own CNAME before proxying to Rails over HTTP.
      Rails.env.production? && env["HTTP_HOST"] == CUSTOM_DOMAIN_CNAME
    end

    def flag_cookies!(headers)
      cookies = headers["Set-Cookie"] || headers["set-cookie"]
      return if cookies.blank?

      key = headers.key?("Set-Cookie") ? "Set-Cookie" : "set-cookie"
      list = cookies.is_a?(Array) ? cookies : cookies.split("\n")
      flagged = list.map { |cookie| cookie.match?(/;\s*secure\s*(;|\z)/i) ? cookie : "#{cookie}; secure" }
      headers[key] = cookies.is_a?(Array) ? flagged : flagged.join("\n")
    end
end
