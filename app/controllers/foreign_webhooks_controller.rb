# frozen_string_literal: true

class ForeignWebhooksController < ApplicationController
  # The last three accounts send no new email. They still report opens, clicks and spam
  # complaints on the creators' emails that went out through them.
  SENDGRID_WEBHOOK_PUBLIC_KEY_ENV_VARS = %w[
    SENDGRID_GR_CREATORS_WEBHOOK_PUBLIC_KEY
    SENDGRID_GR_CUSTOMERS_WEBHOOK_PUBLIC_KEY
    SENDGRID_GR_CUSTOMERS_LEVEL_2_WEBHOOK_PUBLIC_KEY
    SENDGRID_GUMROAD_FOLLOWER_CONFIRMATION_WEBHOOK_PUBLIC_KEY
    SENDGRID_GUMROAD_TRANSACTIONS_WEBHOOK_PUBLIC_KEY
    SENDGRID_GUMROAD_CREATOR_PRODUCTION_WEBHOOK_PUBLIC_KEY
    SENDGRID_GR_CREATORS_PRODUCTION_WEBHOOK_PUBLIC_KEY
    SENDGRID_GR_CREATORS_PRODUCTION_2_WEBHOOK_PUBLIC_KEY
  ].freeze
  # SendGrid sends an event again for up to 24 hours until we answer 2xx, and a later try can carry
  # the time and signature of the first. A shorter limit loses the events of an outage.
  SENDGRID_WEBHOOK_MAX_AGE = 25.hours

  # Version 1 signs with SHA1. Every topic that posts here must have SignatureVersion=2.
  SNS_SIGNATURE_VERSION = "2"
  # SNS signs messages from any account's topic, so a valid signature alone doesn't mean the message is ours.
  SNS_TOPIC_ARNS = {
    "mediaconvert" => "arn:aws:sns:us-east-1:#{AWS_ACCOUNT_ID}:mediaconvert-events",
    "sns_aws_config" => "arn:aws:sns:us-east-1:#{AWS_ACCOUNT_ID}:logs-config",
  }.freeze

  skip_before_action :verify_authenticity_token

  # Every sender here redelivers on a non-2xx, so a failed enqueue answers 503 to get the
  # event again instead of acknowledging one we dropped.
  rescue_from(*REDIS_TRANSPORT_ERRORS) do |e|
    ErrorNotifier.notify(e, action: action_name)
    head :service_unavailable
  end
  before_action :validate_sns_webhook, only: SNS_TOPIC_ARNS.keys

  before_action only: [:stripe] do
    endpoint_secret = GlobalConfig.dig(:stripe, :endpoint_secret)
    validate_stripe_webhook(endpoint_secret)
  end

  before_action only: [:stripe_connect] do
    endpoint_secret = GlobalConfig.dig(:stripe_connect, :endpoint_secret)
    validate_stripe_webhook(endpoint_secret)
  end

  before_action only: [:resend] do
    endpoint_secret = GlobalConfig.get("RESEND_WEBHOOK_SECRET")
    validate_resend_webhook(endpoint_secret)
  end

  before_action only: [:sendgrid] do
    public_keys = SENDGRID_WEBHOOK_PUBLIC_KEY_ENV_VARS.map { |name| GlobalConfig.get(name) }.reject(&:blank?)
    validate_sendgrid_webhook(public_keys)
  end

  before_action :validate_github_secret_scanning_webhook, only: [:github_secret_scanning]
  before_action :validate_lulu_webhook, only: [:lulu]

  # Rails' JSON parser turns a number out of Float range (1e400) into Float::INFINITY,
  # and Sidekiq's payload encoder refuses it (JSON::GeneratorError), so the enqueue
  # crashed with a 500. A sender posting such a body is not sending a valid event.
  before_action :reject_non_finite_params, only: [:sendgrid, :paypal, :resend]

  # GitHub reports API tokens of ours that it found in public. It accepts any 2xx as received.
  def github_secret_scanning
    reports = JSON.parse(request.raw_post)
    return head :bad_request unless reports.is_a?(Array) && reports.all?(Hash)

    RevokeLeakedAccessTokens.new(reports).perform
    head :ok
  rescue JSON::ParserError
    head :bad_request
  end

  # Says that a print job changed. The job reads its own state from Lulu, so a late or repeated message does no harm.
  # It waits a minute, because a message can come before we saved Lulu's answer to our request for that job.
  def lulu
    print_job = LuluPrintJob.find_by(external_id: params.dig(:data, :external_id))
    ProcessLuluPrintJobJob.perform_in(1.minute, print_job.id) if print_job
    head :ok
  end

  def stripe
    if @stripe_event["id"]
      HandleStripeEventWorker.perform_async(@stripe_event.as_json)
      render json: { success: true }
    else
      render json: { success: false }
    end
  end

  def stripe_connect
    if @stripe_event["id"].present? && (@stripe_event["account"].present? || @stripe_event["user_id"].present?)
      HandleStripeEventWorker.perform_async(@stripe_event.as_json)
      render json: { success: true }
    else
      render json: { success: false }
    end
  end

  def paypal
    payload = params.to_unsafe_hash.except(:controller, :action, :format, :foreign_webhook).to_hash

    if payload["event_type"].present?
      verifier = PaypalWebhookVerifier.new(
        headers: request.headers.env,
        raw_body: request.raw_post,
        fallback_payload: payload
      )
      if verifier.valid? == false
        Rails.logger.warn("Rejected PayPal webhook because signature validation failed")
        return render json: { success: false }, status: :bad_request
      end
    end

    PaypalEventHandler.new(payload).schedule_paypal_event_processing

    render json: { success: true }
  end

  def sendgrid
    HandleSendgridEventJob.perform_async(params.to_unsafe_hash.to_hash)

    render json: { success: true }
  end

  def resend
    event_json = params.to_unsafe_hash.to_hash
    HandleResendEventJob.perform_async(event_json) if trackable_resend_event?(event_json)

    render json: { success: true }
  end

  def mediaconvert
    notification = JSON.parse(request.raw_post)
    Rails.logger.info "Incoming SNS (MediaConvert): #{notification}"

    HandleSnsMediaconvertEventWorker.perform_in(5.seconds, notification)
    head :ok
  end

  def sns_aws_config
    notification = request.raw_post
    Rails.logger.info("Incoming SNS (AWS Config): #{notification}")
    HandleSnsAwsConfigEventWorker.perform_async(JSON.parse(notification))
    head :ok
  end

  private
    def reject_non_finite_params
      return if json_serializable?(params.to_unsafe_hash)

      render json: { success: false }, status: :bad_request
    end

    def json_serializable?(value)
      case value
      when Hash then value.all? { |k, v| json_serializable?(k) && json_serializable?(v) }
      when Array then value.all? { |v| json_serializable?(v) }
      when Float then value.finite?
      else true
      end
    end

    # Resend sends a callback per event for every message we send, and a large send arrives
    # as a burst. Events we don't track no-op inside the job anyway, so discard them before
    # they cost a Redis write and a worker cycle each — and before they count toward the
    # `low` queue depth that scales the Sidekiq fleet. This is header parsing only, no I/O.
    # Anything we can't parse is still enqueued, leaving the job the one place that decides
    # what an event means.
    def trackable_resend_event?(event_json)
      !ResendEventInfo.new(event_json).invalid?
    rescue StandardError
      true
    end

    # The endpoint is public and SNS posts with a text/plain content type, so the body is whatever
    # an arbitrary client sent. Anything that is not a JSON object is a rejected sender, not a 500.
    def validate_sns_webhook
      body = request.raw_post
      notification = parse_sns_notification(body)
      return if notification &&
                notification["SignatureVersion"] == SNS_SIGNATURE_VERSION &&
                notification["TopicArn"] == SNS_TOPIC_ARNS.fetch(action_name) &&
                sns_authentic?(body)

      render json: { success: false }, status: :bad_request
    end

    # The verifier only rescues its own errors; a missing SigningCertURL escapes as a URI error.
    def sns_authentic?(body)
      Aws::SNS::MessageVerifier.new.authentic?(body)
    rescue URI::InvalidURIError
      false
    end

    def parse_sns_notification(body)
      parsed = JSON.parse(body)
      parsed if parsed.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end

    # Stripe's verifier reads the value after each scheme as a string and compares it against
    # the expected signature; a header item with no value (`v1` with no `=`) makes it compare
    # against nil. The endpoint is public, so a malformed header is a rejected sender, not a 500.
    def well_formed_stripe_signature_header?(sig_header)
      return false if sig_header.blank?

      sig_header.split(/,\s*/).all? do |item|
        _key, value = item.split("=", 2)
        value.present?
      end
    end

    def validate_stripe_webhook(endpoint_secret)
      payload = request.raw_post
      sig_header = request.env["HTTP_STRIPE_SIGNATURE"]

      return render json: { success: false }, status: :bad_request unless well_formed_stripe_signature_header?(sig_header)

      begin
        @stripe_event = Stripe::Webhook.construct_event(
          payload, sig_header, endpoint_secret
        )
      rescue JSON::ParserError
        # Invalid payload
        render json: { success: false }, status: :bad_request
      rescue Stripe::SignatureVerificationError
        # Invalid signature
        render json: { success: false }, status: :bad_request
      end
    end

    def validate_sendgrid_webhook(public_keys)
      error = verify_sendgrid_signature(public_keys)
      return unless error

      Rails.logger.warn("SendGrid webhook verification failed: #{error}")
      return unless Feature.active?(:verify_sendgrid_webhook_signatures)

      ErrorNotifier.notify("Error verifying SendGrid webhook: #{error}")
      render json: { success: false }, status: :internal_server_error
    end

    def verify_sendgrid_signature(public_keys)
      signature = request.headers["X-Twilio-Email-Event-Webhook-Signature"]
      timestamp = request.headers["X-Twilio-Email-Event-Webhook-Timestamp"]

      return "No public keys configured" if public_keys.empty?
      return "Missing signature" if signature.blank?
      return "Missing timestamp" if timestamp.blank?

      signed_at = Time.zone.at(timestamp.to_i)
      return "Timestamp too old" if signed_at < SENDGRID_WEBHOOK_MAX_AGE.ago
      return "Timestamp in the future" if signed_at > 5.minutes.from_now

      event_webhook = SendGrid::EventWebhook.new
      verified = public_keys.any? do |public_key|
        ec_public_key = event_webhook.convert_public_key_to_ecdsa(public_key)
        event_webhook.verify_signature(ec_public_key, request.raw_post, signature, timestamp)
      end

      verified ? nil : "Invalid signature"
    rescue => e
      "Verification raised: #{e.message}"
    end

    def validate_github_secret_scanning_webhook
      valid = GithubSecretScanningSignature.valid?(
        payload: request.raw_post,
        key_id: request.headers["Github-Public-Key-Identifier"],
        signature: request.headers["Github-Public-Key-Signature"],
      )
      head :bad_request unless valid
    rescue GithubSecretScanningSignature::KeysUnavailable
      head :service_unavailable
    end

    def validate_lulu_webhook
      secret = GlobalConfig.get("LULU_CLIENT_SECRET")
      # Anyone can sign with an empty secret.
      return head :bad_request if secret.blank?

      signature = OpenSSL::HMAC.hexdigest("SHA256", secret, request.raw_post)
      head :bad_request unless ActiveSupport::SecurityUtils.secure_compare(signature, request.headers["Lulu-HMAC-SHA256"].to_s)
    end

    def validate_resend_webhook(secret)
      payload = request.body.read
      signature_header = request.headers["svix-signature"]
      timestamp = request.headers["svix-timestamp"]
      message_id = request.headers["svix-id"]

      raise "Missing signature" if signature_header.blank?
      raise "Missing timestamp" if timestamp.blank?
      raise "Missing message ID" if message_id.blank?

      # Verify timestamp is within 5 minutes
      timestamp_dt = Time.at(timestamp.to_i)
      if (Time.current.utc - timestamp_dt).abs > 5.minutes
        raise "Timestamp too old"
      end

      # Parse signature header (format: "v1,<signature>")
      _, signature = signature_header.split(",", 2)
      raise "Invalid signature format" if signature.blank?

      # Get the base64 portion after whsec_ and decode it
      secret_bytes = Base64.decode64(secret.split("_", 2).last)

      # Calculate HMAC using SHA256
      signed_payload = "#{message_id}.#{timestamp}.#{payload}"
      expected = Base64.strict_encode64(
        OpenSSL::HMAC.digest("SHA256", secret_bytes, signed_payload)
      )

      # Compare signatures using secure comparison
      raise "Invalid signature" unless ActiveSupport::SecurityUtils.secure_compare(signature, expected)
    rescue => e
      ErrorNotifier.notify("Error verifying Resend webhook: #{e.message}")
      render json: { success: false }, status: :bad_request
    end
end
