# frozen_string_literal: true

module RecordsAccessTokenUse
  # Written at most once in this time per token, so a busy integration does not update its row on every request.
  ACCESS_TOKEN_USE_INTERVAL = 1.day

  private
    def doorkeeper_authorize!(...)
      super
      record_access_token_use unless performed?
    end

    def record_access_token_use
      last_used_at = doorkeeper_token.last_used_at
      return if last_used_at && last_used_at > ACCESS_TOKEN_USE_INTERVAL.ago

      Doorkeeper::AccessToken.where(id: doorkeeper_token.id).update_all(last_used_at: Time.current)
    rescue => e
      Rails.logger.error("Failed to record access token use: #{e.message}")
    end
end
