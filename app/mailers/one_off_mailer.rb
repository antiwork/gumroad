# frozen_string_literal: true

class OneOffMailer < ApplicationMailer
  helper InstallmentsHelper

  layout "layouts/email"

  # Mailer used to send one-off emails to user, usually via Rails console
  # `from` email address is not being monitored. If you need to receive replies from users, pass the optional
  # param `reply_to`, e.g. reply_to: ApplicationMailer::NOREPLY_EMAIL_WITH_NAME
  # The body is sanitized down to links and basic text, so a picture or GIF goes in `image_url` (host it on
  # public-files.gumroad.com) and shows full width above the body.
  def email(user_id: nil, email: nil, from: nil, subject:, body:, reply_to: nil, sender_domain: nil, unsubscribe_url: nil, image_url: nil, image_alt: "")
    email ||= User.alive.not_suspended.find_by(id: user_id)&.form_email
    return unless EmailFormatValidator.valid?(email)

    from ||= "Gumroad <hi@#{CUSTOMERS_MAIL_DOMAIN}>"
    sender_domain ||= :customers

    @subject = subject
    @body = body
    @image_url = image_url
    @image_alt = image_alt
    # The inbox shows this next to the subject. Without it, the subject shows there a second time.
    @preheader ||= TextScrubber.format(body.to_s, encode_special_chars: false).squish.truncate(250)

    if unsubscribe_url.present?
      @unsub_link = unsubscribe_url
      # RFC 8058: mail providers POST this URL when the reader uses their own unsubscribe button.
      headers["List-Unsubscribe"] = "<#{unsubscribe_url}>"
      headers["List-Unsubscribe-Post"] = "List-Unsubscribe=One-Click"
    end

    options = {
      to: email,
      from: from,
      subject: @subject,
      delivery_method_options: MailerInfo.random_delivery_method_options(domain: sender_domain.to_sym, to: email)
    }
    options[:reply_to] = reply_to if reply_to.present?

    mail options
  end

  def email_using_installment(user_id: nil, email: nil, installment_external_id:, subject: nil, reply_to: nil)
    @installment = Installment.find_by_external_id(installment_external_id)
    @preheader = @installment.truncated_description

    email(user_id:, email:, subject: subject || @installment.subject, reply_to:, body: nil)
  end
end
