# frozen_string_literal: true

module MailBodyExtensions
  def sanitized
    @_sanitized ||= ActionView::Base.full_sanitizer
      .sanitize(self.encoded)
      .gsub("\r\n", " ")
      .gsub(/\s{2,}/, " ")
  end
end

# Extend Mail::Body to include the above module
Mail::Body.include(MailBodyExtensions)

module MailMessageExtensions
  # A receipt carries the invoice PDF, which makes the message multipart: `body` is then the MIME
  # container and only the HTML part holds the markup the mailer specs assert on.
  def html_body
    multipart? && html_part ? html_part.body : body
  end
end

Mail::Message.include(MailMessageExtensions)
