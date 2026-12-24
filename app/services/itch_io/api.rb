# frozen_string_literal: true

# Reads a seller's itch.io account with the API key that the seller gave for one import.
# Only GET requests, and only to the fixed API host. itch.io keys have no read-only scope.
#
# https://itch.io/docs/api/serverside documents the profile and the games. The uploads and their
# downloads are the endpoints that itch.io's own client uses: https://github.com/itchio/go-itchio.
class ItchIo::Api
  class Error < StandardError; end
  class InvalidKey < Error; end
  class NotFound < Error; end
  # A response that can succeed later, such as a rate limit.
  class TemporaryError < StandardError; end

  BASE_URL = "https://api.itch.io"
  FILE_URL_FORMAT = %r{\A#{Regexp.escape(BASE_URL)}/uploads/(\d+)/download\z}
  HEADERS = { "Accept" => "application/vnd.itch.v2" }.freeze
  REQUEST_TIMEOUT = 10.seconds
  MAX_RESPONSE_BYTES = 20.megabytes
  # itch.io allows 8 requests per second.
  REQUEST_INTERVAL = 0.15
  MAX_RATE_LIMIT_WAITS = 3
  MAX_RATE_LIMIT_WAIT = 30

  INVALID_KEY_MESSAGE = "That API key did not work. Check that you copied the whole key, or generate a new one."
  UNREADABLE_MESSAGE = "We could not read your itch.io account. Try again in a few minutes."

  def self.file_url(upload_id) = "#{BASE_URL}/uploads/#{upload_id}/download"

  # `patient` spaces the requests and waits when itch.io asks for fewer. For a background job only: a
  # web request must not sleep.
  def initialize(api_key, patient: false)
    @api_key = api_key.to_s.strip
    @patient = patient
  end

  def profile = fetch("/profile", "user", Hash)

  # Every project of the account. The endpoint has no pages.
  def games = fetch("/profile/games", "games", Array)

  def uploads(game_id) = fetch("/games/#{Integer(game_id)}/uploads", "uploads", Array)

  # The current download link of a file. itch.io redirects to storage with a signed link that expires, so
  # the import asks for it just before each download, and the key never leaves the API host.
  def download_url(file_url)
    upload_id = file_url.to_s[FILE_URL_FORMAT, 1]
    raise Error, "Not an itch.io file." if upload_id.nil?

    get("/uploads/#{upload_id}/download", expect_redirect: true)
  end

  private
    attr_reader :api_key, :patient

    def fetch(path, key, type)
      value = JSON.parse(get(path))
      value = value[key] if value.is_a?(Hash)
      # An empty Lua table is a JSON object, so itch.io can send {} for an empty list.
      value = [] if type == Array && value == {}
      raise Error, UNREADABLE_MESSAGE unless value.is_a?(type)

      value
    rescue JSON::ParserError
      raise Error, UNREADABLE_MESSAGE
    end

    def get(path, expect_redirect: false)
      raise InvalidKey, "Enter your itch.io API key." if api_key.empty?
      # The key goes into a header, and a line break in a header value is an ArgumentError, not a refusal.
      raise InvalidKey, INVALID_KEY_MESSAGE if api_key.match?(/[[:cntrl:]]/)

      waits = 0
      begin
        sleep(REQUEST_INTERVAL) if patient
        request(path, expect_redirect:)
      rescue RateLimited => e
        raise unless patient && waits < MAX_RATE_LIMIT_WAITS

        waits += 1
        sleep(e.retry_after.clamp(waits * 2, MAX_RATE_LIMIT_WAIT))
        retry
      end
    end

    class RateLimited < TemporaryError
      attr_reader :retry_after

      def initialize(retry_after)
        @retry_after = retry_after.to_i
        super("itch.io answered with HTTP 429.")
      end
    end
    private_constant :RateLimited

    def request(path, expect_redirect:)
      body = +""
      response = HTTParty.get("#{BASE_URL}#{path}", headers: HEADERS.merge("Authorization" => "Bearer #{api_key}"), timeout: REQUEST_TIMEOUT.to_i, follow_redirects: false, stream_body: true, format: :plain) do |fragment|
        # A file that came back in place of a link must not fill the memory.
        raise Error, "itch.io gave no download link for this file." if expect_redirect && fragment.code == 200

        body << fragment
        raise Error, UNREADABLE_MESSAGE if body.bytesize > MAX_RESPONSE_BYTES
      end

      case response.code
      when 200
        raise Error, "itch.io gave no download link for this file." if expect_redirect

        body.force_encoding(Encoding::UTF_8)
      when 301, 302, 303, 307, 308
        location = response.headers["location"]
        raise Error, UNREADABLE_MESSAGE unless expect_redirect && location.present?

        location
      when 401 then raise InvalidKey, INVALID_KEY_MESSAGE
      when 403
        # itch.io answers 403 both for a bad key and for an item that the key cannot open.
        raise InvalidKey, INVALID_KEY_MESSAGE if body.include?("invalid key")
        # The API answers with JSON. Anything else is the network in front of it, which blocks for a while.
        raise TemporaryError, "itch.io refused the connection." unless body.include?("\"errors\"")

        raise Error, "itch.io did not give access to this item."
      when 404 then raise NotFound, "itch.io no longer has this item."
      when 429 then raise RateLimited, response.headers["retry-after"]
      when 408, 425, 500.. then raise TemporaryError, "itch.io answered with HTTP #{response.code}."
      else raise Error, UNREADABLE_MESSAGE
      end
    end
end
