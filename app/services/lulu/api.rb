# frozen_string_literal: true

# Talks only to Lulu's sandbox, where nothing is printed or charged.
class Lulu::Api
  class Error < StandardError; end
  class InvalidCredentials < Error; end
  # Lulu refused what we sent, such as an address or a page count. The message has Lulu's reason.
  class InvalidRequest < Error; end
  # A failure that can pass, such as a rate limit or a timeout.
  class TemporaryError < StandardError; end

  BASE_URL = "https://api.sandbox.lulu.com"
  TOKEN_PATH = "/auth/realms/glasstree/protocol/openid-connect/token"
  # Lulu's firewall answers 403 to some HTTP libraries that do not name the client.
  HEADERS = { "Accept" => "application/json", "User-Agent" => "Gumroad" }.freeze
  REQUEST_TIMEOUT = 10.seconds
  MAX_REASON_LENGTH = 500
  TRANSPORT_ERRORS = [*INTERNET_EXCEPTIONS, SystemCallError, IOError].freeze

  # What Lulu would charge us to print and mail `line_items`, each with a pod_package_id, a page_count and a quantity.
  def cost_calculation(line_items:, shipping_address:, shipping_option:)
    post("/print-job-cost-calculations/",
         headers: { "Authorization" => "Bearer #{access_token}", "Content-Type" => "application/json" },
         body: { line_items:, shipping_address:, shipping_option: }.to_json)
  end

  private
    # Lulu's token lasts an hour, so do not keep an instance for longer than a request or a job.
    def access_token
      @_access_token ||= begin
        client_key = GlobalConfig.get("LULU_CLIENT_KEY")
        client_secret = GlobalConfig.get("LULU_CLIENT_SECRET")
        raise InvalidCredentials, "The Lulu credentials are not set." if client_key.blank? || client_secret.blank?

        post(TOKEN_PATH, basic_auth: { username: client_key, password: client_secret }, body: { grant_type: "client_credentials" })["access_token"] ||
          raise(Error, "Lulu sent no access token.")
      end
    end

    def post(path, headers: {}, **options)
      response = HTTParty.post("#{BASE_URL}#{path}", headers: HEADERS.merge(headers), timeout: REQUEST_TIMEOUT.to_i, follow_redirects: false, **options)
      case response.code
      when 200, 201 then response.parsed_response.is_a?(Hash) ? response.parsed_response : raise(Error, "Lulu sent a response that we could not read.")
      when 400 then raise InvalidRequest, "Lulu refused the request: #{response.body.to_s.truncate(MAX_REASON_LENGTH)}"
      when 401 then raise InvalidCredentials, "Lulu did not accept our credentials."
      when 408, 425, 429, 500.. then raise TemporaryError, "Lulu answered with HTTP #{response.code}."
      else raise Error, "Lulu answered with HTTP #{response.code}."
      end
    rescue JSON::ParserError
      raise Error, "Lulu sent a response that we could not read."
    rescue *TRANSPORT_ERRORS => e
      raise TemporaryError, "Lulu did not answer (#{e.class})."
    end
end
