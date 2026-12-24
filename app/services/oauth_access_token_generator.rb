# frozen_string_literal: true

# The fixed prefix lets secret scanners recognize a Gumroad API token that was committed or published by mistake.
# The last 6 characters are the CRC32 of the random part in base62, so a scanner can reject a lookalike string.
# Tokens issued before this format existed keep working: lookup compares the whole string and never checks the checksum.
class OauthAccessTokenGenerator
  PREFIX = "gmrd_at_"
  RANDOM_LENGTH = 43
  CHECKSUM_LENGTH = 6
  BASE62_ALPHABET = [*"0".."9", *"A".."Z", *"a".."z"].freeze

  def self.generate(_attributes = {})
    random_part = SecureRandom.alphanumeric(RANDOM_LENGTH)
    "#{PREFIX}#{random_part}#{checksum(random_part)}"
  end

  def self.checksum(random_part)
    Zlib.crc32(random_part).digits(62).reverse.map { |digit| BASE62_ALPHABET[digit] }.join.rjust(CHECKSUM_LENGTH, "0")
  end
end
