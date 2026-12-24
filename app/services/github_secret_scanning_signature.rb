# frozen_string_literal: true

# https://docs.github.com/en/code-security/secret-scanning/secret-scanning-partnership-program/secret-scanning-partner-program
class GithubSecretScanningSignature
  class KeysUnavailable < StandardError; end

  KEYS_URL = "https://api.github.com/meta/public_keys/secret_scanning"
  CACHE_KEY = "github_secret_scanning_public_keys"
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
    cached = Rails.cache.read(CACHE_KEY)
    if cached.nil? || (!cached[:keys].key?(key_id) && cached[:fetched_at] < REFETCH_INTERVAL.ago)
      cached = { keys: fetch_keys, fetched_at: Time.current }
      Rails.cache.write(CACHE_KEY, cached, expires_in: 1.day)
    end
    cached[:keys][key_id]
  end
  private_class_method :public_key

  def self.fetch_keys
    response = HTTParty.get(KEYS_URL, headers: { "User-Agent" => "Gumroad" }, timeout: 5)
    raise KeysUnavailable, "GitHub answered #{response.code}" unless response.success?

    response.parsed_response.fetch("public_keys").to_h { [_1.fetch("key_identifier"), _1.fetch("key")] }
  rescue HTTParty::Error, Timeout::Error, SocketError, SystemCallError, OpenSSL::SSL::SSLError => e
    raise KeysUnavailable, e.message
  end
  private_class_method :fetch_keys
end
