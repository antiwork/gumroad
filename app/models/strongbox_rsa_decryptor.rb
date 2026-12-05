# frozen_string_literal: true

# Reads the raw RSA ciphertext the strongbox gem stored. Models list it as a previous encryption
# scheme, so Rails falls back to it for rows Onetime::ReencryptStrongboxFields has not rewritten.
class StrongboxRsaDecryptor
  PKCS1 = { "rsa_padding_mode" => "pkcs1" }.freeze
  # Implicit rejection turns a wrong key or corrupt bytes into a random "plaintext" instead of an
  # error. Some OpenSSL 3.0 builds (Ubuntu's) backport it, so probe for the switch rather than check
  # the version; builds that don't know the switch don't do implicit rejection.
  PKCS1_WITHOUT_IMPLICIT_REJECTION = PKCS1.merge("rsa_pkcs1_implicit_rejection" => "0").freeze

  def decrypt(encrypted_text, **)
    # Strongbox read an empty column as "" instead of raising; rows holding one must keep reading.
    return "" if encrypted_text.empty?

    self.class.rsa_key.decrypt(encrypted_text, self.class.decrypt_options)
  rescue OpenSSL::PKey::PKeyError
    raise ActiveRecord::Encryption::Errors::Decryption
  end

  def self.rsa_key
    @rsa_key ||= OpenSSL::PKey.read(GlobalConfig.get("STRONGBOX_GENERAL"), GlobalConfig.get("STRONGBOX_GENERAL_PASSWORD"))
  end

  def self.decrypt_options
    @decrypt_options ||= begin
      probe = rsa_key.public_encrypt("probe", OpenSSL::PKey::RSA::PKCS1_PADDING)
      begin
        rsa_key.decrypt(probe, PKCS1_WITHOUT_IMPLICIT_REJECTION)
        PKCS1_WITHOUT_IMPLICIT_REJECTION
      rescue OpenSSL::PKey::PKeyError
        PKCS1
      end
    end
  end
end
