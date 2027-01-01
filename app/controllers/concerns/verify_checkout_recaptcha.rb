# frozen_string_literal: true

# The CAPTCHA checks shared by the card setup and the order or membership update that follows it.
# Including controllers define `render_error`.
module VerifyCheckoutRecaptcha
  extend ActiveSupport::Concern
  include ValidateRecaptcha

  # Long enough for a buyer to work through an image challenge, short enough that an offer cannot
  # be banked for later.
  RECAPTCHA_CHALLENGE_OFFER_TTL = 15.minutes
  # Stripe reports other wallets too, such as Link, but those buyers type a card like anyone else.
  RECAPTCHA_EXEMPT_WALLET_TYPES = %w[apple_pay google_pay].freeze

  private
    def valid_checkout_recaptcha?
      fallback = recaptcha_challenge_fallback?
      valid_recaptcha_response_and_hostname?(
        site_key: CheckoutRecaptcha.site_key(logged_in_user, challenge_fallback: fallback),
        surface: CheckoutRecaptcha.surface(logged_in_user, challenge_fallback: fallback)
      )
    end

    # The buyer is resubmitting with a token from the challenge key after being refused on score
    # alone, so verify against that key instead (gumroad-private#1590). Only an offer this server
    # issued and has not yet spent counts: :checkout carries no score threshold, so anything taken on
    # trust would let any cohort buyer opt out of the score gate on their FIRST attempt. Also ignored
    # when the challenge key is unconfigured — verifying against a blank key lands on the
    # infrastructure-error path, which fails OPEN for :checkout.
    def recaptcha_challenge_fallback?
      return @recaptcha_challenge_fallback if defined?(@recaptcha_challenge_fallback)

      @recaptcha_challenge_fallback =
        CheckoutRecaptcha.challenge_site_key.present? && redeem_recaptcha_challenge_offer?
    end

    # One redemption per issued offer. DEL returning 1 means this request is the one that spent it,
    # so concurrent submissions cannot both ride the same offer.
    def redeem_recaptcha_challenge_offer?
      offer = params[:recaptcha_challenge_offer]
      return false if offer.blank?

      $redis.del(RedisKey.recaptcha_challenge_offer(offer)) == 1
    rescue *REDIS_TRANSPORT_ERRORS => e
      ErrorNotifier.notify(e)
      false
    end

    # Offered once per order attempt, and only to the cohort whose key cannot render a challenge —
    # everyone else already checks out against the challenge key, so there is nothing to fall back
    # to. A request that already spent an offer and still failed is terminal.
    #
    # The page sends the offer back with the retry. It cannot hang on a cookie: a checkout in a frame
    # on a seller's site keeps none, so the retry would come from what looks like another browser.
    def issue_recaptcha_challenge_offer
      # Without a challenge key the client would be told a challenge is available but handed no
      # key to render it with — advertising the offer would be a dead end all over again.
      return if CheckoutRecaptcha.challenge_site_key.blank?
      return unless CheckoutRecaptcha.score_based?(logged_in_user)
      return unless recaptcha_failed_on_score_only? && !recaptcha_challenge_fallback?

      offer = SecureRandom.urlsafe_base64(32)
      $redis.set(RedisKey.recaptcha_challenge_offer(offer), "1", ex: RECAPTCHA_CHALLENGE_OFFER_TTL.to_i)
      offer
    rescue *REDIS_TRANSPORT_ERRORS => e
      ErrorNotifier.notify(e)
      nil
    end

    def recaptcha_site_key_missing_locally?
      (Rails.env.development? || Rails.env.test?) && CheckoutRecaptcha.site_key(logged_in_user).blank?
    end

    # `stripe_token` wins over the payment method when the card is charged, so a request carrying
    # both must not earn anything from the payment method.
    def submitted_payment_method_id
      params[:stripe_payment_method_id] if params[:stripe_token].blank?
    end

    def valid_wallet_payment?
      return false if [params[:wallet_type], params[:stripe_payment_method_id]].any?(&:blank?)
      # Without the feature, any wallet that Stripe confirms is exempt, as before the pass existed.
      if CheckoutRecaptchaPass.enabled?(logged_in_user)
        return false if submitted_payment_method_id.blank? || RECAPTCHA_EXEMPT_WALLET_TYPES.exclude?(params[:wallet_type])
      end

      payment_method = Stripe::PaymentMethod.retrieve(params[:stripe_payment_method_id])
      payment_method&.card&.wallet&.type == params[:wallet_type]
    rescue Stripe::StripeError
      render_error("Sorry, something went wrong.")
    end

    # Covers the order with the CAPTCHA the buyer already passed while saving the card.
    def redeem_checkout_recaptcha_pass?(purpose:, delivers_free_products:)
      pass = find_checkout_recaptcha_pass(purpose:)
      return false if pass.nil?

      if params[:stripe_payment_method_id].blank? && CardParamsHelper.check_for_errors(params).present?
        pass.redeem_for_failed_card(delivers_free_products:)
      else
        pass.redeem_for_order(submitted_payment_method_id)
      end
    rescue *REDIS_TRANSPORT_ERRORS => e
      ErrorNotifier.notify(e)
      false
    end

    # The page skipped its CAPTCHA because it held a pass that has since expired or been spent.
    def spent_checkout_recaptcha_pass?
      params[:checkout_recaptcha_pass].present? && params["g-recaptcha-response"].blank?
    end

    # The page runs a CAPTCHA and submits again, so the buyer sees the message only if that fails.
    def render_recaptcha_required
      render json: { success: false, error_message: ValidateRecaptcha::CAPTCHA_FAILURE_MESSAGE, recaptcha_required: true }
    end

    def find_checkout_recaptcha_pass(purpose:)
      CheckoutRecaptchaPass.find(params[:checkout_recaptcha_pass], purpose:)
    end
end
