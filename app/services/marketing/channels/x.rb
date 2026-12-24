# frozen_string_literal: true

class Marketing::Channels::X
  Result = Struct.new(:action, :intent_url, :connect_path, keyword_init: true)

  def initialize(action, confirmation_token: nil)
    @action = action
    @confirmation_token = confirmation_token
  end

  def call
    return result if action.posted?

    # A claimed attempt is waited for, or closed as unknown once abandoned. The preflight
    # checks must not run first: require_reconnect! would reopen it to :approved and let a
    # post that X may already have accepted be sent again.
    if action.queued?
      action.close_abandoned_claim!
      return result
    end

    if !action.approved?
      action.update!(error_code: "not_approved")
    elsif action.link.user_id != action.user_id
      fail_with!("product_ownership_changed")
    elsif !action.link.published?
      fail_with!("product_not_published")
    elsif action.user.twitter_oauth_token.blank? || action.user.twitter_oauth_secret.blank?
      require_reconnect!
    elsif claim!
      post!
    end

    result
  end

  private
    attr_reader :action

    # Two executes of one action load separate instances, and X has no idempotency
    # key, so the approved→queued transition under the row lock is the claim: only
    # the request that wins it may call out.
    def claim!
      action.with_lock do
        action.reload
        next false unless action.approved?

        action.verify_confirmation!(@confirmation_token) if @confirmation_token
        action.error_code = nil
        action.queue!
        true
      end
    end

    def post!
      response = Marketing::XApi.post_tweet(user: action.user, text: action.post_text)

      if response.created?
        action.external_post_id = response.tweet_id
        action.external_url = "https://x.com/#{action.user.twitter_handle}/status/#{response.tweet_id}"
        action.error_code = nil
        action.mark_posted!
      elsif response.credits_depleted?
        fail_with!("x_credits_depleted")
        # Gumroad's own X app ran out of credits, so every seller's post fails until someone
        # tops it up. The fixed message keeps all of them in one Sentry issue.
        ErrorNotifier.notify("X posting credits are depleted", exclude_request_context: true, marketing_action_id: action.id)
      elsif response.write_forbidden?
        require_reconnect!
      elsif response.rejected?
        # X refused the request outright (duplicate copy, over-length text, app not
        # enrolled). Nothing was posted and reconnecting would not change that.
        fail_with!("x_rejected")
      else
        # Anything else — a 5xx, or a nil status from a connection that died — leaves the
        # post's fate unknown, and that is the case where X most likely did receive it.
        fail_with!("x_post_result_unknown")
      end
    end

    # Nothing reached X and the seller can fix this by reconnecting, so the action
    # stays open with the reason recorded: failing it would hide the reconnect
    # fallback until the next reload and mint a fresh recommendation every time.
    def require_reconnect!
      action.error_code = Marketing::Action::X_WRITE_PERMISSION_MISSING
      action.require_reconnect!
      # The card reaches only a seller who returns to the product; a CLI or agent attempt
      # would otherwise leave no trace. The job's claim keeps a retry from mailing twice.
      EnqueueMarketingXReconnectEmailJob.perform_async(action.user_id)
    end

    def fail_with!(code)
      action.error_code = code
      action.mark_failed!
    end

    def result
      Result.new(
        action:,
        intent_url: action.x_intent_url,
        connect_path: Rails.application.routes.url_helpers.settings_social_connections_path(
          social_connect_origin: "marketing", social_connect_product: action.link.unique_permalink),
      )
    end
end
