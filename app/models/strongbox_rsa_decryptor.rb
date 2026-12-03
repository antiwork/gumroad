# frozen_string_literal: true

# Reads the raw RSA ciphertext the strongbox gem stored. Models list it as a previous encryption
# scheme, so Rails falls back to it for rows Onetime::ReencryptStrongboxFields has not rewritten.
class StrongboxRsaDecryptor
  # On OpenSSL 3.2+ implicit rejection turns a wrong key or corrupt bytes into a random "plaintext".
  # Older versions raise on their own and do not know the option.
  OPTIONS = { "rsa_padding_mode" => "pkcs1" }
    .merge(OpenSSL::OPENSSL_VERSION_NUMBER >= 0x30200000 ? { "rsa_pkcs1_implicit_rejection" => "0" } : {})
    .freeze

  def decrypt(encrypted_text, **)
    self.class.rsa_key.decrypt(encrypted_text, OPTIONS)
  rescue OpenSSL::PKey::PKeyError
    raise ActiveRecord::Encryption::Errors::Decryption
  end

  def self.rsa_key
    @rsa_key ||= OpenSSL::PKey.read(GlobalConfig.get("STRONGBOX_GENERAL"), GlobalConfig.get("STRONGBOX_GENERAL_PASSWORD"))
  end
end
