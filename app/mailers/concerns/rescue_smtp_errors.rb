# frozen_string_literal: true

module RescueSmtpErrors
  extend ActiveSupport::Concern

  # Resend allows a fixed number of requests per second, and over SMTP it refuses the mail above
  # that with a "550", the code for a permanent failure: "550 Too many requests. You can only make
  # 250 requests per second." It did not take the message, so sending it again later is safe.
  RATE_LIMITED = /too many requests|rate limit/i

  def self.rate_limited?(exception)
    exception.is_a?(Net::SMTPFatalError) && exception.response&.message.to_s.match?(RATE_LIMITED)
  end

  included do
    rescue_from ArgumentError do |exception|
      if exception.message.include? "SMTP To address may not be blank"
        Rails.logger.error "Mailer Error: #{exception.inspect}"
      else
        raise exception
      end
    end

    rescue_from Net::SMTPAuthenticationError, Net::SMTPSyntaxError, Net::SMTPFatalError do |exception|
      # MailDeliveryJob retries SMTPServerBusy.
      raise Net::SMTPServerBusy.new(exception.response, message: exception.message) if RescueSmtpErrors.rate_limited?(exception)

      Rails.logger.error "Mailer Error: #{exception.class}: #{exception.response&.message}"
    end
  end
end
