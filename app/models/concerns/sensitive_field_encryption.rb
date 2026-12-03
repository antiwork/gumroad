# frozen_string_literal: true

# Encrypts with AES-256-GCM. Rows written earlier hold Strongbox's RSA ciphertext and still decrypt
# through Strongbox until Onetime::ReencryptSensitiveFields rewrites them.
module SensitiveFieldEncryption
  extend ActiveSupport::Concern

  KEY_NAME = "SENSITIVE_FIELDS_ENCRYPTION_KEY"

  class Lock < Strongbox::Lock
    PREFIX = "aes256gcm.v1:"
    KEY_BYTES = 32

    def self.encryptor
      encoded_key = GlobalConfig.get(KEY_NAME)
      return if encoded_key.blank?

      key = Base64.strict_decode64(encoded_key)
      raise ArgumentError, "#{KEY_NAME} must decode to #{KEY_BYTES} bytes" if key.bytesize != KEY_BYTES

      # Strongbox hands back binary strings; NullSerializer keeps the bytes exact instead of JSON-encoding them.
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: ActiveSupport::MessageEncryptor::NullSerializer)
    end

    # Until the key is provisioned, keep writing what Strongbox writes.
    def encrypt(plaintext)
      encryptor = self.class.encryptor
      return super if encryptor.nil?
      return if plaintext.blank?

      @instance[@name] = PREFIX + encryptor.encrypt_and_sign(plaintext.to_s, purpose:)
    end

    def decrypt(password = nil, ciphertext = nil)
      ciphertext ||= @instance[@name]
      return super if password.nil? || !ciphertext&.start_with?(PREFIX)

      encryptor = self.class.encryptor || raise(Strongbox::StrongboxError, "#{KEY_NAME} is not set")
      # A purpose mismatch comes back nil rather than raising; nothing blank is ever encrypted.
      encryptor.decrypt_and_verify(ciphertext.delete_prefix(PREFIX), purpose:) ||
        raise(ActiveSupport::MessageEncryptor::InvalidMessage, "#{purpose} does not match the ciphertext")
    end

    private
      # Binds ciphertext to its column, so one field's value cannot be pasted into another.
      def purpose
        "#{@instance.class.table_name}.#{@name}"
      end
  end

  # Strongbox includes its own lock_for when a field is declared, which would shadow an included one.
  module LockFor
    def lock_for(name)
      @_locks ||= {}
      @_locks[name] ||= Lock.new(name, self, self.class.lock_options[name])
    end
  end

  included do
    prepend LockFor
  end

  class_methods do
    # The RSA keys stay configured so rows not yet rewritten can be read.
    def encrypts_sensitive_field(name)
      encrypt_with_public_key name,
                              symmetric: :never,
                              public_key: OpenSSL::PKey.read(GlobalConfig.get("STRONGBOX_GENERAL"),
                                                             GlobalConfig.get("STRONGBOX_GENERAL_PASSWORD")).public_key,
                              private_key: GlobalConfig.get("STRONGBOX_GENERAL")
    end
  end
end
