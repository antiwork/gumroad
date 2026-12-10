# frozen_string_literal: true

class PostEmailApi
  RESEND_EXCLUDED_DOMAINS = ["example.com", "example.org", "example.net", "test.com"]
  private_constant :RESEND_EXCLUDED_DOMAINS

  def self.process(**args)
    post = args[:post]
    recipients = args[:recipients]

    if relaunch_send?(post)
      # The relaunch domain exists only at Resend, and its own IP pool is the point of the flag.
      blocked, resendable = recipients.partition do |recipient|
        MailerInfo.force_sendgrid_for_recipients?(recipient[:email])
      end
      PostResendApi.process(**args.merge(recipients: resendable)) if resendable.any?
      PostSendgridApi.process(**args.merge(recipients: blocked)) if blocked.any?
      return
    end

    if Feature.inactive?(:use_resend_for_post_emails, post&.seller)
      return PostSendgridApi.process(**args)
    end

    if Feature.active?(:force_resend_for_post_emails, post&.seller)
      # Even on the force-Resend flag, recipients at domains that reject
      # Resend's sending IPs have to go via SendGrid or they receive nothing at
      # all — see MailerInfo::UNITED_INTERNET_RECIPIENT_DOMAINS.
      blocked, resendable = recipients.partition do |recipient|
        MailerInfo.force_sendgrid_for_recipients?(recipient[:email])
      end

      PostResendApi.process(**args.merge(recipients: resendable)) if resendable.any?
      PostSendgridApi.process(**args.merge(recipients: blocked)) if blocked.any?
      return
    end

    # Split recipients based on email provider determination
    recipients_by_provider = recipients.group_by { provider_for(post: post, email: _1[:email]) }

    resend_recipients = recipients_by_provider[MailerInfo::EMAIL_PROVIDER_RESEND] || []
    sendgrid_recipients = recipients_by_provider[MailerInfo::EMAIL_PROVIDER_SENDGRID] || []

    PostResendApi.process(**args.merge(recipients: resend_recipients)) if resend_recipients.any?
    PostSendgridApi.process(**args.merge(recipients: sendgrid_recipients)) if sendgrid_recipients.any?
  end

  # A Relaunch send goes out from its own Resend sending domain (gp#5672), so it does not take the
  # random provider split: only the recipients Resend cannot reach fall back to SendGrid.
  def self.relaunch_send?(post)
    post.present? && post.relaunch?
  end

  def self.provider_for(post:, email:)
    if relaunch_send?(post)
      return MailerInfo::EMAIL_PROVIDER_SENDGRID if MailerInfo.force_sendgrid_for_recipients?(email)

      return MailerInfo::EMAIL_PROVIDER_RESEND
    end

    if Feature.inactive?(:use_resend_for_post_emails, post&.seller)
      MailerInfo::EMAIL_PROVIDER_SENDGRID
    elsif Feature.active?(:force_resend_for_post_emails, post&.seller)
      # Recipients whose provider policy-blocks Resend's sending IPs go to
      # SendGrid too (MailerInfo::UNITED_INTERNET_RECIPIENT_DOMAINS).
      MailerInfo.force_sendgrid_for_recipients?(email) ? MailerInfo::EMAIL_PROVIDER_SENDGRID : MailerInfo::EMAIL_PROVIDER_RESEND
    # If the email contains non-ASCII characters or special characters, route it through SendGrid.
    elsif valid_email_address_for_resend?(email) && !MailerInfo.force_sendgrid_for_recipients?(email)
      MailerInfo::Router.determine_email_provider(MailerInfo::DeliveryMethod::DOMAIN_CREATORS)
    else
      MailerInfo::EMAIL_PROVIDER_SENDGRID
    end
  end

  def self.max_recipients
    if Feature.active?(:use_resend_for_post_emails)
      PostResendApi::MAX_RECIPIENTS
    else
      PostSendgridApi::MAX_RECIPIENTS
    end
  end

  def self.max_recipients_for(provider)
    provider == MailerInfo::EMAIL_PROVIDER_RESEND ? PostResendApi::MAX_RECIPIENTS : PostSendgridApi::MAX_RECIPIENTS
  end

  private
    def self.valid_email_address_for_resend?(email)
      return false unless email.present?
      return false unless email.ascii_only?
      return false if email.length > 254

      local_part, domain = email.split("@")
      return false unless local_part.present? && domain.present?
      return false if local_part.length > 64
      return false if local_part.match?(/[^a-zA-Z0-9.+_]/)
      return false unless domain.include?(".")
      return false if RESEND_EXCLUDED_DOMAINS.include?(domain)

      # Use Rails' built-in email validation regex
      email_regex = URI::MailTo::EMAIL_REGEXP
      email.match?(email_regex)
    end
end
