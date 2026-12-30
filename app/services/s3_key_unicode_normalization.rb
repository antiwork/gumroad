# frozen_string_literal: true

require "cgi"

# S3 object keys are compared byte-for-byte, but the key we persisted and the key of the object
# in the bucket can still be two different spellings of the same filename:
#
# * Unicode normalization: "é" can be a single precomposed character (NFC form) or an "e"
#   followed by a combining accent mark (NFD form, which is what macOS produces when uploading
#   files).
# * Percent-encoding: an older uploader stored part of the filename percent-encoded
#   ("iGdP%202012%20Agosto%20(HD).mp4") while the object was written under the decoded name
#   ("iGdP 2012 Agosto (HD).mp4").
# * HTML entities: an older uploader stored the filename HTML-escaped
#   ("Claude_Beginner&#39;s_Guide.pdf") while the object was written under the decoded name
#   ("Claude_Beginner's_Guide.pdf").
#
# When the key we persisted in the database uses a different spelling than the actual object
# key in S3, lookups raise Aws::S3::Errors::NotFound even though the file is really there — and
# the buyer or seller is wrongly told their file is gone.
#
# This module computes the alternative spellings of a key and finds the one that actually
# exists in the bucket, so callers can fall back to it instead of failing.
module S3KeyUnicodeNormalization
  extend self

  NORMALIZATION_FORMS = [:nfd, :nfc].freeze

  # Returns the first alternative spelling of `s3_key` (different from `s3_key` itself) that
  # exists in the bucket, or nil when none do. For plain-ASCII keys with no percent-encoded
  # characters there are no variants, so this makes no S3 calls at all — genuinely missing
  # objects still fail fast.
  def existing_variant(s3_key, bucket: S3_BUCKET)
    variants(s3_key).find do |variant|
      Aws::S3::Resource.new.bucket(bucket).object(variant).exists?
    end
  end

  # The distinct alternative spellings of `s3_key`, excluding `s3_key` itself: the other
  # Unicode normalization forms, the percent-decoded key, and the normalization forms of the
  # decoded key. Returns an empty array for keys that cannot be decoded or normalized (e.g.
  # binary or invalid encodings).
  def variants(s3_key)
    candidates = normalization_forms(s3_key)
    if (decoded = percent_decoded(s3_key))
      candidates << decoded
      candidates.concat(normalization_forms(decoded))
    end
    if (decoded = html_entity_decoded(s3_key))
      candidates << decoded
      candidates.concat(normalization_forms(decoded))
    end
    candidates.uniq
  end

  private
    def normalization_forms(s3_key)
      NORMALIZATION_FORMS.filter_map do |form|
        variant = s3_key.unicode_normalize(form)
        variant unless variant == s3_key
      end
    rescue ArgumentError, EncodingError
      []
    end

    # The key with every %XX escape decoded, or nil when there is nothing to decode or the
    # result is not a valid string for a key. Only literal percent escapes are decoded — a "+"
    # stays a "+", so this matches the spelling `ProductFile#rename_in_storage` stores.
    def percent_decoded(s3_key)
      return unless s3_key.match?(/%[0-9A-Fa-f]{2}/)
      # An encoded path separator or a dot segment could climb into another uploader's folder
      # once decoded, so such a key is never used as a lookup variant.
      return if s3_key.match?(/%2f|%5c|\\/i)

      decoded = URI::DEFAULT_PARSER.unescape(s3_key)
      return if decoded == s3_key || !decoded.valid_encoding?
      return if decoded.split("/").any? { "." == _1 || ".." == _1 }

      decoded
    rescue ArgumentError, EncodingError
      nil
    end

    # The key with every HTML entity decoded, or nil when there is nothing to decode or the
    # result is not a valid string for a key. A decoded path separator, backslash or dot
    # segment could climb into another uploader's folder, so such a key is never used.
    def html_entity_decoded(s3_key)
      return unless s3_key.match?(/&(#[0-9]+|#x[0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]*);/)

      decoded = CGI.unescapeHTML(s3_key)
      return if decoded == s3_key || !decoded.valid_encoding?
      return if decoded.count("/") != s3_key.count("/") || decoded.include?("\\")
      return if decoded.split("/").any? { "." == _1 || ".." == _1 }

      decoded
    rescue ArgumentError, EncodingError
      nil
    end
end
