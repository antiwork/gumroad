# frozen_string_literal: true

module MailerHelper
  # This regex matches all non-ASCII characters from the Latin script
  EXTENDED_LATIN_REGEX = /[\p{InLatin-1_Supplement}\p{InLatin_Extended-A}\p{InLatin_Extended-B}]/
  # This regex matches if there is a non-ASCII character from the Latin script AND a symbol
  EXTENDED_LATIN_AND_SYMBOL_REGEX = /(#{EXTENDED_LATIN_REGEX}.*[[:punct:]])|([[:punct:]].*#{EXTENDED_LATIN_REGEX})/m
  # Resend rejects a From header longer than 320 characters ("The email address length is
  # more than 320 characters long."). A non-ASCII display name is RFC 2047 base64-encoded,
  # which turns 3 bytes of name into 4 characters plus a wrapper per encoded word, so a
  # 100-character name of 4-byte letters (the User name limit is 100 characters) can
  # encode to nearly 400. Capping the display name at 120 UTF-8 bytes keeps the encoded
  # From under the limit even with a 100-character address; 120 bytes of the worst mix
  # of characters encodes to about 260 characters with a 41-character address.
  MAX_FROM_EMAIL_NAME_BYTES = 120
  private_constant :EXTENDED_LATIN_REGEX, :EXTENDED_LATIN_AND_SYMBOL_REGEX, :MAX_FROM_EMAIL_NAME_BYTES
  def header_section(heading, subheading = nil)
    render("layouts/mailers/header_section", heading:, subheading:)
  end

  def variant_names_displayable(names)
    Class.new.extend(ProductsHelper).variant_names_displayable(names)
  end

  def creators_from_email_address(username = nil)
    "#{username.presence || "creators"}@#{CREATOR_CONTACTING_CUSTOMERS_MAIL_DOMAIN}"
  end

  # Resend parses the From header itself, so a display name containing an RFC 5322
  # special ("Smith, John") must be quoted or the send is rejected.
  def from_address_with_name(name, email)
    ActionMailer::Base.email_address_with_name(email, from_email_address_name(name.to_s))
  end

  def from_email_address_name(name)
    # SendGrid bounces emails where the creator's name contains
    # at least one letter with accents and at least one symbol.
    # In order to go around this issue, we fallback to using "Gumroad" as the sender name when this scenario occurs.
    if name.present? && !name.match?(EXTENDED_LATIN_AND_SYMBOL_REGEX)
      # Some mails are sent in batches via Resend, and Resend doesn't accept special characters like colons in from fields
      # So we remove those characters from the sender name if any
      name.delete("\n").gsub(User::INVALID_NAME_FOR_EMAIL_DELIVERY_REGEX, "").strip.truncate_bytes(MAX_FROM_EMAIL_NAME_BYTES)
    else
      "Gumroad"
    end
  end
end
