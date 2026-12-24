# frozen_string_literal: true

# Turns off the API tokens that were found in public and tells their owners.
class RevokeLeakedAccessTokens
  def initialize(reports)
    @reports = reports
  end

  def perform
    # Every token is turned off before the first email is queued, so a mail failure leaves none working.
    revoked = @reports.filter_map { revoke(_1) }
    revoked.each do |access_token, url|
      ContactingCreatorMailer.api_token_leaked(access_token.id, url).deliver_later(queue: "critical")
    end
  end

  private
    def revoke(report)
      token = report["token"]
      return unless token.is_a?(String) && token.present?

      access_token = Doorkeeper::AccessToken.by_token(token)
      return if access_token.nil? || access_token.revoked?

      access_token.revoke
      Rails.logger.info("Revoked access token #{access_token.id}: GitHub secret scanning found it in public")
      [access_token, report["url"]]
    end
end
