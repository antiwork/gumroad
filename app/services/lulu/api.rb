# frozen_string_literal: true

# Outside production this talks to Lulu's sandbox, where nothing is printed or charged.
class Lulu::Api
  class Error < StandardError; end
  class InvalidCredentials < Error; end
  # Lulu refused what we sent, such as an address or a page count. The message has Lulu's reason.
  class InvalidRequest < Error; end
  # A failure that can pass, such as a rate limit or a timeout.
  class TemporaryError < StandardError; end

  BASE_URL = Rails.env.production? ? "https://api.lulu.com" : "https://api.sandbox.lulu.com"
  TOKEN_PATH = "/auth/realms/glasstree/protocol/openid-connect/token"
  # Lulu's firewall answers 403 to some HTTP libraries that do not name the client.
  HEADERS = { "Accept" => "application/json", "User-Agent" => "Gumroad" }.freeze
  REQUEST_TIMEOUT = 10.seconds
  MAX_REASON_LENGTH = 500
  TRANSPORT_ERRORS = [*INTERNET_EXCEPTIONS, SystemCallError, IOError].freeze

  # What Lulu would charge us to print and mail `line_items`, each with a pod_package_id, a page_count and a quantity.
  def cost_calculation(line_items:, shipping_address:, shipping_option:)
    post_json("/print-job-cost-calculations/", { line_items:, shipping_address:, shipping_option: })
  end

  # Lulu gets the file from `source_url` and checks it in the background. Ask for the result with the id in the answer.
  def validate_interior(source_url:, pod_package_id:)
    post_json("/validate-interior/", { source_url:, pod_package_id: })
  end

  def interior_validation(id) = get("/validate-interior/#{id}/")

  def validate_cover(source_url:, pod_package_id:, interior_page_count:)
    post_json("/validate-cover/", { source_url:, pod_package_id:, interior_page_count: })
  end

  def cover_validation(id) = get("/validate-cover/#{id}/")

  # The width and height in points that Lulu wants for the PDF of the cover: back, spine and front, with bleed.
  def cover_dimensions(pod_package_id:, interior_page_count:)
    post_json("/cover-dimensions/", { pod_package_id:, interior_page_count: })
  end

  # Gets a token, so that a problem with it shows before the first request that matters.
  def authenticate
    access_token
    nil
  end

  # Lulu makes a new job for every call, also for the same external_id. It gets the files after it answers.
  def create_print_job(**job) = post_json("/print-jobs/", job)

  def print_job(id) = get("/print-jobs/#{id}/")

  # Newest first. `search` also looks in other fields, so compare the external_id of each result.
  def print_jobs(**query) = get("/print-jobs/?#{query.to_query}")

  # Lulu answers 400 when it is too late, and when the job is already cancelled.
  def cancel_print_job(id) = send_json(:put, "/print-jobs/#{id}/status/", { name: "CANCELED" })

  private
    # Lulu's token lasts an hour, so do not keep an instance for longer than a request or a job.
    def access_token
      @_access_token ||= begin
        client_key = GlobalConfig.get("LULU_CLIENT_KEY")
        client_secret = GlobalConfig.get("LULU_CLIENT_SECRET")
        raise InvalidCredentials, "The Lulu credentials are not set." if client_key.blank? || client_secret.blank?

        request(:post, TOKEN_PATH, basic_auth: { username: client_key, password: client_secret }, body: { grant_type: "client_credentials" })["access_token"] ||
          raise(Error, "Lulu sent no access token.")
      end
    end

    def get(path) = request(:get, path, headers: authorization)

    def post_json(path, body) = send_json(:post, path, body)

    def send_json(method, path, body)
      request(method, path, headers: { **authorization, "Content-Type" => "application/json" }, body: body.to_json)
    end

    def authorization = { "Authorization" => "Bearer #{access_token}" }

    def request(method, path, headers: {}, **options)
      response = HTTParty.public_send(method, "#{BASE_URL}#{path}", headers: HEADERS.merge(headers), timeout: REQUEST_TIMEOUT.to_i, follow_redirects: false, **options)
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
