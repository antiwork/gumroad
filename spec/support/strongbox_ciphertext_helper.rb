# frozen_string_literal: true

# Writes a column the way the strongbox gem did, bypassing Active Record Encryption.
module StrongboxCiphertextHelper
  def write_rsa_ciphertext(record, field, plaintext)
    write_raw(record, field, StrongboxRsaDecryptor.rsa_key.public_encrypt(plaintext, OpenSSL::PKey::RSA::PKCS1_PADDING))
  end

  def read_raw(record, field)
    record.class.connection.select_value("SELECT #{field} FROM #{record.class.table_name} WHERE id = #{record.id.to_i}")
  end

  def write_raw(record, field, bytes)
    record.class.connection.execute("UPDATE #{record.class.table_name} SET #{field} = x'#{bytes.unpack1("H*")}' WHERE id = #{record.id.to_i}")
  end
end
