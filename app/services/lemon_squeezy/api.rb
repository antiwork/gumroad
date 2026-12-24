# frozen_string_literal: true

# Reads a seller's Lemon Squeezy account with the API key that the seller gave for one import.
# Only GET requests, and only to the fixed API host. Lemon Squeezy keys have no read-only scope.
class LemonSqueezy::Api
  class Error < StandardError; end
  class InvalidKey < Error; end
  class NotFound < Error; end
  # A response that can succeed later, such as a rate limit.
  class TemporaryError < StandardError; end

  BASE_URL = "https://api.lemonsqueezy.com/v1"
  FILE_URL_FORMAT = %r{\A#{Regexp.escape(BASE_URL)}/files/(\d+)\z}
  HEADERS = { "Accept" => "application/vnd.api+json", "Content-Type" => "application/vnd.api+json" }.freeze
  PAGE_SIZE = 100
  REQUEST_TIMEOUT = 10.seconds
  INVALID_KEY_MESSAGE = "Lemon Squeezy did not accept this API key. Check that you copied all of it."

  def self.file_url(file_id) = "#{BASE_URL}/files/#{file_id}"

  def initialize(api_key)
    @api_key = api_key.to_s.strip
  end

  def get(path, query = {})
    raise InvalidKey, "Enter your Lemon Squeezy API key." if api_key.empty?
    # The key goes into a header, and a line break in a header value is an ArgumentError, not a refusal.
    raise InvalidKey, INVALID_KEY_MESSAGE if api_key.match?(/[[:cntrl:]]/)

    response = HTTParty.get("#{BASE_URL}#{path}", query:, headers: HEADERS.merge("Authorization" => "Bearer #{api_key}"), timeout: REQUEST_TIMEOUT.to_i, follow_redirects: false)
    case response.code
    when 200 then response.parsed_response.is_a?(Hash) ? response.parsed_response : raise(Error, "Lemon Squeezy sent a response that we could not read.")
    when 401, 403 then raise InvalidKey, INVALID_KEY_MESSAGE
    when 404 then raise NotFound, "Lemon Squeezy no longer has this item."
    when 408, 425, 429, 500.. then raise TemporaryError, "Lemon Squeezy answered with HTTP #{response.code}."
    else raise Error, "Lemon Squeezy answered with HTTP #{response.code}."
    end
  rescue JSON::ParserError
    raise Error, "Lemon Squeezy sent a response that we could not read."
  end

  # Every item of a list endpoint. `deadline` is a monotonic clock time, shared by the lists of one catalog.
  def list(path, deadline:)
    items = []
    page = 1
    loop do
      raise TemporaryError, "Lemon Squeezy took too long to list the catalog." if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      body = get(path, { "page[number]" => page, "page[size]" => PAGE_SIZE })
      items.concat(Array(body["data"]))
      break if page >= body.dig("meta", "page", "lastPage").to_i

      page += 1
    end
    items
  end

  # The current download link and name of a file. The link expires after an hour, so the import asks
  # for it just before each download.
  def file(file_url)
    file_id = file_url.to_s[FILE_URL_FORMAT, 1]
    raise Error, "Not a Lemon Squeezy file." if file_id.nil?

    attributes = get("/files/#{file_id}").dig("data", "attributes").to_h
    { url: attributes["download_url"], filename: attributes["name"] }
  end

  private
    attr_reader :api_key
end
