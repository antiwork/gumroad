# frozen_string_literal: true

class InstagramCallbacksController < ApplicationController
  skip_before_action :verify_authenticity_token, only: [:deauthorize, :data_deletion]

  def deauthorize
    user_id = signed_request_user_id
    return head :bad_request if user_id.blank?

    unlink_instagram_identity(user_id)
    head :ok
  end

  def data_deletion
    user_id = signed_request_user_id
    return head :bad_request if user_id.blank?

    delete_instagram_data(user_id)
    confirmation_code = signed_request.confirmation_code(user_id)
    render json: {
      url: instagram_data_deletion_status_url(confirmation_code:),
      confirmation_code:,
    }
  end

  def data_deletion_status
    return head :not_found unless signed_request.valid_confirmation_code?(params[:confirmation_code])

    # Deletion runs synchronously in #data_deletion, so any valid confirmation
    # code means the work is already done; this endpoint is intentionally stateless.
    render plain: "Instagram data deletion completed."
  end

  private
    def signed_request_user_id
      signed_request.parse(params[:signed_request])&.fetch("user_id", nil)&.to_s
    end

    def signed_request
      @_signed_request ||= InstagramSignedRequest.new
    end

    # Deauthorize only ends the live link; the verified identity stays as
    # shared-identity veto evidence, like an in-app disconnect.
    def unlink_instagram_identity(user_id)
      verifications = instagram_verifications(user_id)
      identities = instagram_identities(user_id)
      if verifications.none? && identities.none?
        log_unmatched_instagram_callback("deauthorize", user_id)
        return
      end
      # A callback keyed on the app-scoped id names no verification row, so also supersede the
      # live row of every account whose Instagram identity ends here.
      linked_user_ids = identities.pluck(:user_id)
      verifications.current.update_all(superseded_at: Time.current)
      SocialConnectVerification.current
                                 .where(platform: "instagram", user_id: linked_user_ids)
                                 .update_all(superseded_at: Time.current)
      identities.delete_all
    end

    # Meta's data-deletion request means erase, not retain.
    def delete_instagram_data(user_id)
      verifications = instagram_verifications(user_id)
      identities = instagram_identities(user_id)
      if verifications.none? && identities.none?
        log_unmatched_instagram_callback("data_deletion", user_id)
        return
      end
      verifications.delete_all
      SocialConnectVerification.where(platform: "instagram", user_id: identities.pluck(:user_id)).delete_all
      identities.delete_all
    end

    # Meta may send the Instagram account id or the app-scoped id `/me` returns under
    # Unified Login; match either.
    def instagram_verifications(user_id)
      SocialConnectVerification.where(platform: "instagram")
                               .where("uid = :id OR app_scoped_uid = :id", id: user_id)
    end

    def instagram_identities(user_id)
      UserInstagramIdentity.where(instagram_user_id: user_id).or(
        UserInstagramIdentity.where(app_scoped_user_id: user_id)
      )
    end

    # Nothing matched, so tell the log which id Meta sends. Without this the first real
    # ping deletes nothing and reports 200, and there is no way to learn what to match on.
    def log_unmatched_instagram_callback(callback, user_id)
      Rails.logger.warn("Instagram #{callback} for an unknown user_id=#{user_id} (matched neither an " \
                        "Instagram account id nor a stored app-scoped id)")
    end
end
