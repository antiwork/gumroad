# frozen_string_literal: true

# https://docs.github.com/en/code-security/secret-scanning/secret-scanning-partnership-program/secret-scanning-partner-program
class GithubSecretScanningSignature
  class KeysUnavailable < StandardError; end

  KEYS_URL = "https://api.github.com/meta/public_keys/secret_scanning"
  CACHE_KEY = "github_secret_scanning_public_keys"
  LAST_FETCH_CACHE_KEY = "github_secret_scanning_last_fetch"
  # An unknown key id is either a rotation or a forgery, so it may refetch only this often.
  REFETCH_INTERVAL = 1.minute

  def self.valid?(payload:, key_id:, signature:)
    return false if key_id.blank? || signature.blank?

    pem = public_key(key_id)
    return false if pem.nil?

    OpenSSL::PKey::EC.new(pem).verify("SHA256", Base64.strict_decode64(signature), payload)
  rescue ArgumentError, OpenSSL::PKey::PKeyError
    false
  end

  def self.public_key(key_id)
    keys = Rails.cache.read(CACHE_KEY)
    return keys[key_id] if keys&.key?(key_id)

    case Rails.cache.read(LAST_FETCH_CACHE_KEY)
    when "succeeded" then nil
    when "failed" then raise KeysUnavailable, "The last fetch failed less than #{REFETCH_INTERVAL.inspect} ago"
    else fetch_keys[key_id]
    end
  end
  private_class_method :public_key

  def self.fetch_keys
    response = HTTParty.get(KEYS_URL, headers: { "User-Agent" => "Gumroad" }, timeout: 5)
    raise KeysUnavailable, "GitHub answered #{response.code}" unless response.success?

    keys = response.parsed_response.fetch("public_keys").to_h { [_1.fetch("key_identifier"), _1.fetch("key")] }
    Rails.cache.write(CACHE_KEY, keys, expires_in: 1.day)
    Rails.cache.write(LAST_FETCH_CACHE_KEY, "succeeded", expires_in: REFETCH_INTERVAL)
    keys
  rescue => e
    # Remembered too, or every request would fetch again while GitHub refuses us. Reported here, so
    # one failed fetch is one error report.
    Rails.cache.write(LAST_FETCH_CACHE_KEY, "failed", expires_in: REFETCH_INTERVAL)
    ErrorNotifier.notify(e)
    raise KeysUnavailable, e.message
  end
  private_class_method :fetch_keys
end
