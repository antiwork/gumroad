# frozen_string_literal: true

# Turns off the API tokens that were found in public and tells their owners.
class RevokeLeakedAccessTokens
  def initialize(reports)
    @reports = reports
  end

  def perform
    # Every token is turned off before the first email is queued, so a mail failure leaves none working.
    reported = @reports.filter_map { revoke(_1) }
    reported.each { |access_token, url| email_owner(access_token, url) }
  end

  private
    def revoke(report)
      token = report["token"]
      return unless token.is_a?(String) && token.present?

      access_token = Doorkeeper::AccessToken.by_token(token)
      return if access_token.nil?

      unless access_token.revoked?
        # Saved together with the revocation: the only record that the owner still has to be told.
        ApplicationRecord.transaction do
          access_token.revoke
          SentEmailInfo.set_key!(unsent_email_key(access_token))
        end
        Rails.logger.info("Revoked access token #{access_token.id}: GitHub secret scanning found it in public")
      end
      [access_token, report["url"]]
    end

    # The record goes away only after the email is queued. If queueing fails, the same report sent
    # again finds it and queues the email then. A token its owner turned off has no such record.
    def email_owner(access_token, url)
      unsent = SentEmailInfo.find_by(key: unsent_email_key(access_token))
      return if unsent.nil?

      ContactingCreatorMailer.api_token_leaked(access_token.id, url).deliver_later(queue: "critical")
      unsent.destroy!
    end

    def unsent_email_key(access_token)
      SentEmailInfo.mailer_key_digest("ContactingCreatorMailer", "api_token_leaked_unsent", access_token.id)
    end
end
